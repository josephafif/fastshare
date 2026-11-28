import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

final Random _random = Random.secure();

/// Slumpmässig, svårgissad sträng (base64url utan utfyllnad).
String randomToken([int bytes = 24]) {
  final data = Uint8List(bytes);
  for (var i = 0; i < bytes; i++) {
    data[i] = _random.nextInt(256);
  }
  return base64Url.encode(data).replaceAll('=', '');
}

String randomId() {
  final b = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    b[i] = _random.nextInt(256);
  }
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String fingerprintOf(List<int> der) => sha256.convert(der).toString();

/// Jämför två strängar utan att läcka information via tidsåtgång.
bool constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

const _windowsReserved = {
  'CON', 'PRN', 'AUX', 'NUL', //
  'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
  'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
};

/// Gör ett filnamn säkert att spara: tar bort sökvägar och tecken som inte
/// får finnas i filnamn på Windows eller Android.
String sanitizeFileName(String name) {
  var n = name.replaceAll('\\', '/');
  n = n.split('/').last;
  n = n.replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_');
  n = n.trim();
  while (n.endsWith('.') || n.endsWith(' ')) {
    n = n.substring(0, n.length - 1);
  }
  if (n.isEmpty || n == '.' || n == '..') n = 'fil';
  final base = n.split('.').first.toUpperCase();
  if (_windowsReserved.contains(base)) n = '_$n';
  if (n.length > 200) {
    final dot = n.lastIndexOf('.');
    final ext = dot > 0 && n.length - dot <= 16 ? n.substring(dot) : '';
    n = n.substring(0, 200 - ext.length) + ext;
  }
  return n;
}

/// Hittar ett ledigt filnamn i [dir], t.ex. "bild (1).jpg".
String uniqueFilePath(Directory dir, String fileName) {
  final sep = Platform.pathSeparator;
  var candidate = '${dir.path}$sep$fileName';
  if (!File(candidate).existsSync() && !File('$candidate.part').existsSync()) {
    return candidate;
  }
  final dot = fileName.lastIndexOf('.');
  final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
  final ext = dot > 0 ? fileName.substring(dot) : '';
  for (var i = 1; i < 10000; i++) {
    candidate = '${dir.path}$sep$stem ($i)$ext';
    if (!File(candidate).existsSync() && !File('$candidate.part').existsSync()) {
      return candidate;
    }
  }
  return '${dir.path}$sep$stem (${randomToken(4)})$ext';
}

String formatBytes(num bytes) {
  if (bytes < 0) return '';
  const units = ['B', 'kB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit++;
  }
  final text = unit == 0
      ? value.toStringAsFixed(0)
      : value >= 100
          ? value.toStringAsFixed(0)
          : value >= 10
              ? value.toStringAsFixed(1)
              : value.toStringAsFixed(2);
  return '${text.replaceAll('.', ',')} ${units[unit]}';
}

String formatSpeed(double bytesPerSecond) =>
    '${formatBytes(bytesPerSecond)}/s';

String? guessMime(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  return _mimeTypes[name.substring(dot + 1).toLowerCase()];
}

const _mimeTypes = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'heic': 'image/heic',
  'heif': 'image/heif',
  'bmp': 'image/bmp',
  'svg': 'image/svg+xml',
  'mp4': 'video/mp4',
  'mov': 'video/quicktime',
  'mkv': 'video/x-matroska',
  'webm': 'video/webm',
  'avi': 'video/x-msvideo',
  '3gp': 'video/3gpp',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'wav': 'audio/wav',
  'ogg': 'audio/ogg',
  'opus': 'audio/opus',
  'flac': 'audio/flac',
  'pdf': 'application/pdf',
  'zip': 'application/zip',
  'rar': 'application/vnd.rar',
  '7z': 'application/x-7z-compressed',
  'txt': 'text/plain',
  'csv': 'text/csv',
  'json': 'application/json',
  'html': 'text/html',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx':
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'apk': 'application/vnd.android.package-archive',
  'exe': 'application/vnd.microsoft.portable-executable',
};

/// Läser en JSON-fil, eller returnerar null om den saknas eller är trasig.
Future<Object?> readJsonFile(File file) async {
  try {
    if (!await file.exists()) return null;
    return jsonDecode(await file.readAsString());
  } catch (_) {
    return null;
  }
}

final Map<String, Future<void>> _writeQueues = {};
var _tmpCounter = 0;

/// Skriver JSON säkert: först till en temporär fil, sedan byts den ut.
/// Skrivningar till samma fil sker en i taget.
Future<void> writeJsonFile(File file, Object? data) {
  final key = file.absolute.path;
  final previous = _writeQueues[key] ?? Future<void>.value();
  final next = previous.catchError((_) {}).then((_) async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.${pid}_${_tmpCounter++}.tmp');
    await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(data),
        flush: true);
    await tmp.rename(file.path);
  });
  _writeQueues[key] = next;
  next.whenComplete(() {
    if (identical(_writeQueues[key], next)) _writeQueues.remove(key);
  }).ignore();
  return next;
}
