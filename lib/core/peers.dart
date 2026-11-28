import 'dart:async';

import 'notifier.dart';

import 'client.dart';
import 'discovery.dart';
import 'protocol.dart';
import 'trust.dart';

/// En enhet som syns i listan.
class PeerView {
  PeerView({
    required this.id,
    required this.name,
    required this.platform,
    required this.online,
    required this.trusted,
    this.info,
    this.address,
  });

  final String id;
  final String name;
  final DevicePlatform platform;
  final bool online;
  final bool trusted;
  final DeviceInfo? info;
  final String? address;
}

class _Online {
  _Online(this.info, this.address, this.lastSeen);
  DeviceInfo info;
  String address;
  DateTime lastSeen;
}

/// Håller reda på vilka enheter som finns just nu: både de som hittas på
/// nätverket och de du har godkänt tidigare.
class PeerRegistry extends Notifier {
  PeerRegistry({
    required this.trust,
    required this.discovery,
    required this.selfId,
  }) {
    _sub = discovery.events.listen(_onEvent);
    trust.addListener(notifyListeners);
  }

  final TrustStore trust;
  final Discovery discovery;
  final String selfId;
  late final StreamSubscription<DiscoveryEvent> _sub;
  final Map<String, _Online> _online = {};
  Timer? _timer;
  bool _scanning = false;
  bool _probing = false;

  /// Hur länge en enhet räknas som online utan att höras av.
  static const expiry = Duration(seconds: 35);

  bool get isSearching => _scanning;

  void start() {
    _timer ??= Timer.periodic(const Duration(seconds: 10), (_) {
      _sweep();
      probeTrusted();
    });
    probeTrusted();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    stop();
    _sub.cancel();
    trust.removeListener(notifyListeners);
    super.dispose();
  }

  void _onEvent(DiscoveryEvent e) {
    if (e.info.id == selfId) return;
    if (e.bye) {
      if (_online.remove(e.info.id) != null) notifyListeners();
      return;
    }
    see(e.info, e.address);
  }

  /// Registrerar att en enhet hörts av på en viss adress.
  void see(DeviceInfo info, String address) {
    if (info.id == selfId) return;
    final trusted = trust[info.id];
    // En godkänd enhet måste ha samma certifikat som när den godkändes.
    if (trusted != null && trusted.fingerprint != info.fingerprint) return;
    final existing = _online[info.id];
    final changed = existing == null ||
        existing.address != address ||
        existing.info.name != info.name ||
        existing.info.port != info.port;
    if (existing == null) {
      _online[info.id] = _Online(info, address, DateTime.now());
    } else {
      existing
        ..info = info
        ..address = address
        ..lastSeen = DateTime.now();
    }
    if (trusted != null && changed) {
      unawaited(trust.touch(info.id,
          address: address, port: info.port, name: info.name));
    }
    if (changed) notifyListeners();
  }

  void _sweep() {
    final now = DateTime.now();
    final before = _online.length;
    _online.removeWhere((_, p) => now.difference(p.lastSeen) > expiry);
    if (_online.length != before) notifyListeners();
  }

  /// Kollar direkt om godkända enheter finns kvar på sin senaste adress.
  Future<void> probeTrusted() async {
    if (_probing) return;
    _probing = true;
    try {
      await Future.wait(trust.peers.map((peer) async {
        final address = peer.lastAddress;
        final port = peer.lastPort;
        if (address == null || port == null) return;
        final online = _online[peer.id];
        if (online != null &&
            DateTime.now().difference(online.lastSeen) <
                const Duration(seconds: 12)) {
          return;
        }
        final info = await ShareClient.probe(address, port,
            expectFingerprint: peer.fingerprint,
            timeout: const Duration(milliseconds: 1500));
        if (info != null && info.id == peer.id) see(info, address);
      }));
    } finally {
      _probing = false;
    }
  }

  /// Letar aktivt efter enheter: frågar via UDP, kollar kända adresser och
  /// söker vid behov igenom hela det lokala nätet.
  Future<void> refresh({bool allowScan = true}) async {
    discovery.announce(query: true);
    await probeTrusted();
    if (!allowScan || _scanning) return;
    // Vänta lite på svar innan vi gör den långsammare sökningen.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (_online.isNotEmpty) return;
    _scanning = true;
    notifyListeners();
    try {
      await for (final e in Discovery.scanSubnets(selfId: selfId)) {
        see(e.info, e.address);
      }
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  PeerView? byId(String id) {
    for (final p in peers) {
      if (p.id == id) return p;
    }
    return null;
  }

  List<PeerView> get peers {
    final result = <PeerView>[];
    for (final o in _online.values) {
      final t = trust[o.info.id];
      result.add(PeerView(
        id: o.info.id,
        name: o.info.name,
        platform: o.info.platform,
        online: true,
        trusted: t != null,
        info: o.info,
        address: o.address,
      ));
    }
    for (final t in trust.peers) {
      if (_online.containsKey(t.id)) continue;
      result.add(PeerView(
        id: t.id,
        name: t.name,
        platform: t.platform,
        online: false,
        trusted: true,
      ));
    }
    int rank(PeerView p) => p.online ? (p.trusted ? 0 : 1) : 2;
    result.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return result;
  }
}
