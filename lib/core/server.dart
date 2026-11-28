import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'identity.dart';
import 'protocol.dart';
import 'transfer.dart';
import 'trust.dart';
import 'util.dart';

/// En förfrågan från en enhet som vill skicka något.
class IncomingOffer {
  IncomingOffer({
    required this.id,
    required this.sender,
    required this.address,
    required this.items,
  });

  final String id;
  final DeviceInfo sender;
  final String address;
  final List<OfferItem> items;
  final Completer<OfferDecision> _completer = Completer();

  bool get isOpen => !_completer.isCompleted;
  Future<OfferDecision> get decision => _completer.future;

  int get fileCount => items.where((i) => i.kind == ItemKind.file).length;
  int get textCount => items.where((i) => i.kind == ItemKind.text).length;
  int get totalSize => items
      .where((i) => i.kind == ItemKind.file && i.size > 0)
      .fold(0, (s, i) => s + i.size);

  void respond(OfferDecision decision) {
    if (!_completer.isCompleted) _completer.complete(decision);
  }
}

class OfferDecision {
  const OfferDecision({required this.accept, this.trust = false});
  const OfferDecision.decline()
      : accept = false,
        trust = false;
  final bool accept;
  final bool trust;
}

/// Det som servern behöver från resten av appen.
abstract class ServerDelegate {
  DeviceInfo get selfInfo;
  ReceiveSink get sink;

  /// Frågar användaren om en okänd enhet får skicka. Svaret ges via
  /// [IncomingOffer.respond].
  void askUser(IncomingOffer offer);

  /// Anropas när en förfrågan inte längre gäller (t.ex. avbruten).
  void offerClosed(IncomingOffer offer);
  void transferStarted(Transfer transfer);
  void textReceived(Transfer transfer, TransferEntry entry);
  void peerContacted(DeviceInfo info, String address);
}

class _Session {
  _Session(this.transfer, this.pending);
  final Transfer transfer;

  /// Filer som inte har börjat tas emot ännu.
  final Map<String, TransferEntry> pending;

  /// Filer som håller på att tas emot (kan komma i flera delar).
  final Map<String, _ItemState> active = {};
  final Set<HttpRequest> uploads = {};
  bool canceled = false;
  DateTime lastActivity = DateTime.now();
  void touch() => lastActivity = DateTime.now();
}

class _ItemState {
  _ItemState(this.entry, this.parts);
  final TransferEntry entry;
  final int parts;
  Future<ReceiveWriter>? writer;
  final Set<int> started = {};
  final Set<int> finished = {};
  bool failed = false;
  bool get complete => finished.length == parts;
}

/// Tar emot filer över HTTPS på det lokala nätverket.
class ShareServer {
  ShareServer({
    required this.identity,
    required this.trust,
    required this.delegate,
  });

  final Identity identity;
  final TrustStore trust;
  final ServerDelegate delegate;

  HttpServer? _server;
  final Map<String, _Session> _sessions = {};
  final Map<String, IncomingOffer> _offers = {};
  Timer? _sweeper;

  static const _offerTimeout = Duration(seconds: 120);
  static const _idleTimeout = Duration(minutes: 3);

  int? get port => _server?.port;
  bool get isRunning => _server != null;

