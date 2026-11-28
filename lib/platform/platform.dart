import 'dart:io';

import '../app/settings.dart';
import '../core/protocol.dart';
import '../core/transfer.dart';
import 'android_platform.dart';
import 'desktop_platform.dart';

/// Allt som skiljer sig mellan Android och Windows.
abstract class AppPlatform {
  static AppPlatform create() =>
      Platform.isAndroid ? AndroidAppPlatform() : DesktopAppPlatform();

  DevicePlatform get kind;
  bool get isDesktop => kind != DevicePlatform.android;

  Future<String> defaultDeviceName();
  Future<Directory> dataDirectory();
  ReceiveSink receiveSink(AppSettings settings);

  /// Gör att enheten kan höra andra enheter på wifi:t (Android).
  Future<void> acquireNetwork() async {}
  Future<void> releaseNetwork() async {}

  Future<List<OutgoingFile>> pickFiles();
  Future<bool> openEntry(TransferEntry entry);
  Future<void> revealEntry(TransferEntry entry);
  Future<void> openReceivedFolder(AppSettings settings);
  Future<void> openUrl(String url);

  /// Text som visar var mottagna filer hamnar.
  String receivedFolderLabel(AppSettings settings);
}
