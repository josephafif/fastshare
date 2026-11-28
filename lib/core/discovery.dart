import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'client.dart';
import 'protocol.dart';

class DiscoveryEvent {
  const DiscoveryEvent(this.info, this.address, {this.bye = false});
  final DeviceInfo info;
  final String address;
  final bool bye;
}

/// Hittar andra FastShare-enheter på samma nätverk, utan att du behöver
/// skriva in några IP-adresser. Enheterna ropar ut "här är jag" med små
/// UDP-meddelanden (multicast och broadcast).
class Discovery {
  Discovery({
    required this.selfInfo,
    this.port = kDiscoveryPort,
    this.passive = false,
  });

  final DeviceInfo Function() selfInfo;
  final int port;

  /// En passiv instans (delningsarket på Android) letar efter andra men tar
  /// inte emot något själv, så andra ska inte visa den som mottagare.
  final bool passive;

  final _events = StreamController<DiscoveryEvent>.broadcast();
  Stream<DiscoveryEvent> get events => _events.stream;

  RawDatagramSocket? _socket;
  List<InternetAddress> _localAddresses = [];
  Timer? _announceTimer;
  Timer? _interfaceTimer;
  final Map<String, DateTime> _lastReply = {};
  bool _listening = false;

  bool get isRunning => _socket != null;

  /// Är detta en adress på den här enheten?
  bool isLocalAddress(String address) =>
      _localAddresses.any((a) => a.address == address);

  Future<void> start({Duration announceEvery = const Duration(seconds: 10)}) async {
    if (_socket != null) return;
    final group = InternetAddress(kMulticastGroup);
    RawDatagramSocket socket;
    try {
      socket = await _bind(port);
      _listening = true;
    } catch (_) {
      // Porten är upptagen; vi kan fortfarande skicka men inte lyssna.
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _listening = false;
    }
    _socket = socket;
    socket.broadcastEnabled = true;
    socket.multicastHops = 1;
    try {
      socket.multicastLoopback = true;
    } catch (_) {}
    socket.listen(_onSocketEvent, onError: (_) {});
    await _refreshInterfaces(group);
    announce(query: true);
    _announceTimer = Timer.periodic(announceEvery, (_) => announce());
    _interfaceTimer = Timer.periodic(
        const Duration(seconds: 20), (_) => _refreshInterfaces(group));
  }

  Future<RawDatagramSocket> _bind(int port) async {
    if (!Platform.isWindows) {
      try {
        return await RawDatagramSocket.bind(InternetAddress.anyIPv4, port,
            reuseAddress: true, reusePort: true);
      } catch (_) {}
    }
    return RawDatagramSocket.bind(InternetAddress.anyIPv4, port,
        reuseAddress: true);
  }

  final Set<String> _joined = {};

