import 'dart:io';
import 'dart:typed_data';

import 'transfer.dart';
import 'util.dart';

/// Sparar mottagna filer i en vanlig mapp (används på Windows).
class DirectoryReceiveSink implements ReceiveSink {
  DirectoryReceiveSink(this.directory);

  /// Kan ändras i inställningarna.
  Directory Function() directory;

  @override
  Future<ReceiveWriter> open(String fileName, String? mime, int size) async {
    final dir = directory();
    await dir.create(recursive: true);
    final path = uniqueFilePath(dir, sanitizeFileName(fileName));
    final partFile = File('$path.part');
    final raf = await partFile.open(mode: FileMode.write);
    return _FileWriter(File(path), partFile, raf);
  }
}

class _FileWriter implements ReceiveWriter {
  _FileWriter(this.target, this.part, this.raf);
  final File target;
  final File part;
  final RandomAccessFile raf;
  bool _closed = false;

  /// Skrivningar köas så att bara en sker åt gången i filen.
  Future<void> _tail = Future.value();
  int _position = 0;

  @override
  Future<void> write(int offset, Uint8List data) {
    final next = _tail.then((_) async {
      if (_closed) throw const FileSystemException('Filen är stängd');
      if (_position != offset) await raf.setPosition(offset);
      await raf.writeFrom(data);
      _position = offset + data.length;
    });
    // En misslyckad skrivning ska inte stoppa kön för andra delar.
    _tail = next.catchError((_) {});
    return next;
  }

  @override
  Future<SavedFile> finish() async {
    await _tail;
    _closed = true;
    await raf.close();
    var dest = target;
    if (await dest.exists()) {
      dest = File(uniqueFilePath(dest.parent, dest.uri.pathSegments.last));
    }
    final saved = await part.rename(dest.path);
    return SavedFile(
      name: saved.uri.pathSegments.last,
      location: saved.path,
    );
  }

  @override
  Future<void> abort() async {
    if (!_closed) {
      _closed = true;
      await _tail;
      try {
        await raf.close();
      } catch (_) {}
    }
    try {
      if (await part.exists()) await part.delete();
    } catch (_) {}
  }
}
