import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/peers.dart';
import '../core/protocol.dart';
import '../core/server.dart';
import '../core/transfer.dart';
import '../core/util.dart';
import 'theme.dart';

IconData platformIcon(DevicePlatform platform) => switch (platform) {
      DevicePlatform.android => Icons.smartphone_rounded,
      DevicePlatform.windows => Icons.laptop_windows_rounded,
      DevicePlatform.macos => Icons.laptop_mac_rounded,
      _ => Icons.computer_rounded,
    };

IconData fileIcon(TransferEntry entry) {
  if (entry.kind == ItemKind.text) {
    return looksLikeUrl(entry.text ?? '') ? Icons.link_rounded : Icons.notes_rounded;
  }
  final mime = entry.mime ?? guessMime(entry.name) ?? '';
  if (mime.startsWith('image/')) return Icons.image_outlined;
  if (mime.startsWith('video/')) return Icons.movie_outlined;
  if (mime.startsWith('audio/')) return Icons.music_note_outlined;
  if (mime == 'application/pdf') return Icons.picture_as_pdf_outlined;
  if (mime.contains('zip') || mime.contains('rar') || mime.contains('7z')) {
    return Icons.folder_zip_outlined;
  }
  if (mime.startsWith('text/')) return Icons.description_outlined;
  return Icons.insert_drive_file_outlined;
}

bool looksLikeUrl(String text) {
  final t = text.trim();
  if (t.contains(' ') || t.contains('\n')) return false;
  final uri = Uri.tryParse(t);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

String formatTime(DateTime time) {
  final now = DateTime.now();
  final hm =
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(time.year, time.month, time.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return hm;
  if (diff == 1) return 'igår $hm';
  const months = [
    'jan', 'feb', 'mars', 'apr', 'maj', 'juni', //
    'juli', 'aug', 'sep', 'okt', 'nov', 'dec',
  ];
  final date = '${time.day} ${months[time.month - 1]}';
  return time.year == now.year ? date : '$date ${time.year}';
}

/// "IMG_123.jpg" eller "IMG_123.jpg och 4 till".
String describeEntries(List<TransferEntry> entries) {
  if (entries.isEmpty) return '';
  final files = entries.where((e) => e.kind == ItemKind.file).toList();
  if (files.isEmpty) {
    final text = entries.first.text ?? '';
    final oneLine = text.replaceAll('\n', ' ').trim();
    return oneLine.length > 80 ? '${oneLine.substring(0, 80)}…' : oneLine;
  }
  if (files.length == 1) return files.first.name;
  return '${files.first.name} och ${files.length - 1} till';
}

String countFiles(int n) => n == 1 ? '1 fil' : '$n filer';

/// Rubrik ovanför en grupp.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 22, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(text.toUpperCase(),
                style: Theme.of(context).textTheme.labelSmall),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Ett kort med rundade hörn som rader läggs i.
class CardGroup extends StatelessWidget {
  const CardGroup({super.key, required this.children, this.padding});
  final List<Widget> children;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        items.add(Padding(
          padding: const EdgeInsets.only(left: 68),
          child: Divider(height: 1, color: p.border),
        ));
      }
      items.add(children[i]);
    }
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(mainAxisSize: MainAxisSize.min, children: items),
      ),
    );
  }
}

/// Rund ikon för en enhet, med en liten prick som visar om den är online.
class DeviceAvatar extends StatelessWidget {
  const DeviceAvatar({
    super.key,
    required this.platform,
    this.online = true,
    this.size = 44,
    this.progress,
    this.done = false,
  });

  final DevicePlatform platform;
  final bool online;
  final double size;

