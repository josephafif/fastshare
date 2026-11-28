import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'protocol.dart';
import 'transfer.dart';
import 'trust.dart';
import 'util.dart';

/// En text som ska skickas (t.ex. en länk).
class OutgoingText {
  const OutgoingText(this.text);
  final String text;
}

class SendException implements Exception {
  const SendException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Skickar filer till andra enheter.
class ShareClient {
  ShareClient({required this.selfInfo, required this.trust});

  final DeviceInfo Function() selfInfo;
  final TrustStore trust;

  /// Hur många filer som skickas samtidigt. Snabbare för många små filer.
  static const parallelUploads = 3;

  /// Filer större än detta delas upp i [partsPerFile] delar som skickas
  /// samtidigt över separata anslutningar.
  static const splitThreshold = 32 * 1000 * 1000;
  static const partsPerFile = 4;

  static HttpClient _pinnedClient(String expectedFingerprint) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 20)
      ..maxConnectionsPerHost = parallelUploads * partsPerFile + 1
      ..autoUncompress = false;
    client.badCertificateCallback =
        (cert, host, port) => fingerprintOf(cert.der) == expectedFingerprint;
    return client;
  }

  /// Frågar en enhet på en viss adress vem den är. Returnerar null om ingen
  /// FastShare-enhet svarar där.
  static Future<DeviceInfo?> probe(
    String host,
    int port, {
    String? expectFingerprint,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    String? seen;
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 1);
    client.badCertificateCallback = (cert, h, p) {
      seen = fingerprintOf(cert.der);
      return expectFingerprint == null || seen == expectFingerprint;
    };
    try {
      final req = await client
          .getUrl(Uri(scheme: 'https', host: host, port: port, path: '/api/v1/info'))
          .timeout(timeout);
      final res = await req.close().timeout(timeout);
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final body = await utf8.decodeStream(res).timeout(timeout);
      final info = DeviceInfo.tryParse(jsonDecode(body));
      if (info == null || seen == null || info.fingerprint != seen) return null;
      return info;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Startar en överföring. Returnerar direkt; följ förloppet via [Transfer].
  Transfer send({
    required DeviceInfo target,
    required String address,
    List<OutgoingFile> files = const [],
    List<OutgoingText> texts = const [],
    void Function(Transfer transfer)? onFinished,
  }) {
    if (files.isEmpty && texts.isEmpty) {
      throw ArgumentError('Inget att skicka');
    }
    final fileEntries = <TransferEntry, OutgoingFile>{};
    final entries = <TransferEntry>[];
    var n = 0;
    for (final text in texts) {
      entries.add(TransferEntry(
        id: 't${n++}',
        kind: ItemKind.text,
        name: 'Text',
        size: text.text.length,
        text: text.text,
      ));
    }
    for (final file in files) {
      final entry = TransferEntry(
        id: 'f${n++}',
        kind: ItemKind.file,
        name: sanitizeFileName(file.name),
        size: file.size,
        mime: file.mime ?? guessMime(file.name),
        location: file.location,
      );
      entries.add(entry);
      fileEntries[entry] = file;
    }
    final transfer = Transfer(
      id: randomToken(18),
      direction: TransferDirection.outgoing,
      peerId: target.id,
      peerName: target.name,
      peerPlatform: target.platform,
      entries: entries,
    );
    unawaited(_run(transfer, target, address, fileEntries).whenComplete(() {
      onFinished?.call(transfer);
    }));
    return transfer;
  }

  Future<void> _run(
    Transfer transfer,
    DeviceInfo target,
    String address,
    Map<TransferEntry, OutgoingFile> files,
  ) async {
    final client = _pinnedClient(target.fingerprint);
    final active = <HttpClientRequest>{};
    var canceled = false;
    var sessionStarted = false;
    Uri url(String path, [Map<String, String>? query]) => Uri(
        scheme: 'https',
        host: address,
        port: target.port,
        path: path,
        queryParameters: query);

    transfer.onCancel = () {
      if (canceled || transfer.status.isFinished) return;
      canceled = true;
      for (final r in active.toList()) {
        r.abort();
      }
      transfer.setStatus(TransferStatus.canceled, error: 'Avbruten');
      // Berätta för mottagaren (görs i bakgrunden).
      unawaited(_postCancel(target, address, transfer.id));
    };

    try {
      await trust.refresh();
      final trusted = trust[target.id];
      final token = trusted != null && trusted.fingerprint == target.fingerprint
          ? trusted.token
          : null;

      // 1. Fråga om mottagaren vill ta emot.
      final offerReq = await client.postUrl(url('/api/v1/offer'));
      active.add(offerReq);
      offerReq.headers.contentType = ContentType.json;
      offerReq.write(jsonEncode({
        'transfer': transfer.id,
        'sender': selfInfo().toJson(),
        if (token != null) 'token': token,
        'items': transfer.entries
            .map((e) => OfferItem(
                  id: e.id,
                  kind: e.kind,
                  name: e.name,
                  size: e.size,
                  mime: e.mime,
                  text: e.text,
                ).toJson())
            .toList(),
      }));
      final offerRes =
          await offerReq.close().timeout(const Duration(seconds: 135));
      active.remove(offerReq);
      final offerBody = await utf8.decodeStream(offerRes);
      if (canceled) return;
      if (offerRes.statusCode == 403) {
        transfer.setStatus(TransferStatus.declined, error: 'Nekades');
        return;
      }
      if (offerRes.statusCode == 429) {
        throw const SendException('Mottagaren är upptagen');
      }
      if (offerRes.statusCode != 200) {
        throw SendException('Mottagaren svarade med fel ${offerRes.statusCode}');
      }
      sessionStarted = true;
      final json = jsonDecode(offerBody);
      if (json is Map) {
        final newToken = json['token'];
        final receiver = DeviceInfo.tryParse(json['receiver']) ?? target;
        if (newToken is String && newToken.length >= 16) {
          await trust.add(TrustedPeer(
            id: target.id,
            name: receiver.name,
            platform: receiver.platform,
            fingerprint: target.fingerprint,
            token: newToken,
            lastAddress: address,
            lastPort: target.port,
          ));
        } else if (trusted != null) {
          await trust.touch(target.id,
              address: address, port: target.port, name: receiver.name);
        }
      }

      if (files.isEmpty) {
        transfer.setStatus(TransferStatus.done);
        return;
      }

      // 2. Skicka filerna, några åt gången.
      transfer.setStatus(TransferStatus.transferring);
      final queue = files.entries.toList();
      var receiverCanceled = false;

      Future<int> uploadPart(TransferEntry entry, OutgoingFile file,
          {required int part, required int parts}) async {
        final size = file.size;
        final start = parts == 1 ? 0 : size * part ~/ parts;
        final end = parts == 1 ? null : size * (part + 1) ~/ parts;
        final req = await client.putUrl(url(
          '/api/v1/upload/${transfer.id}/${entry.id}',
          parts == 1 ? null : {'part': '$part', 'parts': '$parts', 'offset': '$start'},
        ));
        active.add(req);
        var sent = 0;
        try {
          req.headers.contentType = ContentType.binary;
          if (end != null) {
            req.contentLength = end - start;
          } else if (size >= 0) {
            req.contentLength = size;
          } else {
            req.headers.chunkedTransferEncoding = true;
          }
          await req.addStream(file.openRead(start, end).map((chunk) {
            if (canceled) throw const SendException('Avbruten');
            sent += chunk.length;
            entry.bytesDone += chunk.length;
            transfer.reportProgress();
            return chunk;
          }));
          final res = await req.close();
          await res.drain<void>();
          return res.statusCode;
        } catch (e) {
          entry.bytesDone -= sent;
          if (canceled) return 499;
          // Mottagaren kan ha avbrutit och stängt anslutningen.
          return e is HttpException ? 410 : 500;
        } finally {
          active.remove(req);
        }
      }

      Future<void> upload(TransferEntry entry, OutgoingFile file) async {
        entry.status = TransferStatus.transferring;
        entry.bytesDone = 0;
        transfer.entryChanged();
        // Stora filer delas i flera bitar som skickas samtidigt.
        final parts = file.seekable && file.size >= splitThreshold
            ? partsPerFile
            : 1;
        final codes = await Future.wait(List.generate(
            parts, (i) => uploadPart(entry, file, part: i, parts: parts)));
        if (codes.every((c) => c == 200)) {
          entry.status = TransferStatus.done;
          if (entry.size >= 0) entry.bytesDone = entry.size;
        } else if (canceled || codes.contains(499)) {
          entry.status = TransferStatus.canceled;
        } else if (codes.contains(410)) {
          receiverCanceled = true;
          entry.status = TransferStatus.canceled;
        } else {
          entry.status = TransferStatus.failed;
        }
        transfer.entryChanged();
      }

      Future<void> worker() async {
        while (queue.isNotEmpty && !canceled && !receiverCanceled) {
          final next = queue.removeAt(0);
          await upload(next.key, next.value);
        }
      }

      await Future.wait(List.generate(
          min(parallelUploads, queue.length), (_) => worker()));

      if (canceled) return;
      final fileEntries = transfer.entries.where((e) => e.kind == ItemKind.file);
      if (fileEntries.every((e) => e.status == TransferStatus.done)) {
        transfer.setStatus(TransferStatus.done);
      } else if (receiverCanceled &&
          fileEntries.any((e) => e.status == TransferStatus.canceled)) {
        transfer.setStatus(TransferStatus.canceled,
            error: 'Mottagaren avbröt');
      } else {
        transfer.setStatus(TransferStatus.failed,
            error: 'Alla filer kom inte fram');
      }
    } on SendException catch (e) {
      if (!canceled) transfer.setStatus(TransferStatus.failed, error: e.message);
    } on TimeoutException {
      if (!canceled) {
        transfer.setStatus(TransferStatus.failed,
            error: 'Mottagaren svarade inte');
      }
    } on SocketException {
      if (!canceled) {
        transfer.setStatus(TransferStatus.failed,
            error: 'Kunde inte nå ${target.name}');
      }
    } on HandshakeException {
      if (!canceled) {
        transfer.setStatus(TransferStatus.failed,
            error: 'Enheten kunde inte verifieras');
      }
    } catch (e) {
      if (!canceled) {
        transfer.setStatus(TransferStatus.failed,
            error: sessionStarted ? 'Överföringen avbröts' : 'Något gick fel');
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _postCancel(DeviceInfo target, String address, String id) async {
    final client = _pinnedClient(target.fingerprint);
    try {
      final req = await client
          .postUrl(Uri(
              scheme: 'https',
              host: address,
              port: target.port,
              path: '/api/v1/cancel/$id'))
          .timeout(const Duration(seconds: 3));
      final res = await req.close().timeout(const Duration(seconds: 3));
      await res.drain<void>();
    } catch (_) {
    } finally {
      client.close(force: true);
    }
  }
}

/// En vanlig fil på disken.
class LocalOutgoingFile implements OutgoingFile {
  LocalOutgoingFile(this.file, {String? name, int? size})
      : name = name ?? file.uri.pathSegments.last,
        size = size ?? file.lengthSync();

  final File file;
  @override
  final String name;
  @override
  final int size;
  @override
  String? get mime => guessMime(name);
  @override
  String? get location => file.path;
  @override
  bool get seekable => true;
  @override
  Stream<List<int>> openRead([int start = 0, int? end]) =>
      file.openRead(start, end);
}