  Future<void> _refreshInterfaces(InternetAddress group) async {
    final socket = _socket;
    if (socket == null) return;
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final addresses = <InternetAddress>[];
      for (final iface in interfaces) {
        final usable = iface.addresses
            .where((a) => !a.isLinkLocal && !a.isLoopback)
            .toList();
        if (usable.isEmpty) continue;
        addresses.addAll(usable);
        if (_listening && _joined.add('${iface.name}/${usable.first.address}')) {
          try {
            socket.joinMulticast(group, iface);
          } catch (_) {}
        }
      }
      _localAddresses = addresses;
      if (_listening && _joined.isEmpty) {
        try {
          socket.joinMulticast(group);
          _joined.add('default');
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Skickar ut vem vi är. Med [query] ber vi andra att svara direkt.
  void announce({bool query = false, bool bye = false}) {
    final socket = _socket;
    if (socket == null) return;
    final data = utf8.encode(jsonEncode({
      ...selfInfo().toJson(),
      if (query) 'query': true,
      if (bye) 'bye': true,
      if (passive) 'passive': true,
    }));
    final group = InternetAddress(kMulticastGroup);
    final targets = <InternetAddress>{
      InternetAddress('255.255.255.255'),
    };
    for (final local in _localAddresses) {
      // Skicka multicast via varje nätverkskort, så att det inte hamnar på
      // fel kort (t.ex. ett VPN- eller virtuellt nätverk på datorn).
      try {
        socket.setRawOption(RawSocketOption(
          RawSocketOption.levelIPv4,
          RawSocketOption.IPv4MulticastInterface,
          local.rawAddress,
        ));
      } catch (_) {}
      _send(socket, data, group);
      final b = local.rawAddress;
      targets.add(InternetAddress('${b[0]}.${b[1]}.${b[2]}.255'));
    }
    if (_localAddresses.isEmpty) _send(socket, data, group);
    for (final t in targets) {
      _send(socket, data, t);
    }
  }

  /// Skickar ett meddelande direkt till en viss adress.
  void announceTo(String address) {
    final socket = _socket;
    if (socket == null) return;
    final data = utf8.encode(jsonEncode({
      ...selfInfo().toJson(),
      if (passive) 'passive': true,
    }));
    try {
      _send(socket, data, InternetAddress(address));
    } catch (_) {}
  }

  void _send(RawDatagramSocket socket, List<int> data, InternetAddress to) {
    try {
      socket.send(data, to, port);
    } catch (_) {}
  }

  void _onSocketEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final socket = _socket;
    if (socket == null) return;
    Datagram? dg;
    while ((dg = socket.receive()) != null) {
      _handleDatagram(dg!);
    }
  }

  void _handleDatagram(Datagram dg) {
    if (dg.data.length > 4096) return;
    Object? json;
    try {
      json = jsonDecode(utf8.decode(dg.data));
    } catch (_) {
      return;
    }
    final info = DeviceInfo.tryParse(json);
    if (info == null || info.id == selfInfo().id) return;
    final map = json as Map;
    final address = dg.address.address;
    if (map['passive'] != true) {
      _events.add(DiscoveryEvent(info, address, bye: map['bye'] == true));
    }
    if (map['query'] == true) {
      // Svara, men inte oftare än en gång per sekund och avsändare.
      final now = DateTime.now();
      final last = _lastReply[info.id];
      if (last == null || now.difference(last).inMilliseconds > 1000) {
        _lastReply[info.id] = now;
        announceTo(address);
        announce();
      }
    }
  }

  Future<void> stop({bool sayBye = true}) async {
    if (sayBye) announce(bye: true);
    _announceTimer?.cancel();
    _interfaceTimer?.cancel();
    _announceTimer = null;
    _interfaceTimer = null;
    _joined.clear();
    _socket?.close();
    _socket = null;
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
  }

  /// Lokala IPv4-adresser på privata nätverk (wifi, ethernet).
  static Future<List<InternetAddress>> privateAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      return [
        for (final i in interfaces)
          for (final a in i.addresses)
            if (_isPrivate(a)) a,
      ];
    } catch (_) {
      return const [];
    }
  }

  static bool _isPrivate(InternetAddress a) {
    final b = a.rawAddress;
    if (b.length != 4) return false;
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }

  /// Sista utvägen om UDP-meddelanden blockeras av routern: fråga varje
  /// adress i det lokala nätet (x.x.x.1–254) direkt.
  static Stream<DiscoveryEvent> scanSubnets({
    required String selfId,
    int port = kDefaultServerPort,
    int concurrency = 64,
    Duration connectTimeout = const Duration(milliseconds: 700),
  }) async* {
    final locals = await privateAddresses();
    final prefixes = <String>{};
    final own = <String>{};
    for (final a in locals) {
      final b = a.rawAddress;
      prefixes.add('${b[0]}.${b[1]}.${b[2]}');
      own.add(a.address);
    }
    final hosts = <String>[
      for (final p in prefixes.take(3))
        for (var i = 1; i < 255; i++)
          if (!own.contains('$p.$i')) '$p.$i',
    ];
    final controller = StreamController<DiscoveryEvent>();
    var index = 0;
    var running = 0;

    void startNext() {
      while (running < concurrency && index < hosts.length) {
        final host = hosts[index++];
        running++;
        () async {
          try {
            final socket = await Socket.connect(host, port, timeout: connectTimeout);
            socket.destroy();
            final info = await ShareClient.probe(host, port,
                timeout: const Duration(seconds: 2));
            if (info != null && info.id != selfId && !controller.isClosed) {
              controller.add(DiscoveryEvent(info, host));
            }
          } catch (_) {
          } finally {
            running--;
            if (index >= hosts.length && running == 0) {
              await controller.close();
            } else {
              startNext();
            }
          }
        }();
      }
    }

    if (hosts.isEmpty) return;
    startNext();
    yield* controller.stream;
  }
}
