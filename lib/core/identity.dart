import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';

import 'protocol.dart';
import 'util.dart';

/// Enhetens "id-kort": ett unikt id, ett namn och ett eget TLS-certifikat
/// som gör att anslutningarna är krypterade.
class Identity {
  Identity._({
    required this.id,
    required this.name,
    required this.certPem,
    required this.keyPem,
    required this.fingerprint,
  });

  final String id;
  String name;
  final String certPem;
  final String keyPem;
  final String fingerprint;

  static const _fileName = 'identity.json';

  static Future<Identity> loadOrCreate(
    Directory dir, {
    required String defaultName,
  }) async {
    final file = File('${dir.path}${Platform.pathSeparator}$_fileName');
    final json = await readJsonFile(file);
    if (json is Map) {
      final id = json['id'];
      final name = json['name'];
      final cert = json['cert'];
      final key = json['key'];
      if (id is String && cert is String && key is String) {
        try {
          final identity = Identity._(
            id: id,
            name: name is String && name.trim().isNotEmpty ? name : defaultName,
            certPem: cert,
            keyPem: key,
            fingerprint: fingerprintOf(pemToDer(cert)),
          );
          // Kontrollera att certifikatet går att använda.
          identity.securityContext();
          return identity;
        } catch (_) {
          // Trasig fil: skapa en ny identitet nedan.
        }
      }
    }
    final generated = await Isolate.run(_generateCertificate);
    final identity = Identity._(
      id: randomId(),
      name: defaultName,
      certPem: generated.$1,
      keyPem: generated.$2,
      fingerprint: fingerprintOf(pemToDer(generated.$1)),
    );
    await identity._save(file);
    return identity;
  }

  /// Skapar en identitet direkt i minnet (används av tester).
  static Future<Identity> ephemeral(String name) async {
    final generated = await Isolate.run(_generateCertificate);
    return Identity._(
      id: randomId(),
      name: name,
      certPem: generated.$1,
      keyPem: generated.$2,
      fingerprint: fingerprintOf(pemToDer(generated.$1)),
    );
  }

  Future<void> saveTo(Directory dir) =>
      _save(File('${dir.path}${Platform.pathSeparator}$_fileName'));

  Future<void> _save(File file) => writeJsonFile(file, {
        'id': id,
        'name': name,
        'cert': certPem,
        'key': keyPem,
      });

  SecurityContext securityContext() {
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.useCertificateChainBytes(utf8.encode(certPem));
    ctx.usePrivateKeyBytes(utf8.encode(keyPem));
    return ctx;
  }

  DeviceInfo info({required DevicePlatform platform, required int port}) =>
      DeviceInfo(
        id: id,
        name: name,
        platform: platform,
        port: port,
        fingerprint: fingerprint,
      );
}

List<int> pemToDer(String pem) {
  final body = pem
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('-----'))
      .join();
  return base64.decode(body);
}

(String, String) _generateCertificate() {
  final pair = CryptoUtils.generateEcKeyPair();
  final privateKey = pair.privateKey as ECPrivateKey;
  final publicKey = pair.publicKey as ECPublicKey;
  final csr = X509Utils.generateEccCsrPem(
    {'CN': 'FastShare'},
    privateKey,
    publicKey,
  );
  final cert = X509Utils.generateSelfSignedCertificate(
    privateKey,
    csr,
    3650 * 3,
    serialNumber: DateTime.now().millisecondsSinceEpoch.toString(),
    notBefore: DateTime.now().subtract(const Duration(days: 2)),
  );
  return (cert, CryptoUtils.encodeEcPrivateKeyToPem(privateKey));
}
