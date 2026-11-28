import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app/controller.dart';
import '../core/peers.dart';
import '../core/protocol.dart';
import '../core/server.dart';
import '../core/transfer.dart';
import '../core/util.dart';
import '../platform/desktop_platform.dart';
import 'send_flow.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.app});
  final AppController app;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  StreamSubscription<AppEvent>? _events;
  bool _dragging = false;
  bool _showingOffer = false;

  AppController get app => widget.app;
  bool get desktop => app.platform.isDesktop;

  @override
  void initState() {
    super.initState();
    _events = app.events.listen(_onEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showNextOffer());
  }

  @override
  void dispose() {
    _events?.cancel();
    super.dispose();
  }

  void _onEvent(AppEvent event) {
    if (!mounted) return;
    switch (event) {
      case OfferEvent():
        _showNextOffer();
      case TextReceivedEvent(:final text, :final from, :final copied):
        final isUrl = looksLikeUrl(text);
        showMessage(
          context,
          copied
              ? '${isUrl ? 'Länk' : 'Text'} från $from kopierad'
              : '${isUrl ? 'Länk' : 'Text'} från $from',
          actionLabel: isUrl ? 'Öppna' : (copied ? null : 'Kopiera'),
          onAction: isUrl
              ? () => app.platform.openUrl(text.trim())
              : () => Clipboard.setData(ClipboardData(text: text)),
        );
      case TransferFinishedEvent(:final transfer):
        _onTransferFinished(transfer);
    }
  }

  void _onTransferFinished(Transfer t) {
    final incoming = t.direction == TransferDirection.incoming;
    if (t.fileCount == 0 && t.status == TransferStatus.done) return;
    switch (t.status) {
      case TransferStatus.done:
        if (incoming) {
          showMessage(
            context,
            'Tog emot ${countFiles(t.fileCount)} från ${t.peerName}',
            actionLabel: 'Öppna',
            onAction: () => _openTransfer(t),
          );
        } else {
          showMessage(context, 'Skickat till ${t.peerName}');
        }
      case TransferStatus.declined:
        showMessage(context, '${t.peerName} tackade nej');
      case TransferStatus.failed:
        showMessage(context, t.error ?? 'Överföringen misslyckades');
      case TransferStatus.canceled:
        if (incoming) showMessage(context, 'Överföringen avbröts');
      default:
        break;
    }
  }

  Future<void> _showNextOffer() async {
    if (_showingOffer || !mounted) return;
    final pending = app.offers.where((o) => o.isOpen).toList();
    if (pending.isEmpty) return;
    _showingOffer = true;
    final offer = pending.first;
    Widget content(BuildContext ctx) => _OfferHost(
          app: app,
          offer: offer,
          child: OfferPrompt(
            offer: offer,
            onRespond: (accept, trust) {
              app.respond(offer, accept: accept, trust: trust);
              Navigator.of(ctx).pop();
            },
          ),
        );
    if (desktop) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => Dialog(
          insetPadding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 26, 22, 20),
              child: content(ctx),
            ),
          ),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isDismissible: false,
        enableDrag: false,
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(22, 28, 22, 20),
          child: content(ctx),
        ),
      );
    }
    // Stängdes arket utan svar? Då nekar vi.
    if (offer.isOpen) app.respond(offer, accept: false);
    _showingOffer = false;
    if (mounted) unawaited(_showNextOffer());
  }

  Future<void> _openTransfer(Transfer t) async {
    final files = t.entries
        .where((e) => e.kind == ItemKind.file && e.status == TransferStatus.done)
        .toList();
    final texts = t.entries.where((e) => e.kind == ItemKind.text).toList();
    final incoming = t.direction == TransferDirection.incoming;
    if (incoming && files.length == 1 && texts.isEmpty) {
      final ok = await app.platform.openEntry(files.first);
      if (!ok && mounted) showMessage(context, 'Filen kunde inte öppnas');
      return;
    }
    if (files.isEmpty && texts.length == 1) {
      final text = texts.first.text ?? '';
      if (looksLikeUrl(text)) {
        await app.platform.openUrl(text.trim());
      } else {
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted) showMessage(context, 'Texten kopierades');
      }
      return;
    }
    if (!mounted) return;
    await showTransferDetails(context, app, t);
  }

  void _onDrop(DropDoneDetails details) {
    setState(() => _dragging = false);
    final files =
        DesktopAppPlatform.filesFromPaths(details.files.map((f) => f.path));
    if (files.isEmpty) return;
    sendTo(context, app, files: files);
  }

  @override
  Widget build(BuildContext context) {
    final body = ListenableBuilder(
      listenable: listenTo(app),
      builder: (context, _) => _buildContent(context),
    );
    return Scaffold(
      body: desktop
          ? DropTarget(
              onDragEntered: (_) => setState(() => _dragging = true),
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: _onDrop,
              child: Stack(children: [
                body,
                if (_dragging) const Positioned.fill(child: _DropOverlay()),
              ]),
            )
          : body,
    );
  }

  Widget _buildContent(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    final peers = app.peers.peers;
    final history = app.history.items;
    final maxWidth = desktop ? 560.0 : 640.0;

    final children = <Widget>[
      _Header(app: app),
      if (desktop) ...[
        const SizedBox(height: 18),
        _DropZone(onTap: () => pickAndSend(context, app)),
      ],
      SectionLabel(
        desktop ? 'Enheter' : 'Enheter i närheten',
        trailing: app.peers.isSearching
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : _SmallAction(
                label: 'Sök igen',
                onTap: () => app.peers.refresh(),
              ),
      ),
      if (peers.isEmpty)
        _NoDevices(desktop: desktop)
      else
        CardGroup(children: [
          for (final peer in peers) _deviceRow(context, peer),
        ]),
      if (app.active.isNotEmpty) ...[
        const SectionLabel('Pågår'),
        for (final t in app.active) ...[
          TransferCard(transfer: t, onCancel: () => app.cancel(t)),
          const SizedBox(height: 10),
        ],
      ],
      if (history.isNotEmpty) ...[
        SectionLabel(
          'Senaste',
          trailing: _SmallAction(
            label: 'Rensa',
            onTap: () => _confirmClear(context),
          ),
        ),
        CardGroup(children: [
          for (final t in history.take(40)) _historyRow(context, t),
        ]),
      ],
      SizedBox(height: desktop ? 24 : 120),
    ];

    final list = ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        MediaQuery.paddingOf(context).top + (desktop ? 14 : 12),
        16,
        16,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );

    if (desktop) return list;

    // På mobilen: en stor knapp längst ner.
    return Stack(
      children: [
        Positioned.fill(child: list),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            child: Container(
              height: 120,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [p.background.withValues(alpha: 0), p.background],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 20,
          right: 20,
          bottom: MediaQuery.paddingOf(context).bottom + 16,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18)),
                ),
                onPressed: () => pickAndSend(context, app),
                icon: const Icon(Icons.north_rounded, size: 20),
                label: Text('Skicka filer',
                    style: theme.textTheme.titleMedium?.copyWith(
                        color: p.onAccent, fontWeight: FontWeight.w600)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _deviceRow(BuildContext context, PeerView peer) {
    final p = context.palette;
    return DeviceRow(
      peer: peer,
      onTap: () => peer.online
          ? pickAndSend(context, app, to: peer)
          : showOfflineHint(context, peer),
      trailing: peer.online
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Skicka urklipp',
                  onPressed: () => sendClipboard(context, app, peer),
                  icon: Icon(Icons.content_paste_go_rounded,
                      size: 20, color: p.textMuted),
                ),
                IconButton(
                  tooltip: 'Skicka filer',
                  onPressed: () => pickAndSend(context, app, to: peer),
                  icon: Icon(Icons.north_rounded, size: 20, color: p.accent),
                ),
              ],
            )
          : null,
    );
  }

  Widget _historyRow(BuildContext context, Transfer t) {
    final p = context.palette;
    final hasFile = t.entries.any(
        (e) => e.kind == ItemKind.file && e.location != null);
    return HistoryRow(
      transfer: t,
      onTap: () => _openTransfer(t),
      trailing: desktop && hasFile && t.direction == TransferDirection.incoming
          ? IconButton(
              tooltip: 'Visa i mapp',
              onPressed: () => app.platform.revealEntry(t.entries.firstWhere(
                  (e) => e.kind == ItemKind.file && e.location != null)),
              icon: Icon(Icons.folder_open_rounded, size: 20, color: p.textMuted),
            )
          : null,
    );
  }

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rensa listan?'),
        content: const Text(
            'Listan över senaste överföringar töms. Filerna finns kvar.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Avbryt')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Rensa')),
        ],
      ),
    );
    if (ok == true) await app.history.clear();
  }
}

