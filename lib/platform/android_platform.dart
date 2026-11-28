import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app/settings.dart';
import '../core/protocol.dart';
import '../core/transfer.dart';
import '../core/util.dart';
import 'platform.dart';

const _ui = MethodChannel('fastshare/ui');
const _io = MethodChannel('fastshare/io');

/// Delade filer och text som kom in via delningsmenyn.
class SharedContent {
  const SharedContent(this.files, this.texts);
  final List<OutgoingFile> files;
  final List<String> texts;
  bool get isEmpty => files.isEmpty && texts.isEmpty;
}

class AndroidAppPlatform extends AppPlatform {
  @override
  DevicePlatform get kind => DevicePlatform.android;

  @override
  Future<String> defaultDeviceName() async {
    try {
      final name = await _ui.invokeMethod<String>('deviceName');
      if (name != null && name.trim().isNotEmpty) return name.trim();
    } catch (_) {}
    return 'Android-telefon';
  }

  @override
  Future<Directory> dataDirectory() => getApplicationSupportDirectory();

  @override
  ReceiveSink receiveSink(AppSettings settings) => _MediaStoreSink();

  @override
  Future<void> acquireNetwork() async {
    try {
      await _ui.invokeMethod('acquireMulticast');
    } catch (_) {}
  }

  @override
  Future<void> releaseNetwork() async {
    try {
      await _ui.invokeMethod('releaseMulticast');
    } catch (_) {}
  }

  @override
  Future<List<OutgoingFile>> pickFiles() async {
    final result = await _ui.invokeListMethod<Object?>('pickFiles');
    return _parseFiles(result);
  }

  static Future<SharedContent> sharedContent() async {
    final result = await _io.invokeMapMethod<String, Object?>('sharedItems');
    final files = _parseFiles(result?['files'] as List?);
    final texts = (result?['texts'] as List? ?? const [])
        .whereType<String>()
        .toList();
    return SharedContent(files, texts);
  }

  static void onNewShare(void Function() callback) {
    _ui.setMethodCallHandler((call) async {
      if (call.method == 'newShare') callback();
    });
  }

  static Future<void> finishActivity() async {
    try {
      await _ui.invokeMethod('finish');
    } catch (_) {
      await SystemNavigator.pop();
    }
  }

  static List<OutgoingFile> _parseFiles(List? raw) {
    final files = <OutgoingFile>[];
    for (final item in raw ?? const []) {
      if (item is! Map) continue;
      final uri = item['uri'];
      if (uri is! String) continue;
      files.add(ContentUriFile(
        uri: uri,
        name: item['name'] as String? ?? 'fil',
        size: (item['size'] as num?)?.toInt() ?? -1,
        mime: item['mime'] as String?,
        seekable: item['seekable'] as bool? ?? false,
      ));
    }
    return files;
  }

  @override
  Future<bool> openEntry(TransferEntry entry) async {
    final location = entry.location;
    if (location == null) return false;
    if (!location.startsWith('content:')) return false;
    try {
      return await _ui.invokeMethod<bool>(
              'openUri', {'uri': location, 'mime': entry.mime}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Android har ingen "visa i mapp", så vi öppnar Hämtade filer.
  @override
  Future<void> revealEntry(TransferEntry entry) async {
    try {
      await _ui.invokeMethod('openDownloads');
    } catch (_) {}
  }

  @override
  Future<void> openReceivedFolder(AppSettings settings) async {
    try {
      await _ui.invokeMethod('openDownloads');
    } catch (_) {}
  }

  @override
  Future<void> openUrl(String url) async {
    try {
      await _ui.invokeMethod('openUrl', {'url': url});
    } catch (_) {}
  }

  @override
  String receivedFolderLabel(AppSettings settings) =>
      'Hämtade filer › FastShare';
}

/// En fil som en annan app har delat med oss (content://-uri).
class ContentUriFile implements OutgoingFile {
  ContentUriFile({
    required this.uri,
    required this.name,
    required this.size,
    required this.mime,
    required this.seekable,
  });

  final String uri;
  @override
  final String name;
  @override
  final int size;
  @override
  final String? mime;
  @override
  final bool seekable;
  @override
  String? get location => uri;

  static const _chunk = 1 << 20;

  @override
  Stream<List<int>> openRead([int start = 0, int? end]) async* {
    final length = end == null ? -1 : end - start;
    final id = await _io.invokeMethod<int>('openRead', {
      'uri': uri,
      'offset': start,
      'length': length,
    });
    if (id == null) throw const FileSystemException('Kunde inte läsa filen');

    Future<Uint8List?> readChunk() =>
        _io.invokeMethod<Uint8List>('read', {'id': id, 'max': _chunk});

    // Läs nästa bit medan den föregående skickas.
    var next = readChunk();
    try {
      while (true) {
        final data = await next;
        if (data == null || data.isEmpty) break;
        next = readChunk();
        yield data;
      }
    } finally {
      next.ignore();
      try {
        await _io.invokeMethod('closeRead', {'id': id});
      } catch (_) {}
    }
  }
}

/// Sparar mottagna filer i Hämtade filer/FastShare.
class _MediaStoreSink implements ReceiveSink {
  @override
  Future<ReceiveWriter> open(String fileName, String? mime, int size) async {
    final id = await _io.invokeMethod<int>('createDownload', {
      'name': sanitizeFileName(fileName),
      'mime': mime,
    });
    if (id == null) throw const FileSystemException('Kunde inte spara filen');
    return _MediaStoreWriter(id, fileName);
  }
}

class _MediaStoreWriter implements ReceiveWriter {
  _MediaStoreWriter(this.id, this.fileName);
  final int id;
  final String fileName;
  bool _closed = false;

  @override
  Future<void> write(int offset, Uint8List data) async {
    if (_closed) throw const FileSystemException('Filen är stängd');
    await _io.invokeMethod('write', {'id': id, 'offset': offset, 'data': data});
  }

  @override
  Future<SavedFile> finish() async {
    _closed = true;
    final result =
        await _io.invokeMapMethod<String, Object?>('finishDownload', {'id': id});
    return SavedFile(
      name: result?['name'] as String? ?? fileName,
      location: result?['uri'] as String? ?? '',
    );
  }

  @override
  Future<void> abort() async {
    if (_closed) return;
    _closed = true;
    try {
      await _io.invokeMethod('abortDownload', {'id': id});
    } catch (_) {}
  }
}
