import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app/controller.dart';
import 'app/settings.dart';
import 'core/transfer.dart';
import 'platform/desktop_platform.dart';
import 'platform/platform.dart';
import 'platform/windows_shell.dart';
import 'ui/home_page.dart';
import 'ui/send_flow.dart';
import 'ui/share_sheet.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Startpunkt för appen (Windows och Android).
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final app = AppController(platform: AppPlatform.create());
  final startHidden = args.contains('--hidden');
  final filesFromArgs = args.where((a) => !a.startsWith('--')).toList();
  runApp(FastShareApp(
    app: app,
    startHidden: startHidden,
    initialFiles: filesFromArgs,
  ));
}

/// Startpunkt för delningsarket på Android (se ShareActivity.kt).
@pragma('vm:entry-point')
Future<void> shareMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final app = AppController(platform: AppPlatform.create(), receive: false);
  runApp(_ShareApp(app: app));
}

final _navigatorKey = GlobalKey<NavigatorState>();

class FastShareApp extends StatefulWidget {
  const FastShareApp({
    super.key,
    required this.app,
    this.startHidden = false,
    this.initialFiles = const [],
  });

  final AppController app;
  final bool startHidden;
  final List<String> initialFiles;

  @override
  State<FastShareApp> createState() => _FastShareAppState();
}

class _FastShareAppState extends State<FastShareApp>
    with WidgetsBindingObserver {
  late final Future<void> _init = _initialize();
  final _subs = <StreamSubscription<Object?>>[];
  final List<String> _pendingFiles = [];
  Timer? _filesDebounce;

  AppController get app => widget.app;
  WindowsShell get shell => WindowsShell.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> _initialize() async {
    final pending = await shell.init(startHidden: widget.startHidden);
    await app.init();
    if (shell.available) await _setupWindows();
    app.settings.addListener(_onSettingsChanged);
    _onSettingsChanged();
    _queueFiles([...widget.initialFiles, ...pending]);
  }

  Future<void> _setupWindows() async {
    // Första gången: starta med Windows så att datorn alltid kan ta emot.
    if (!app.settings.welcomed) {
      await shell.setAutostart(true);
      app.settings.welcomed = true;
      await app.settings.save();
    }
    await _updateTray();
    _subs.add(shell.trayMenu.listen(_onTrayMenu));
    _subs.add(shell.openFiles.listen(_queueFiles));
    _subs.add(shell.notificationClick.listen((_) {
      app.platform.openReceivedFolder(app.settings);
    }));
    _subs.add(app.events.listen(_onDesktopEvent));
  }

  Future<void> _updateTray() async {
    final autostart = await shell.getAutostart();
    await shell.setTrayMenu([
      const TrayItem(1, 'Öppna FastShare'),
      const TrayItem(2, 'Skicka filer…'),
      const TrayItem(3, 'Öppna mottagna filer'),
      const TrayItem.separator(),
      TrayItem(4, 'Starta med Windows', checked: autostart),
      const TrayItem.separator(),
      const TrayItem(99, 'Avsluta FastShare'),
    ]);
    await shell.setTrayTooltip('FastShare – ${app.identity.name}');
  }

  Future<void> _onTrayMenu(int id) async {
    switch (id) {
      case 1:
        await shell.show();
      case 2:
        await shell.show();
        final ctx = _navigatorKey.currentContext;
        if (ctx != null && ctx.mounted) await pickAndSend(ctx, app);
      case 3:
        await app.platform.openReceivedFolder(app.settings);
      case 4:
        await shell.setAutostart(!(await shell.getAutostart()));
        await _updateTray();
      case 99:
        await app.stop();
        await shell.quit();
    }
  }

  /// Filer från "Skicka till" i Utforskaren. Flera starter i snabb följd
  /// slås ihop till en överföring.
  void _queueFiles(List<String> files) {
    if (files.isEmpty) return;
    _pendingFiles.addAll(files);
    _filesDebounce?.cancel();
    _filesDebounce = Timer(const Duration(milliseconds: 400), () async {
      final paths = List<String>.of(_pendingFiles);
      _pendingFiles.clear();
      await _init;
      final ctx = _navigatorKey.currentContext;
      final outgoing = DesktopAppPlatform.filesFromPaths(paths);
      if (ctx == null || !ctx.mounted || outgoing.isEmpty) return;
      await sendTo(ctx, app, files: outgoing);
    });
  }

  void _onDesktopEvent(AppEvent event) {
    final notify = app.settings.notifications;
    switch (event) {
      case OfferEvent(:final offer):
        // Visa frågan direkt, även om fönstret är dolt.
        shell.show();
        shell.flash();
        if (!shell.visible) {
          shell.notify('${offer.sender.name} vill skicka något',
              'Öppna FastShare för att svara');
        }
      case TransferFinishedEvent(:final transfer):
        if (!notify || shell.visible) return;
        if (transfer.direction != TransferDirection.incoming ||
            transfer.status != TransferStatus.done ||
            transfer.fileCount == 0) {
          return;
        }
        shell.notify(
          'Mottaget från ${transfer.peerName}',
          describeEntries(transfer.entries),
        );
      case TextReceivedEvent(:final text, :final from, :final copied):
        if (!notify || shell.visible) return;
        shell.notify(
          copied ? 'Kopierat från $from' : 'Text från $from',
          text.length > 120 ? '${text.substring(0, 120)}…' : text,
        );
    }
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    setState(() {});
    if (shell.available) {
      final dark = _brightness() == Brightness.dark;
      final p = dark ? Palette.dark : Palette.light;
      shell.setCaptionColor(p.background.toARGB32(), dark: dark);
    }
  }

  Brightness _brightness() {
    if (!app.ready) {
      return WidgetsBinding.instance.platformDispatcher.platformBrightness;
    }
    return switch (app.settings.theme) {
      ThemePreference.light => Brightness.light,
      ThemePreference.dark => Brightness.dark,
      ThemePreference.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
    };
  }

  @override
  void didChangePlatformBrightness() => _onSettingsChanged();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (app.platform.isDesktop || !app.ready) return;
    // På telefonen: leta efter enheter igen när appen öppnas.
    if (state == AppLifecycleState.resumed) {
      unawaited(app.start());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brightness = _brightness();
    final p = brightness == Brightness.dark ? Palette.dark : Palette.light;
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness:
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
      systemNavigationBarIconBrightness:
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
    ));
    return MaterialApp(
      title: 'FastShare',
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(brightness),
      home: FutureBuilder<void>(
        future: _init,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _StartError(error: snapshot.error!);
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return Scaffold(
              backgroundColor: p.background,
              body: const Center(child: AppMark(size: 56)),
            );
          }
          return HomePage(app: app);
        },
      ),
    );
  }
}

class _ShareApp extends StatefulWidget {
  const _ShareApp({required this.app});
  final AppController app;

  @override
  State<_ShareApp> createState() => _ShareAppState();
}

class _ShareAppState extends State<_ShareApp> {
  @override
  void initState() {
    super.initState();
    widget.app.init();
  }

  @override
  Widget build(BuildContext context) {
    final brightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final theme = buildTheme(brightness);
    return MaterialApp(
      title: 'FastShare',
      debugShowCheckedModeBanner: false,
      theme: theme.copyWith(scaffoldBackgroundColor: Colors.transparent),
      color: Colors.transparent,
      home: ShareSheet(app: widget.app),
    );
  }
}

class _StartError extends StatelessWidget {
  const _StartError({required this.error});
  final Object error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AppMark(size: 48),
              const SizedBox(height: 16),
              Text('FastShare kunde inte starta',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text('$error',
                  textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}