  /// Visar en ring runt ikonen under överföring (0–1), eller null.
  final double? progress;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ring = progress;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: done
                  ? p.success
                  : online
                      ? p.accentSoft
                      : p.surfaceMuted,
            ),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: Icon(
                done ? Icons.check_rounded : platformIcon(platform),
                key: ValueKey(done),
                size: size * 0.46,
                color: done
                    ? p.onAccent
                    : online
                        ? p.accent
                        : p.textMuted,
              ),
            ),
          ),
          if (ring != null && !done)
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.all(1.5),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: ring),
                  duration: const Duration(milliseconds: 200),
                  builder: (context, value, _) => CircularProgressIndicator(
                    value: value <= 0 ? null : value,
                    strokeWidth: 3,
                    strokeCap: StrokeCap.round,
                    backgroundColor: Colors.transparent,
                  ),
                ),
              ),
            ),
          if (online && ring == null && !done)
            Positioned(
              right: size * 0.02,
              bottom: size * 0.02,
              child: Container(
                width: size * 0.26,
                height: size * 0.26,
                decoration: BoxDecoration(
                  color: p.success,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.surface, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// En rad för en enhet.
class DeviceRow extends StatelessWidget {
  const DeviceRow({
    super.key,
    required this.peer,
    this.onTap,
    this.trailing,
    this.subtitle,
  });

  final PeerView peer;
  final VoidCallback? onTap;
  final Widget? trailing;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final status = subtitle ??
        (peer.online
            ? (peer.trusted ? 'Redo' : 'Ny enhet i närheten')
            : 'Inte ansluten just nu');
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(
          children: [
            DeviceAvatar(platform: peer.platform, online: peer.online),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(peer.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: peer.online ? p.text : p.textMuted)),
                  const SizedBox(height: 2),
                  Text(status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// Visar en pågående överföring med förlopp och hastighet.
class TransferCard extends StatelessWidget {
  const TransferCard({super.key, required this.transfer, this.onCancel});
  final Transfer transfer;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: _NotifierListenable.of(transfer),
      builder: (context, _) {
        final t = transfer;
        final incoming = t.direction == TransferDirection.incoming;
        final title = incoming ? 'Tar emot från ${t.peerName}' : 'Skickar till ${t.peerName}';
        final String detail;
        if (t.status == TransferStatus.waiting) {
          detail = incoming ? 'Förbereder…' : 'Väntar på att ${t.peerName} ska godkänna…';
        } else {
          final parts = <String>[
            '${(t.progress * 100).round()} %',
            if (t.speed > 0) formatSpeed(t.speed),
            if (t.bytesTotal > 0)
              '${formatBytes(t.bytesDone)} av ${formatBytes(t.bytesTotal)}',
          ];
          detail = parts.join('  ·  ');
        }
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 16),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: p.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    incoming ? Icons.south_rounded : Icons.north_rounded,
                    size: 18,
                    color: p.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium),
                  ),
                  if (onCancel != null)
                    IconButton(
                      tooltip: 'Avbryt',
                      visualDensity: VisualDensity.compact,
                      onPressed: onCancel,
                      icon: Icon(Icons.close_rounded, color: p.textMuted, size: 20),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 26, right: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${describeEntries(t.entries)} · ${countFiles(t.fileCount)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: t.progress),
                        duration: const Duration(milliseconds: 180),
                        builder: (context, value, _) => LinearProgressIndicator(
                          value: t.status == TransferStatus.waiting ? null : value,
                          minHeight: 6,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(detail, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// En rad i historiken.
class HistoryRow extends StatelessWidget {
  const HistoryRow({
    super.key,
    required this.transfer,
    this.onTap,
    this.trailing,
  });

  final Transfer transfer;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    final t = transfer;
    final incoming = t.direction == TransferDirection.incoming;
    final first = t.entries.isNotEmpty ? t.entries.first : null;
    final failed = t.status != TransferStatus.done;
    final statusText = switch (t.status) {
      TransferStatus.declined => 'Nekades',
      TransferStatus.canceled => 'Avbröts',
      TransferStatus.failed => 'Misslyckades',
      _ => null,
    };
    final meta = <String>[
      '${incoming ? 'Från' : 'Till'} ${t.peerName}',
      if (t.bytesTotal > 0) formatBytes(t.bytesTotal),
      formatTime(t.startedAt),
    ].join(' · ');
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: p.surfaceMuted,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                first == null ? Icons.insert_drive_file_outlined : fileIcon(first),
                size: 20,
                color: failed ? p.textMuted : p.text,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    describeEntries(t.entries),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      color: failed ? p.textMuted : p.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text.rich(
                    TextSpan(children: [
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(
                            incoming ? Icons.south_rounded : Icons.north_rounded,
                            size: 12,
                            color: p.textMuted,
                          ),
                        ),
                      ),
                      if (statusText != null)
                        TextSpan(
                          text: '$statusText · ',
                          style: TextStyle(color: p.danger),
                        ),
                      TextSpan(text: meta),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// Tomt läge med en lugn "radar"-animation medan enheter letas.
class SearchingIndicator extends StatefulWidget {
  const SearchingIndicator({super.key, this.size = 72});
  final double size;

  @override
  State<SearchingIndicator> createState() => _SearchingIndicatorState();
}

class _SearchingIndicatorState extends State<SearchingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      width: widget.size * 1.8,
      height: widget.size * 1.8,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) => CustomPaint(
          painter: _RadarPainter(_controller.value, p.accent),
          child: child,
        ),
        child: Center(
          child: Container(
            width: widget.size * 0.62,
            height: widget.size * 0.62,
            decoration: BoxDecoration(color: p.accentSoft, shape: BoxShape.circle),
            child: Icon(Icons.wifi_tethering_rounded,
                color: p.accent, size: widget.size * 0.3),
          ),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(this.t, this.color);
  final double t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final maxR = size.shortestSide / 2;
    for (var i = 0; i < 3; i++) {
      final phase = (t + i / 3) % 1.0;
      final r = maxR * (0.35 + 0.65 * phase);
      final opacity = (1 - phase) * 0.35;
      canvas.drawCircle(
        center,
        r,
        Paint()
          ..color = color.withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(_RadarPainter old) => old.t != t || old.color != color;
}

/// Frågan som visas när en okänd enhet vill skicka något.
class OfferPrompt extends StatefulWidget {
  const OfferPrompt({super.key, required this.offer, required this.onRespond});
  final IncomingOffer offer;
  final void Function(bool accept, bool trust) onRespond;

  @override
  State<OfferPrompt> createState() => _OfferPromptState();
}

class _OfferPromptState extends State<OfferPrompt> {
  bool _trust = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final o = widget.offer;
    final what = <String>[
      if (o.fileCount > 0) countFiles(o.fileCount),
      if (o.textCount > 0) o.textCount == 1 ? 'en text' : '${o.textCount} texter',
    ].join(' och ');
    final names = o.items
        .where((i) => i.kind == ItemKind.file)
        .take(4)
        .map((i) => i.name)
        .toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: DeviceAvatar(platform: o.sender.platform, size: 56, online: false),
        ),
        const SizedBox(height: 16),
        Text(
          '${o.sender.name} vill skicka $what',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium?.copyWith(fontSize: 17),
        ),
        const SizedBox(height: 6),
        Text(
          [
            if (o.totalSize > 0) formatBytes(o.totalSize),
            if (names.isNotEmpty)
              names.join(', ') + (o.fileCount > names.length ? ' …' : ''),
          ].join(' · '),
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 18),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _trust = !_trust),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Checkbox(
                  value: _trust,
                  onChanged: (v) => setState(() => _trust = v ?? false),
                ),
                Expanded(
                  child: Text(
                    'Lita på ${o.sender.name} och ta emot direkt nästa gång',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => widget.onRespond(false, false),
                child: const Text('Avböj'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: () => widget.onRespond(true, _trust),
                child: const Text('Ta emot'),
              ),
            ),
          ],
        ),
        SizedBox(height: math.max(0, MediaQuery.paddingOf(context).bottom - 8)),
      ],
    );
  }
}

/// Gör kärnans Notifier användbar i Flutter-widgets.
class _NotifierListenable extends Listenable {
  _NotifierListenable(this._target);
  final dynamic _target;

  static final _cache = Expando<_NotifierListenable>();

  static _NotifierListenable of(Object target) =>
      _cache[target] ??= _NotifierListenable(target);

  @override
  void addListener(VoidCallback listener) => _target.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _target.removeListener(listener);
}

Listenable listenTo(Object notifier) => _NotifierListenable.of(notifier);
