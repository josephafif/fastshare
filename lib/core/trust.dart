import 'dart:io';

import 'notifier.dart';

import 'protocol.dart';
import 'util.dart';

/// En enhet som du har godkänt. Filer från den tas emot direkt.
class TrustedPeer {
  TrustedPeer({
    required this.id,
    required this.name,
    required this.platform,
    required this.fingerprint,
    required this.token,
    this.lastAddress,
    this.lastPort,
    DateTime? addedAt,
  }) : addedAt = addedAt ?? DateTime.now();

  final String id;
  String name;
  DevicePlatform platform;
  final String fingerprint;

  /// Hemlig nyckel som båda enheterna delar efter godkännandet.
  final String token;
  String? lastAddress;
  int? lastPort;
  final DateTime addedAt;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'platform': platform.name,
        'fp': fingerprint,
        'token': token,
        if (lastAddress != null) 'lastAddress': lastAddress,
        if (lastPort != null) 'lastPort': lastPort,
        'addedAt': addedAt.toIso8601String(),
      };

  static TrustedPeer? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final fp = json['fp'];
    final token = json['token'];
    if (id is! String || fp is! String || token is! String) return null;
    return TrustedPeer(
      id: id,
      name: json['name'] as String? ?? 'Enhet',
      platform: DevicePlatform.parse(json['platform'] as String?),
      fingerprint: fp,
      token: token,
      lastAddress: json['lastAddress'] as String?,
      lastPort: json['lastPort'] as int?,
      addedAt: DateTime.tryParse(json['addedAt'] as String? ?? ''),
    );
  }
}

class TrustStore extends Notifier {
  TrustStore(this._file);

  /// Ett förråd som bara finns i minnet (för tester).
  TrustStore.memory() : _file = null;

  final File? _file;
  final Map<String, TrustedPeer> _peers = {};

  List<TrustedPeer> get peers => _peers.values.toList()
    ..sort((a, b) => a.addedAt.compareTo(b.addedAt));

  TrustedPeer? operator [](String id) => _peers[id];

  DateTime? _loadedStamp;

  /// Läser om filen om en annan del av appen (t.ex. delningsmenyn på
  /// Android) har ändrat den.
  Future<void> refresh() async {
    final file = _file;
    if (file == null) return;
    try {
      final stamp = await file.lastModified();
      if (_loadedStamp != null && stamp == _loadedStamp) return;
    } catch (_) {
      return;
    }
    await load();
  }

  Future<void> load() async {
    final file = _file;
    if (file == null) return;
    try {
      _loadedStamp = await file.lastModified();
    } catch (_) {
      _loadedStamp = null;
    }
    final json = await readJsonFile(file);
    _peers.clear();
    if (json is List) {
      for (final entry in json) {
        final peer = TrustedPeer.fromJson(entry);
        if (peer != null) _peers[peer.id] = peer;
      }
    }
    notifyListeners();
  }

  Future<void> _save() async {
    final file = _file;
    if (file == null) return;
    await writeJsonFile(file, _peers.values.map((p) => p.toJson()).toList());
    try {
      _loadedStamp = await file.lastModified();
    } catch (_) {}
  }

  Future<void> add(TrustedPeer peer) async {
    _peers[peer.id] = peer;
    notifyListeners();
    await _save();
  }

  Future<void> remove(String id) async {
    if (_peers.remove(id) != null) {
      notifyListeners();
      await _save();
    }
  }

  /// Uppdaterar senast kända adress och namn, utan att spara för ofta.
  Future<void> touch(String id,
      {String? address, int? port, String? name}) async {
    final peer = _peers[id];
    if (peer == null) return;
    var changed = false;
    if (address != null && peer.lastAddress != address) {
      peer.lastAddress = address;
      changed = true;
    }
    if (port != null && peer.lastPort != port) {
      peer.lastPort = port;
      changed = true;
    }
    if (name != null && name != peer.name) {
      peer.name = name;
      changed = true;
    }
    if (changed) {
      notifyListeners();
      await _save();
    }
  }

  /// Kontrollerar att en avsändare har rätt hemlig nyckel.
  bool verify(String peerId, String? token) {
    final peer = _peers[peerId];
    if (peer == null || token == null) return false;
    return constantTimeEquals(peer.token, token);
  }
}
