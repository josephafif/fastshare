// Ritar upp skärmarna som bilder (test/goldens/*.png) så att designen kan
// granskas utan telefon eller Windows-dator.
//
// Skapa om bilderna: flutter test --update-goldens test/ui_preview_test.dart
@Tags(['preview'])
library;

import 'dart:io';

import 'package:fastshare/app/controller.dart';
import 'package:fastshare/app/settings.dart';
import 'package:fastshare/core/local_sink.dart';
import 'package:fastshare/core/protocol.dart';
import 'package:fastshare/core/server.dart';
import 'package:fastshare/core/transfer.dart';
import 'package:fastshare/core/trust.dart';
import 'package:fastshare/core/util.dart';
import 'package:fastshare/platform/platform.dart';
import 'package:fastshare/ui/home_page.dart';
import 'package:fastshare/ui/share_sheet.dart';
import 'package:fastshare/ui/theme.dart';
import 'package:fastshare/ui/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class FakePlatform extends AppPlatform {
  FakePlatform(this.dir, {required this.desktop});
  final Directory dir;
  final bool desktop;

  @override
  DevicePlatform get kind =>
      desktop ? DevicePlatform.windows : DevicePlatform.android;
  @override
  Future<String> defaultDeviceName() async => desktop ? 'Min dator' : 'Pixel 9';
  @override
  Future<Directory> dataDirectory() async => dir;
  @override
  ReceiveSink receiveSink(AppSettings settings) => DirectoryReceiveSink(() => dir);
  @override
  Future<List<OutgoingFile>> pickFiles() async => [];
  @override
  Future<bool> openEntry(TransferEntry entry) async => true;
  @override
  Future<void> revealEntry(TransferEntry entry) async {}
  @override
  Future<void> openReceivedFolder(AppSettings settings) async {}
  @override
  Future<void> openUrl(String url) async {}
  @override
  String receivedFolderLabel(AppSettings settings) =>
      desktop ? r'C:\Users\Anna\Downloads\FastShare' : 'Hämtade filer › FastShare';
}

Future<void> loadFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? '';
  final dir = '$root/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final w in ['Regular', 'Medium', 'Bold']) {
    roboto.addFont(File('$dir/Roboto-$w.ttf')
        .readAsBytes()
        .then((b) => ByteData.view(b.buffer)));
  }
  await roboto.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(File('$dir/MaterialIcons-Regular.otf')
        .readAsBytes()
        .then((b) => ByteData.view(b.buffer)));
  await icons.load();
}

DeviceInfo device(String name, DevicePlatform platform) => DeviceInfo(
      id: randomId(),
      name: name,
      platform: platform,
      port: 48621,
      fingerprint: 'a' * 64,
    );

Transfer finished(String peer, DevicePlatform platform, List<(String, int)> files,
    {TransferDirection direction = TransferDirection.incoming,
    TransferStatus status = TransferStatus.done,
    Duration ago = Duration.zero,
    String? text}) {
  final entries = [
    for (final f in files)
      TransferEntry(
          id: randomToken(4),
          kind: ItemKind.file,
          name: f.$1,
          size: f.$2,
          status: status,
          location: '/tmp/${f.$1}'),
    if (text != null)
      TransferEntry(
          id: randomToken(4),
          kind: ItemKind.text,
          name: 'Text',
          size: text.length,
          text: text,
          status: TransferStatus.done),
  ];
  return Transfer(
    id: randomToken(),
    direction: direction,
    peerId: 'x',
    peerName: peer,
    peerPlatform: platform,
    entries: entries,
    startedAt: DateTime.now().subtract(ago),
    status: status,
  );
}

Future<AppController> makeApp(WidgetTester tester, {required bool desktop}) async {
  final dir = Directory.systemTemp.createTempSync('fs_preview');
  final app = AppController(
      platform: FakePlatform(dir, desktop: desktop), receive: true);
  await tester.runAsync(() async {
    await app.init();
    await app.stop(); // inget riktigt nätverk i förhandsbilderna
  });
  return app;
}

Widget wrap(AppController app, Widget child, Brightness b) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(b),
      home: child,
    );

