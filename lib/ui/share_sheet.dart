import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app/controller.dart';
import '../core/peers.dart';
import '../core/transfer.dart';
import '../core/util.dart';
import '../platform/android_platform.dart';
import 'theme.dart';
import 'widgets.dart';

/// Arket som visas när man delar något till FastShare från en annan app.
class ShareSheet extends StatefulWidget {
  const ShareSheet({super.key, required this.app});
  final AppController app;

  @override
  State<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<ShareSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  )..forward();

  SharedContent? _content;
  Object? _loadError;
  Transfer? _transfer;
  String? _targetId;
  bool _closing = false;
  bool _slowSearch = false;
  Timer? _slowTimer;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    _load();
    AndroidAppPlatform.onNewShare(_load);
    _slowTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _slowSearch = true);
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    _slide.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final content = await AndroidAppPlatform.sharedContent();
      if (mounted) setState(() => _content = content);
    } catch (e) {
      if (mounted) setState(() => _loadError = e);
    }
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    await _slide.reverse();
    await app.stop();
    await AndroidAppPlatform.finishActivity();
  }

  Future<void> _requestClose() async {
    final t = _transfer;
    if (t != null && !t.status.isFinished) {
      final cancel = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Avbryta överföringen?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Fortsätt')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Avbryt')),
          ],
        ),
      );
      if (cancel != true) return;
      app.cancel(t);
    }
    await _close();
  }

  void _send(PeerView peer) {
    final content = _content;
    if (content == null || content.isEmpty) return;
    final current = _transfer;
    if (current != null && !current.status.isFinished) return;
    if (!peer.online) {
      setState(() {
        _targetId = peer.id;
        _transfer = null;
      });
      return;
    }
    final transfer = app.send(peer, files: content.files, texts: content.texts);
    if (transfer == null) return;
    setState(() {
      _transfer = transfer;
      _targetId = peer.id;
    });
    transfer.done.then((status) async {
      if (status == TransferStatus.done && mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 900));
        if (mounted) await _close();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestClose();
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: _requestClose,
                child: FadeTransition(
                  opacity: _slide,
                  child: ColoredBox(color: Colors.black.withValues(alpha: 0.38)),
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 1), end: Offset.zero)
                    .animate(CurvedAnimation(
                        parent: _slide, curve: Curves.easeOutCubic)),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Material(
                    color: p.surface,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(28)),
                    clipBehavior: Clip.antiAlias,
                    child: SafeArea(
                      top: false,
                      child: ListenableBuilder(
                        listenable: listenTo(app),
                        builder: (context, _) => _buildSheet(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSheet(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    final content = _content;

    final String title;
    final String subtitle;
    if (_loadError != null) {
      title = 'Kunde inte läsa det som delades';
      subtitle = '';
    } else if (content == null) {
      title = 'Förbereder…';
      subtitle = '';
    } else if (content.isEmpty) {
      title = 'Inget att skicka';
      subtitle = '';
    } else if (content.files.isNotEmpty) {
      final n = content.files.length;
      title = n == 1 ? content.files.first.name : '$n filer';
      final total = content.files
          .where((f) => f.size > 0)
          .fold<int>(0, (s, f) => s + f.size);
      subtitle = [
        if (n > 1) '${content.files.first.name} och ${n - 1} till',
        if (total > 0) formatBytes(total),
      ].join(' · ');
    } else {
      final text = content.texts.first.trim();
      title = looksLikeUrl(text) ? 'Länk' : 'Text';
      subtitle = text.length > 90 ? '${text.substring(0, 90)}…' : text;
    }

    final peers = app.ready ? app.peers.peers : const <PeerView>[];
    final transfer = _transfer;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: p.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: p.surfaceMuted,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(
                  content != null && content.files.isEmpty && content.texts.isNotEmpty
                      ? Icons.link_rounded
                      : Icons.insert_drive_file_outlined,
                  color: p.text,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(fontSize: 16)),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Stäng',
                onPressed: _requestClose,
                icon: Icon(Icons.close_rounded, color: p.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Text('SKICKA TILL', style: theme.textTheme.labelSmall),
          const SizedBox(height: 14),
          SizedBox(
            height: 128,
            child: peers.isEmpty
                ? _Searching(slow: _slowSearch)
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: peers.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (context, i) {
                      final peer = peers[i];
                      final active = peer.id == _targetId ? transfer : null;
                      return _PeerBubble(
                        peer: peer,
                        transfer: active,
                        showOfflineHint: peer.id == _targetId && !peer.online,
                        onTap: () => _send(peer),
                      );
                    },
                  ),
          ),
          if (transfer != null && transfer.status.isFinished &&
              transfer.status != TransferStatus.done)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                switch (transfer.status) {
                  TransferStatus.declined => '${transfer.peerName} tackade nej',
                  TransferStatus.canceled => 'Avbruten',
                  _ => transfer.error ?? 'Något gick fel. Tryck för att försöka igen.',
                },
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: p.danger),
              ),
            ),
        ],
      ),
    );
  }
}

class _Searching extends StatelessWidget {
  const _Searching({required this.slow});
  final bool slow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        const SearchingIndicator(size: 52),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Letar efter enheter…', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                slow
                    ? 'Kontrollera att FastShare körs på datorn och att ni är på samma wifi.'
                    : 'Det brukar ta någon sekund.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PeerBubble extends StatelessWidget {
  const _PeerBubble({
    required this.peer,
    required this.transfer,
    required this.onTap,
    required this.showOfflineHint,
  });

  final PeerView peer;
  final Transfer? transfer;
  final VoidCallback onTap;
  final bool showOfflineHint;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    final t = transfer;
    final child = (BuildContext context) {
      String status;
      double? progress;
      var done = false;
      if (t == null) {
        status = showOfflineHint
            ? 'Inte ansluten'
            : peer.online
                ? (peer.trusted ? 'Redo' : 'Ny')
                : 'Inte ansluten';
      } else {
        switch (t.status) {
          case TransferStatus.waiting:
            status = 'Väntar på svar…';
            progress = 0;
          case TransferStatus.transferring:
            status = t.speed > 0
                ? '${(t.progress * 100).round()} % · ${formatSpeed(t.speed)}'
                : '${(t.progress * 100).round()} %';
            progress = t.progress;
          case TransferStatus.done:
            status = 'Skickat!';
            done = true;
          case TransferStatus.declined:
            status = 'Nekades';
          case TransferStatus.canceled:
            status = 'Avbruten';
          case TransferStatus.failed:
            status = 'Misslyckades';
        }
      }
      return SizedBox(
        width: 96,
        child: Column(
          children: [
            DeviceAvatar(
              platform: peer.platform,
              online: peer.online,
              size: 64,
              progress: progress,
              done: done,
            ),
            const SizedBox(height: 10),
            Text(
              peer.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: peer.online ? p.text : p.textMuted,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: done ? p.success : null,
              ),
            ),
          ],
        ),
      );
    };
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: t == null
            ? child(context)
            : ListenableBuilder(
                listenable: listenTo(t),
                builder: (context, _) => child(context),
              ),
      ),
    );
  }
}
