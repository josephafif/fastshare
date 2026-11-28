import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fastshare/core/client.dart';
import 'package:fastshare/core/discovery.dart';
import 'package:fastshare/core/identity.dart';
import 'package:fastshare/core/local_sink.dart';
import 'package:fastshare/core/protocol.dart';
import 'package:fastshare/core/server.dart';
import 'package:fastshare/core/transfer.dart';
import 'package:fastshare/core/trust.dart';
import 'package:flutter_test/flutter_test.dart';

class _Delegate implements ServerDelegate {
  _Delegate(this.identity, this.port, Directory dir)
      : sink = DirectoryReceiveSink(() => dir);
  final Identity identity;
  int port;
  OfferDecision Function(IncomingOffer offer) decide =
      (_) => const OfferDecision(accept: true, trust: true);
  final asked = <IncomingOffer>[];
  final transfers = <Transfer>[];
  final texts = <String>[];

  @override
  final ReceiveSink sink;

  @override
  DeviceInfo get selfInfo =>
      identity.info(platform: DevicePlatform.windows, port: port);

  @override
  void askUser(IncomingOffer offer) {
    asked.add(offer);
    final d = decide(offer);
    Timer(const Duration(milliseconds: 50), () => offer.respond(d));
  }

  @override
  void offerClosed(IncomingOffer offer) {}

  @override
  void peerContacted(DeviceInfo info, String address) {}

  @override
  void textReceived(Transfer transfer, TransferEntry entry) =>
      texts.add(entry.text!);

  @override
  void transferStarted(Transfer transfer) => transfers.add(transfer);
}

