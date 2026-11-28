import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/settings.dart';
import '../core/client.dart';
import '../core/local_sink.dart';
import '../core/protocol.dart';
import '../core/transfer.dart';
import 'platform.dart';

class DesktopAppPlatform extends AppPlatform {
  @override
  DevicePlatform get kind => Platform.isWindows
      ? DevicePlatform.windows
      : Platform.isMacOS
          ? DevicePlatform.macos
          : DevicePlatform.linux;

  @override
  Future<String> defaultDeviceName() async {
    final user = Platform.environment['USERNAME'] ??
        Platform.environment['USER'] ??
        '';
    final first = user.split(RegExp(r'[ ._-]')).first;
    if (first.isNotEmpty && first.length <= 20) {
      final pretty = first[0].toUpperCase() + first.substring(1);
      final genitive = pretty.toLowerCase().endsWith('s') ? pretty : '${pretty}s';
      return '$genitive dator';
    }
    final host = Platform.localHostname;
    return host.isNotEmpty ? host : 'Min dator';
  }

  @override
  Future<Directory> dataDirectory() => getApplicationSupportDirectory();

  Directory _defaultReceiveDir() {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    final sep = Platform.pathSeparator;
    return Directory('$home${sep}Downloads${sep}FastShare');
  }

  Directory receiveDirectory(AppSettings settings) {
    final custom = settings.receiveDir;
    if (custom != null && custom.isNotEmpty) return Directory(custom);
    return _defaultReceiveDir();
  }

  @override
  ReceiveSink receiveSink(AppSettings settings) =>
      DirectoryReceiveSink(() => receiveDirectory(settings));

  @override
  Future<List<OutgoingFile>> pickFiles() async {
    final files = await openFiles();
    return filesFromPaths(files.map((f) => f.path));
  }

  /// Gör om sökvägar (från dra-och-släpp eller "Skicka till") till filer.
  /// Mappar packas upp till filerna de innehåller.
  static List<OutgoingFile> filesFromPaths(Iterable<String> paths) {
    final result = <OutgoingFile>[];
    for (final path in paths) {
      final type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.file) {
        result.add(LocalOutgoingFile(File(path)));
      } else if (type == FileSystemEntityType.directory) {
        final dir = Directory(path);
        final base = dir.parent.path.length + 1;
        for (final entity in dir.listSync(recursive: true, followLinks: false)) {
          if (entity is File) {
            // Behåll mappnamnet i filnamnet så att filerna går att känna igen.
            final relative = entity.path.substring(base);
            result.add(LocalOutgoingFile(entity,
                name: relative.replaceAll(Platform.pathSeparator, ' – ')));
          }
        }
      }
    }
    return result;
  }

  @override
  Future<bool> openEntry(TransferEntry entry) async {
    final location = entry.location;
    if (location == null || !File(location).existsSync()) return false;
    return launchUrl(Uri.file(location));
  }

  @override
  Future<void> revealEntry(TransferEntry entry) async {
    final location = entry.location;
    if (location == null) return;
    if (Platform.isWindows && File(location).existsSync()) {
      await Process.run('explorer.exe', ['/select,', location]);
      return;
    }
    await launchUrl(Uri.directory(File(location).parent.path));
  }

  @override
  Future<void> openReceivedFolder(AppSettings settings) async {
    final dir = receiveDirectory(settings);
    await dir.create(recursive: true);
    if (Platform.isWindows) {
      await Process.run('explorer.exe', [dir.path]);
    } else {
      await launchUrl(Uri.directory(dir.path));
    }
  }

  @override
  Future<void> openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  String receivedFolderLabel(AppSettings settings) =>
      receiveDirectory(settings).path;
}