  /// Startar servern och returnerar porten den lyssnar på.
  Future<int> start({
    int preferredPort = kDefaultServerPort,
    InternetAddress? address,
  }) async {
    if (_server != null) return _server!.port;
    final ctx = identity.securityContext();
    Object? lastError;
    final ports = preferredPort == 0
        ? [0]
        : List.generate(kServerPortRange, (i) => preferredPort + i);
    for (final p in ports) {
      try {
        final server = await HttpServer.bindSecure(
          address ?? InternetAddress.anyIPv4,
          p,
          ctx,
        );
        server.idleTimeout = const Duration(seconds: 30);
        server.autoCompress = false;
        _server = server;
        server.listen(_handle, onError: (_) {});
        _sweeper = Timer.periodic(const Duration(seconds: 20), (_) => _sweep());
        return server.port;
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? StateError('Kunde inte starta servern');
  }

  Future<void> stop() async {
    _sweeper?.cancel();
    _sweeper = null;
    for (final offer in _offers.values) {
      offer.respond(const OfferDecision.decline());
    }
    _offers.clear();
    for (final s in _sessions.values) {
      _cancelSession(s, TransferStatus.failed, 'Mottagningen stängdes');
    }
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final segments = req.uri.pathSegments;
      if (segments.length < 3 || segments[0] != 'api' || segments[1] != 'v1') {
        return await _json(req, 404, {'error': 'not_found'});
      }
      final route = segments[2];
      switch ((req.method, route)) {
        case ('GET', 'info'):
          return await _json(req, 200, delegate.selfInfo.toJson());
        case ('POST', 'offer'):
          return await _handleOffer(req);
        case ('PUT', 'upload') when segments.length == 5:
          return await _handleUpload(req, segments[3], segments[4]);
        case ('POST', 'cancel') when segments.length == 4:
          return await _handleCancel(req, segments[3]);
        default:
          return await _json(req, 404, {'error': 'not_found'});
      }
    } catch (e) {
      try {
        await _json(req, 500, {'error': 'internal'});
      } catch (_) {}
    }
  }

  Future<void> _json(HttpRequest req, int status, Object body) async {
    final res = req.response;
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }

  String _remoteAddress(HttpRequest req) =>
      req.connectionInfo?.remoteAddress.address ?? '';

  Future<Object?> _readJson(HttpRequest req, {int limit = 4 << 20}) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      builder.add(chunk);
      if (builder.length > limit) throw const FormatException('too large');
    }
    return jsonDecode(utf8.decode(builder.takeBytes()));
  }

  Future<void> _handleOffer(HttpRequest req) async {
    final Object? body;
    try {
      body = await _readJson(req);
    } catch (_) {
      return _json(req, 400, {'error': 'bad_request'});
    }
    if (body is! Map) return _json(req, 400, {'error': 'bad_request'});
    final id = body['transfer'];
    final sender = DeviceInfo.tryParse(body['sender']);
    final rawItems = body['items'];
    if (id is! String || id.length < 16 || id.length > 64 || sender == null) {
      return _json(req, 400, {'error': 'bad_request'});
    }
    if (rawItems is! List || rawItems.isEmpty || rawItems.length > 20000) {
      return _json(req, 400, {'error': 'bad_request'});
    }
    final items = <OfferItem>[];
    final seen = <String>{};
    for (final raw in rawItems) {
      final item = OfferItem.tryParse(raw);
      if (item == null || !seen.add(item.id)) {
        return _json(req, 400, {'error': 'bad_request'});
      }
      items.add(item);
    }
    if (sender.id == identity.id) {
      return _json(req, 400, {'error': 'self'});
    }
    if (_sessions.containsKey(id) || _offers.containsKey(id)) {
      return _json(req, 409, {'error': 'duplicate'});
    }

    final address = _remoteAddress(req);
    delegate.peerContacted(sender, address);

    await trust.refresh();
    final token = body['token'];
    final trusted = trust.verify(sender.id, token is String ? token : null);
    String? newToken;

    if (!trusted) {
      if (_offers.length >= 5) return _json(req, 429, {'error': 'busy'});
      final offer = IncomingOffer(
        id: id,
        sender: sender,
        address: address,
        items: items,
      );
      _offers[id] = offer;
      delegate.askUser(offer);
      final decision = await offer.decision.timeout(
        _offerTimeout,
        onTimeout: () => const OfferDecision.decline(),
      );
      offer.respond(decision);
      _offers.remove(id);
      delegate.offerClosed(offer);
      if (!decision.accept) {
        return _json(req, 403, {'error': 'declined'});
      }
      if (decision.trust) {
        newToken = randomToken(32);
        await trust.add(TrustedPeer(
          id: sender.id,
          name: sender.name,
          platform: sender.platform,
          fingerprint: sender.fingerprint,
          token: newToken,
          lastAddress: address,
          lastPort: sender.port,
        ));
      }
    } else {
      await trust.touch(sender.id,
          address: address, port: sender.port, name: sender.name);
    }

    final entries = items
        .map((i) => TransferEntry(
              id: i.id,
              kind: i.kind,
              name: i.kind == ItemKind.file ? sanitizeFileName(i.name) : 'Text',
              size: i.size,
              mime: i.mime,
              text: i.text,
              status: i.kind == ItemKind.text
                  ? TransferStatus.done
                  : TransferStatus.waiting,
            ))
        .toList();
    final transfer = Transfer(
      id: id,
      direction: TransferDirection.incoming,
      peerId: sender.id,
      peerName: sender.name,
      peerPlatform: sender.platform,
      entries: entries,
    );
    final pending = {
      for (final e in entries)
        if (e.kind == ItemKind.file) e.id: e,
    };
    final session = _Session(transfer, pending);
    transfer.onCancel = () => _cancelSession(
        session, TransferStatus.canceled, 'Avbruten');
    delegate.transferStarted(transfer);
    for (final e in entries.where((e) => e.kind == ItemKind.text)) {
      delegate.textReceived(transfer, e);
    }
    if (pending.isEmpty) {
      transfer.setStatus(TransferStatus.done);
    } else {
      _sessions[id] = session;
    }
    return _json(req, 200, {
      'session': id,
      'receiver': delegate.selfInfo.toJson(),
      if (newToken != null) 'token': newToken,
    });
  }

  Future<void> _handleUpload(
      HttpRequest req, String sessionId, String itemId) async {
    final session = _sessions[sessionId];
    if (session == null) return _json(req, 404, {'error': 'no_session'});
    if (session.canceled) return _abortRequest(req, 410);

    final q = req.uri.queryParameters;
    final parts = int.tryParse(q['parts'] ?? '1') ?? -1;
    final part = int.tryParse(q['part'] ?? '0') ?? -1;
    final offset = int.tryParse(q['offset'] ?? '0') ?? -1;
    final length = req.contentLength;
    if (parts < 1 || parts > 16 || part < 0 || part >= parts || offset < 0) {
      return _json(req, 400, {'error': 'bad_range'});
    }

    var state = session.active[itemId];
    if (state == null) {
      final entry = session.pending.remove(itemId);
      if (entry == null) return _json(req, 409, {'error': 'no_item'});
      state = _ItemState(entry, parts);
      session.active[itemId] = state;
      entry.status = TransferStatus.transferring;
      entry.bytesDone = 0;
    }
    final entry = state.entry;
    final rangeOk = parts == 1
        ? offset == 0
        : length >= 0 && entry.size >= 0 && offset + length <= entry.size;
    if (state.parts != parts || state.failed || !rangeOk ||
        !state.started.add(part)) {
      return _json(req, 409, {'error': 'bad_part'});
    }

    final transfer = session.transfer;
    session.touch();
    session.uploads.add(req);
    if (transfer.status == TransferStatus.waiting) {
      transfer.setStatus(TransferStatus.transferring);
    }
    transfer.entryChanged();

    final item = state;
    var received = 0;
    try {
      final writer = await (item.writer ??=
          delegate.sink.open(entry.name, entry.mime, entry.size));
      final buffer = ChunkBuffer();
      var position = offset;
      await for (final chunk in req) {
        if (session.canceled || item.failed) throw const _Canceled();
        received += chunk.length;
        entry.bytesDone += chunk.length;
        if ((length >= 0 && received > length) ||
            (entry.size >= 0 && entry.bytesDone > entry.size)) {
          throw const FormatException('more data than announced');
        }
        final block = buffer.add(chunk);
        if (block != null) {
          await writer.write(position, block);
          position += block.length;
        }
        session.touch();
        transfer.reportProgress();
      }
      if (session.canceled || item.failed) throw const _Canceled();
      final rest = buffer.flush();
      if (rest != null) await writer.write(position, rest);
      if (length >= 0 && received != length) {
        throw const FormatException('incomplete');
      }
      item.finished.add(part);
      if (item.complete) {
        if (entry.size >= 0 && entry.bytesDone != entry.size) {
          throw const FormatException('incomplete');
        }
        final saved = await writer.finish();
        entry.name = saved.name;
        entry.location = saved.location;
        entry.status = TransferStatus.done;
        session.active.remove(itemId);
      }
      await _json(req, 200, {'ok': true});
    } catch (e) {
      if (!item.failed) {
        item.failed = true;
        session.active.remove(itemId);
        entry.status =
            session.canceled ? TransferStatus.canceled : TransferStatus.failed;
        final writer = item.writer;
        if (writer != null) {
          unawaited(writer.then((w) => w.abort()).catchError((_) {}));
        }
      }
      entry.bytesDone = (entry.bytesDone - received).clamp(0, 1 << 62);
      if (session.canceled) {
        await _abortRequest(req, 410);
      } else {
        try {
          await _json(req, 500, {'error': 'write_failed'});
        } catch (_) {}
      }
    } finally {
      session.uploads.remove(req);
      transfer.entryChanged();
      _checkComplete(session);
    }
  }

  Future<void> _abortRequest(HttpRequest req, int status) async {
    try {
      req.response.statusCode = status;
      req.response.headers.persistentConnection = false;
      final socket = await req.response.detachSocket(writeHeaders: true);
      socket.destroy();
    } catch (_) {}
  }

  Future<void> _handleCancel(HttpRequest req, String id) async {
    final offer = _offers[id];
    if (offer != null) {
      offer.respond(const OfferDecision.decline());
    }
    final session = _sessions[id];
    if (session != null) {
      _cancelSession(session, TransferStatus.canceled, 'Avbruten av avsändaren');
    }
    return _json(req, 200, {'ok': true});
  }

  void _cancelSession(_Session s, TransferStatus status, String reason) {
    if (s.canceled) return;
    s.canceled = true;
    for (final e in s.pending.values) {
      e.status = status;
    }
    s.pending.clear();
    for (final item in s.active.values) {
      if (!item.complete) {
        item.failed = true;
        item.entry.status = status;
        final writer = item.writer;
        if (writer != null) {
          unawaited(writer.then((w) => w.abort()).catchError((_) {}));
        }
      }
    }
    s.transfer.setStatus(status, error: reason);
    if (s.uploads.isEmpty) _sessions.remove(s.transfer.id);
  }

  void _checkComplete(_Session s) {
    if (s.pending.isNotEmpty || s.uploads.isNotEmpty) return;
    // Delar av en fil som fortfarande väntas.
    if (!s.canceled && s.active.values.any((i) => !i.failed && !i.complete)) {
      return;
    }
    _sessions.remove(s.transfer.id);
    final t = s.transfer;
    if (t.status.isFinished) return;
    final files = t.entries.where((e) => e.kind == ItemKind.file);
    if (files.every((e) => e.status == TransferStatus.done)) {
      t.setStatus(TransferStatus.done);
    } else if (files.any((e) => e.status == TransferStatus.canceled)) {
      t.setStatus(TransferStatus.canceled, error: 'Avbruten');
    } else {
      t.setStatus(TransferStatus.failed, error: 'Alla filer kom inte fram');
    }
  }

  void _sweep() {
    final now = DateTime.now();
    for (final s in _sessions.values.toList()) {
      if (s.uploads.isEmpty && now.difference(s.lastActivity) > _idleTimeout) {
        _cancelSession(s, TransferStatus.failed, 'Avsändaren slutade svara');
        _sessions.remove(s.transfer.id);
      }
    }
  }
}

class _Canceled implements Exception {
  const _Canceled();
}