void main() {
  setUpAll(loadFonts);

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    final b = dark ? Brightness.dark : Brightness.light;

    testWidgets('desktop home $mode', (tester) async {
      tester.view.physicalSize = const Size(440 * 2, 760 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final app = await makeApp(tester, desktop: true);
      final phone = device('Pixel 9', DevicePlatform.android);
      await tester.runAsync(() async {
        await app.trust.add(TrustedPeer(
            id: phone.id,
            name: phone.name,
            platform: phone.platform,
            fingerprint: phone.fingerprint,
            token: 't'));
        app.peers.see(phone, '192.168.1.23');
        await app.trust.add(TrustedPeer(
            id: 'old',
            name: 'Surfplatta',
            platform: DevicePlatform.android,
            fingerprint: 'b' * 64,
            token: 't'));
        await app.history.add(finished('Pixel 9', DevicePlatform.android,
            [('IMG_20261128_141233.jpg', 3400000)], ago: const Duration(minutes: 3)));
        await app.history.add(finished('Pixel 9', DevicePlatform.android, [],
            text: 'https://www.uu.se/student', ago: const Duration(minutes: 1)));
        await app.history.add(finished('Pixel 9', DevicePlatform.android,
            [('Semester.mp4', 812000000), ('Strand.jpg', 2100000)]));
      });
      final active = finished('Pixel 9', DevicePlatform.android,
          [('Föreläsning 5.pdf', 48000000), ('Anteckningar.docx', 120000)],
          direction: TransferDirection.outgoing,
          status: TransferStatus.transferring);
      active.entries.first.bytesDone = 29000000;
      active.speed = 41300000;
      app.active.add(active);
      await tester.pumpWidget(wrap(app, HomePage(app: app), b));
      await tester.pump(const Duration(milliseconds: 500));
      await expectLater(find.byType(HomePage), matchesGoldenFile('goldens/desktop_home_$mode.png'));
    });

    testWidgets('mobile home $mode', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 900 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final app = await makeApp(tester, desktop: false);
      final pc = device('Annas dator', DevicePlatform.windows);
      await tester.runAsync(() async {
        await app.trust.add(TrustedPeer(
            id: pc.id,
            name: pc.name,
            platform: pc.platform,
            fingerprint: pc.fingerprint,
            token: 't'));
        app.peers.see(pc, '192.168.1.10');
        app.peers.see(device('Jobbdatorn', DevicePlatform.windows), '192.168.1.44');
        await app.history.add(finished('Annas dator', DevicePlatform.windows,
            [('Rapport_slutversion.pdf', 1840000)], ago: const Duration(days: 1)));
        await app.history.add(finished('Annas dator', DevicePlatform.windows,
            [('IMG_4411.HEIC', 2600000), ('IMG_4412.HEIC', 2500000), ('IMG_4413.HEIC', 2700000)],
            direction: TransferDirection.outgoing, ago: const Duration(hours: 2)));
        await app.history.add(finished('Annas dator', DevicePlatform.windows,
            [('Musik.zip', 54000000)],
            status: TransferStatus.failed, ago: const Duration(minutes: 10)));
      });
      await tester.pumpWidget(wrap(app, HomePage(app: app), b));
      await tester.pump(const Duration(milliseconds: 500));
      await expectLater(find.byType(HomePage), matchesGoldenFile('goldens/mobile_home_$mode.png'));
    });

    testWidgets('mobile empty $mode', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 900 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final app = await makeApp(tester, desktop: false);
      await tester.pumpWidget(wrap(app, HomePage(app: app), b));
      await tester.pump(const Duration(milliseconds: 700));
      await expectLater(find.byType(HomePage), matchesGoldenFile('goldens/mobile_empty_$mode.png'));
    });

    testWidgets('share sheet $mode', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 900 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('fastshare/io'),
        (call) async => {
          'files': [
            {'uri': 'content://x/1', 'name': 'IMG_20261128_141233.jpg', 'size': 3400000, 'seekable': true},
            {'uri': 'content://x/2', 'name': 'IMG_20261128_141240.jpg', 'size': 3100000, 'seekable': true},
          ],
          'texts': <String>[],
        },
      );
      final app = await makeApp(tester, desktop: false);
      final pc = device('Annas dator', DevicePlatform.windows);
      await tester.runAsync(() async {
        await app.trust.add(TrustedPeer(
            id: pc.id, name: pc.name, platform: pc.platform,
            fingerprint: pc.fingerprint, token: 't'));
        app.peers.see(pc, '192.168.1.10');
        app.peers.see(device('Jobbdatorn', DevicePlatform.windows), '192.168.1.44');
      });
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(b).copyWith(scaffoldBackgroundColor: Colors.transparent),
        home: Stack(children: [
          // Låtsas-bakgrund: appen man delar från.
          Positioned.fill(child: ColoredBox(color: dark ? const Color(0xFF222222) : const Color(0xFFDDE3EA))),
          ShareSheet(app: app),
        ]),
      ));
      await tester.pump(const Duration(milliseconds: 600));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/share_sheet_$mode.png'));
    });

    testWidgets('offer prompt $mode', (tester) async {
      tester.view.physicalSize = const Size(440 * 2, 560 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final offer = IncomingOffer(
        id: 'x' * 20,
        sender: device('Pixel 9', DevicePlatform.android),
        address: '192.168.1.23',
        items: const [
          OfferItem(id: 'f1', kind: ItemKind.file, name: 'IMG_4411.jpg', size: 3200000),
          OfferItem(id: 'f2', kind: ItemKind.file, name: 'IMG_4412.jpg', size: 2900000),
          OfferItem(id: 'f3', kind: ItemKind.file, name: 'Video.mp4', size: 98000000),
        ],
      );
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(b),
        home: Builder(builder: (context) {
          return Scaffold(
            body: Center(
              child: Dialog(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 26, 22, 20),
                    child: OfferPrompt(offer: offer, onRespond: (_, _) {}),
                  ),
                ),
              ),
            ),
          );
        }),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/offer_$mode.png'));
    });
  }
}