/// Stänger frågan automatiskt om den slutar gälla (t.ex. avbryts).
class _OfferHost extends StatefulWidget {
  const _OfferHost({required this.app, required this.offer, required this.child});
  final AppController app;
  final IncomingOffer offer;
  final Widget child;

  @override
  State<_OfferHost> createState() => _OfferHostState();
}

class _OfferHostState extends State<_OfferHost> {
  @override
  void initState() {
    super.initState();
    widget.app.addListener(_check);
  }

  @override
  void dispose() {
    widget.app.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (!widget.offer.isOpen && mounted) {
      widget.app.removeListener(_check);
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _Header extends StatelessWidget {
  const _Header({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    final receiving = app.receiving;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const AppMark(size: 36),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('FastShare',
                  style: theme.textTheme.headlineSmall?.copyWith(fontSize: 21)),
              const SizedBox(height: 1),
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: receiving ? p.success : p.textMuted,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      receiving
                          ? 'Synlig som ${app.identity.name}'
                          : 'Startar…',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Inställningar',
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => SettingsPage(app: app),
          )),
          icon: Icon(Icons.tune_rounded, color: p.text),
        ),
      ],
    );
  }
}

/// Appens logotyp: två pilar i en rundad kvadrat.
class AppMark extends StatelessWidget {
  const AppMark({super.key, this.size = 36});
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.3),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.accent, Color.lerp(p.accent, const Color(0xFF9B5CFF), 0.55)!],
        ),
      ),
      child: Icon(Icons.swap_vert_rounded,
          color: Colors.white, size: size * 0.6),
    );
  }
}

