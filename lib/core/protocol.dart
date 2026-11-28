// Gemensamma konstanter och dataformat som telefonen och datorn använder
// för att prata med varandra.

const int kProtocolVersion = 1;
const String kAppTag = 'fastshare';

/// Multicast-adress och port där enheterna ropar ut att de finns.
const String kMulticastGroup = '239.255.77.77';
const int kDiscoveryPort = 48620;

/// Port där varje enhet tar emot filer (HTTPS). Om den är upptagen provas
/// de närmast följande portarna.
const int kDefaultServerPort = 48621;
const int kServerPortRange = 10;

enum DevicePlatform {
  windows,
  android,
  linux,
  macos,
  other;

  static DevicePlatform parse(String? value) {
    for (final p in DevicePlatform.values) {
      if (p.name == value) return p;
    }
    return DevicePlatform.other;
  }

  bool get isMobile => this == DevicePlatform.android;
}

/// Det en enhet berättar om sig själv.
class DeviceInfo {
  const DeviceInfo({
    required this.id,
    required this.name,
    required this.platform,
    required this.port,
    required this.fingerprint,
    this.version = kProtocolVersion,
  });

  final String id;
  final String name;
  final DevicePlatform platform;
  final int port;

  /// SHA-256 av enhetens TLS-certifikat. Används för att vara säker på att
  /// man pratar med rätt enhet.
  final String fingerprint;
  final int version;

  DeviceInfo copyWith({String? name, int? port}) => DeviceInfo(
        id: id,
        name: name ?? this.name,
        platform: platform,
        port: port ?? this.port,
        fingerprint: fingerprint,
        version: version,
      );

  Map<String, Object?> toJson() => {
        'app': kAppTag,
        'v': version,
        'id': id,
        'name': name,
        'platform': platform.name,
        'port': port,
        'fp': fingerprint,
      };

  static DeviceInfo? tryParse(Object? json) {
    if (json is! Map) return null;
    if (json['app'] != kAppTag) return null;
    final id = json['id'];
    final name = json['name'];
    final port = json['port'];
    final fp = json['fp'];
    if (id is! String || id.isEmpty || id.length > 64) return null;
    if (name is! String) return null;
    if (port is! int || port <= 0 || port > 65535) return null;
    if (fp is! String || fp.length != 64) return null;
    final v = json['v'];
    return DeviceInfo(
      id: id,
      name: _cleanName(name),
      platform: DevicePlatform.parse(json['platform'] as String?),
      port: port,
      fingerprint: fp.toLowerCase(),
      version: v is int ? v : 1,
    );
  }

  static String _cleanName(String name) {
    final trimmed = name.replaceAll(RegExp(r'[\x00-\x1f]'), '').trim();
    if (trimmed.isEmpty) return 'Okänd enhet';
    return trimmed.length > 60 ? trimmed.substring(0, 60) : trimmed;
  }
}

enum ItemKind { file, text }

/// En sak som ska skickas: en fil eller en text (t.ex. en länk).
class OfferItem {
  const OfferItem({
    required this.id,
    required this.kind,
    required this.name,
    this.size = 0,
    this.mime,
    this.text,
  });

  final String id;
  final ItemKind kind;
  final String name;

  /// Storlek i byte. -1 betyder okänd storlek.
  final int size;
  final String? mime;
  final String? text;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'name': name,
        'size': size,
        if (mime != null) 'mime': mime,
        if (text != null) 'text': text,
      };

  static OfferItem? tryParse(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final kind = json['kind'];
    if (id is! String || id.isEmpty || id.length > 64) return null;
    if (kind == 'text') {
      final text = json['text'];
      if (text is! String) return null;
      return OfferItem(
        id: id,
        kind: ItemKind.text,
        name: 'Text',
        size: text.length,
        text: text,
      );
    }
    if (kind != 'file') return null;
    final name = json['name'];
    final size = json['size'];
    if (name is! String || name.isEmpty) return null;
    if (size is! int || size < -1) return null;
    final mime = json['mime'];
    return OfferItem(
      id: id,
      kind: ItemKind.file,
      name: name,
      size: size,
      mime: mime is String ? mime : null,
    );
  }
}