void main() {
  late Directory tmp;
  late Identity pcId;
  late Identity phoneId;
  late TrustStore pcTrust;
  late TrustStore phoneTrust;
  late _Delegate pc;
  late ShareServer server;
  late ShareClient phoneClient;
  late DeviceInfo pcInfo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fastshare_test');
    pcId = await Identity.ephemeral('PC');
    phoneId = await Identity.ephemeral('Telefon');
    pcTrust = TrustStore.memory();
    phoneTrust = TrustStore.memory();
    pc = _Delegate(pcId, 0, Directory('${tmp.path}/in'));
    server = ShareServer(identity: pcId, trust: pcTrust, delegate: pc);
    pc.port = await server.start(
        preferredPort: 0, address: InternetAddress.loopbackIPv4);
    pcInfo = pc.selfInfo;
    phoneClient = ShareClient(
      selfInfo: () => phoneId.info(platform: DevicePlatform.android, port: 1),
      trust: phoneTrust,
    );
  });

  tearDown(() async {
    await server.stop();
    await tmp.delete(recursive: true);
  });

  Future<File> makeFile(String name, int size) async {
    final f = File('${tmp.path}/$name');
    final rnd = Random(size);
    final sink = f.openWrite();
    const block = 1 << 20;
    var left = size;
    while (left > 0) {
      final n = min(block, left);
      sink.add(Uint8List.fromList(List.generate(n, (_) => rnd.nextInt(256))));
      left -= n;
    }
    await sink.close();
    return f;
  }

  Future<String> hash(File f) async =>
      (await sha256.bind(f.openRead()).first).toString();

  test('probe returns info with matching fingerprint', () async {
    final info = await ShareClient.probe('127.0.0.1', pc.port);
    expect(info, isNotNull);
    expect(info!.id, pcId.id);
    expect(info.fingerprint, pcId.fingerprint);
    final wrong = await ShareClient.probe('127.0.0.1', pc.port,
        expectFingerprint: phoneId.fingerprint);
    expect(wrong, isNull);
  });

  test('first send asks, then pairing makes later sends automatic', () async {
    final small = await makeFile('hej.txt', 1234);
    final t1 = phoneClient.send(
      target: pcInfo,
      address: '127.0.0.1',
      files: [LocalOutgoingFile(small)],
      texts: [const OutgoingText('https://example.com')],
    );
    expect(await t1.done, TransferStatus.done);
    expect(pc.asked, hasLength(1));
    expect(pc.texts, ['https://example.com']);
    expect(phoneTrust[pcId.id], isNotNull);
    expect(pcTrust[phoneId.id], isNotNull);
    expect(phoneTrust[pcId.id]!.token, pcTrust[phoneId.id]!.token);

    final received = File('${tmp.path}/in/hej.txt');
    expect(await hash(received), await hash(small));

    // Andra gången: ingen fråga, och samma namn får "(1)".
    final t2 = phoneClient.send(
        target: pcInfo, address: '127.0.0.1', files: [LocalOutgoingFile(small)]);
    expect(await t2.done, TransferStatus.done);
    expect(pc.asked, hasLength(1));
    expect(File('${tmp.path}/in/hej (1).txt').existsSync(), isTrue);
  });

  test('declined offer', () async {
    pc.decide = (_) => const OfferDecision.decline();
    final f = await makeFile('nej.bin', 10);
    final t = phoneClient.send(
        target: pcInfo, address: '127.0.0.1', files: [LocalOutgoingFile(f)]);
    expect(await t.done, TransferStatus.declined);
    expect(phoneTrust.peers, isEmpty);
    expect(Directory('${tmp.path}/in').existsSync(), isFalse);
  });

  test('many files and one big file, with speed', () async {
    final files = <File>[];
    for (var i = 0; i < 40; i++) {
      files.add(await makeFile('liten_$i.dat', 1000 + i * 1500));
    }
    final big = await makeFile('stor.bin', 150 * 1000 * 1000);
    files.add(big);
    final sw = Stopwatch()..start();
    final t = phoneClient.send(
      target: pcInfo,
      address: '127.0.0.1',
      files: files.map(LocalOutgoingFile.new).toList(),
    );
    expect(await t.done, TransferStatus.done);
    sw.stop();
    final mbps = t.bytesTotal / sw.elapsedMicroseconds;
    // ignore: avoid_print
    print('Överförde ${t.bytesTotal ~/ 1000000} MB på '
        '${sw.elapsedMilliseconds} ms (${mbps.toStringAsFixed(0)} MB/s)');
    for (final f in files) {
      final name = f.uri.pathSegments.last;
      expect(await hash(File('${tmp.path}/in/$name')), await hash(f),
          reason: name);
    }
    final partials = Directory('${tmp.path}/in')
        .listSync()
        .where((e) => e.path.endsWith('.part'));
    expect(partials, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('sender cancel stops transfer and removes partial file', () async {
    final big = await makeFile('avbryt.bin', 400 * 1000 * 1000);
    final t = phoneClient.send(
        target: pcInfo, address: '127.0.0.1', files: [LocalOutgoingFile(big)]);
    while (t.bytesDone < 20 * 1000 * 1000) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    t.onCancel!();
    expect(await t.done, TransferStatus.canceled);
    final incoming = pc.transfers.single;
    expect(await incoming.done.timeout(const Duration(seconds: 10)),
        anyOf(TransferStatus.canceled, TransferStatus.failed));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final left = Directory('${tmp.path}/in').listSync();
    expect(left, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('receiver cancel stops the sender quickly', () async {
    final big = await makeFile('mottagare.bin', 400 * 1000 * 1000);
    final t = phoneClient.send(
        target: pcInfo, address: '127.0.0.1', files: [LocalOutgoingFile(big)]);
    while (pc.transfers.isEmpty || pc.transfers.single.bytesDone < 20000000) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final sw = Stopwatch()..start();
    pc.transfers.single.onCancel!();
    final status = await t.done.timeout(const Duration(seconds: 20));
    // ignore: avoid_print
    print('Avsändaren märkte avbrottet efter ${sw.elapsedMilliseconds} ms, '
        'skickat ${t.bytesDone ~/ 1000000} MB');
    expect(status, anyOf(TransferStatus.canceled, TransferStatus.failed));
    expect(t.bytesDone, lessThan(big.lengthSync()));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('discovery finds the other device over UDP', () async {
    final a = Discovery(
        selfInfo: () => pcId.info(platform: DevicePlatform.windows, port: 1),
        port: 48699);
    final b = Discovery(
        selfInfo: () =>
            phoneId.info(platform: DevicePlatform.android, port: 2),
        port: 48699);
    final found = Completer<DiscoveryEvent>();
    final sub = a.events.listen((e) {
      if (!found.isCompleted && e.info.id == phoneId.id) found.complete(e);
    });
    await a.start();
    await b.start();
    final e = await found.future.timeout(const Duration(seconds: 5),
        onTimeout: () => throw StateError('hittade inte'));
    expect(e.info.name, 'Telefon');
    await sub.cancel();
    await a.dispose();
    await b.dispose();
  }, skip: Platform.environment['FASTSHARE_SKIP_UDP'] == '1');
}