class _SmallAction extends StatelessWidget {
  const _SmallAction({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(label,
            style: TextStyle(
                fontSize: 12.5, fontWeight: FontWeight.w600, color: p.accent)),
      ),
    );
  }
}

class _DropZone extends StatefulWidget {
  const _DropZone({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_DropZone> createState() => _DropZoneState();
}

class _DropZoneState extends State<_DropZone> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
          decoration: BoxDecoration(
            color: _hover ? p.accentSoft : p.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: _hover ? p.accent.withValues(alpha: 0.5) : p.border,
            ),
          ),
          child: Column(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.north_rounded, color: p.accent, size: 22),
              ),
              const SizedBox(height: 12),
              Text('Släpp filer här', style: theme.textTheme.titleMedium),
              const SizedBox(height: 3),
              Text('eller klicka för att välja', style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

class _DropOverlay extends StatelessWidget {
  const _DropOverlay();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return IgnorePointer(
      child: Container(
        color: p.background.withValues(alpha: 0.86),
        padding: const EdgeInsets.all(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: p.accent, width: 2),
            color: p.accentSoft.withValues(alpha: 0.6),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.north_rounded, color: p.accent, size: 36),
                const SizedBox(height: 10),
                Text('Släpp för att skicka',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: p.accent, fontSize: 17)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NoDevices extends StatelessWidget {
  const _NoDevices({required this.desktop});
  final bool desktop;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.border),
      ),
      child: Column(
        children: [
          const SearchingIndicator(size: 64),
          Text('Letar efter enheter…', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            desktop
                ? 'Öppna FastShare på telefonen. Den behöver vara på samma wifi som datorn.'
                : 'Starta FastShare på datorn. Telefonen behöver vara på samma wifi.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Visar alla filer i en överföring.
Future<void> showTransferDetails(
    BuildContext context, AppController app, Transfer t) {
  final desktop = app.platform.isDesktop;
  Widget body(BuildContext ctx) {
    final p = ctx.palette;
    final theme = Theme.of(ctx);
    final incoming = t.direction == TransferDirection.incoming;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${incoming ? 'Från' : 'Till'} ${t.peerName}',
                style: theme.textTheme.titleMedium?.copyWith(fontSize: 18),
              ),
              const SizedBox(height: 2),
              Text(
                [
                  countFiles(t.fileCount),
                  if (t.bytesTotal > 0) formatBytes(t.bytesTotal),
                  formatTime(t.startedAt),
                ].join(' · '),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in t.entries)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(fileIcon(e), color: p.textMuted),
                        title: Text(
                          e.kind == ItemKind.text ? (e.text ?? '') : e.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
                        subtitle: e.kind == ItemKind.file
                            ? Text(
                                e.status == TransferStatus.done
                                    ? formatBytes(e.size)
                                    : 'Kom inte fram',
                                style: theme.textTheme.bodySmall)
                            : null,
                        onTap: () {
                          if (e.kind == ItemKind.text) {
                            final text = e.text ?? '';
                            if (looksLikeUrl(text)) {
                              app.platform.openUrl(text.trim());
                            } else {
                              Clipboard.setData(ClipboardData(text: text));
                              showMessage(context, 'Texten kopierades');
                            }
                          } else if (incoming) {
                            app.platform.openEntry(e);
                          }
                        },
                      ),
                  ],
                ),
              ),
              if (incoming && t.fileCount > 0) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => app.platform.openReceivedFolder(app.settings),
                  icon: const Icon(Icons.folder_open_rounded, size: 20),
                  label: const Text('Öppna mappen'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  if (desktop) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420), child: body(ctx)),
      ),
    );
  }
  return showModalBottomSheet<void>(
      context: context, isScrollControlled: true, builder: body);
}
