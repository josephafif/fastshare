// Mäter verklig hastighet: kör "server" i ett fönster och "client" i ett
// annat. Klienten skickar en testfil på 200 MB till servern.
// ignore_for_file: avoid_print
import 'dart:io';
import 'package:fastshare/core/client.dart';
import 'package:fastshare/core/identity.dart';
import 'package:fastshare/core/local_sink.dart';
import 'package:fastshare/core/protocol.dart';
import 'package:fastshare/core/server.dart';
import 'package:fastshare/core/transfer.dart';
import 'package:fastshare/core/trust.dart';

class D implements ServerDelegate {
  D(this.id);
  final Identity id;
  @override
  DeviceInfo get selfInfo => id.info(platform: DevicePlatform.windows, port: 47990);
  @override
  final ReceiveSink sink = DirectoryReceiveSink(() => Directory('${Directory.systemTemp.path}/fastshare_bench_in'));
  @override
  void askUser(IncomingOffer o) => o.respond(const OfferDecision(accept: true));
  @override
  void offerClosed(IncomingOffer o) {}
  @override
  void peerContacted(DeviceInfo i, String a) {}
  @override
  void textReceived(Transfer t, TransferEntry e) {}
  @override
  void transferStarted(Transfer t) {}
}

Future<void> main(List<String> args) async {
  if (args.first == 'server') {
    final id = await Identity.ephemeral('S');
    await ShareServer(identity: id, trust: TrustStore.memory(), delegate: D(id))
        .start(preferredPort: 47990, address: InternetAddress.loopbackIPv4);
    print('ready');
    return;
  }
  final info = (await ShareClient.probe('127.0.0.1', 47990))!;
  final me = await Identity.ephemeral('C');
  final client = ShareClient(
      selfInfo: () => me.info(platform: DevicePlatform.android, port: 1),
      trust: TrustStore.memory());
  final f = File('${Directory.systemTemp.path}/fastshare_bench.bin');
  if (!f.existsSync()) {
    final sink = f.openWrite();
    final block = List<int>.generate(1 << 20, (i) => (i * 31 + 7) & 0xff);
    for (var i = 0; i < 200; i++) {
      sink.add(block);
    }
    await sink.close();
  }
  final sw = Stopwatch()..start();
  final t = client.send(target: info, address: '127.0.0.1', files: [LocalOutgoingFile(f)]);
  final status = await t.done;
  print('$status: ${f.lengthSync() ~/ 1000000} MB in ${sw.elapsedMilliseconds} ms = '
      '${(f.lengthSync() / sw.elapsedMicroseconds).toStringAsFixed(0)} MB/s');
  exit(0);
}
