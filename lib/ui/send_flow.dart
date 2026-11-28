import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app/controller.dart';
import '../core/peers.dart';
import '../core/transfer.dart';
import 'theme.dart';
import 'widgets.dart';

void showMessage(BuildContext context, String text,
    {String? actionLabel, VoidCallback? onAction}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    content: Text(text),
    duration: const Duration(seconds: 4),
    action: actionLabel == null
        ? null
        : SnackBarAction(label: actionLabel, onPressed: onAction ?? () {}),
  ));
}

/// Låter användaren välja filer och skickar dem.
Future<void> pickAndSend(BuildContext context, AppController app,
    {PeerView? to}) async {
  if (to != null && !to.online) {
    showOfflineHint(context, to);
    return;
  }
  final List<OutgoingFile> files;
  try {
    files = await app.platform.pickFiles();
  } catch (_) {
    if (context.mounted) showMessage(context, 'Kunde inte öppna filväljaren');
    return;
  }
  if (files.isEmpty || !context.mounted) return;
  await sendTo(context, app, files: files, to: to);
}

/// Skickar det som finns i urklipp (t.ex. en länk).
Future<void> sendClipboard(
    BuildContext context, AppController app, PeerView to) async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  final text = data?.text?.trim() ?? '';
  if (!context.mounted) return;
  if (text.isEmpty) {
    showMessage(context, 'Urklipp är tomt');
    return;
  }
  await sendTo(context, app, texts: [text], to: to);
  if (context.mounted) showMessage(context, 'Urklipp skickat till ${to.name}');
}

void showOfflineHint(BuildContext context, PeerView peer) {
  showMessage(
    context,
    '${peer.name} är inte ansluten. Öppna FastShare på enheten och '
    'kontrollera att ni är på samma wifi.',
  );
}

Future<void> sendTo(
  BuildContext context,
  AppController app, {
  List<OutgoingFile> files = const [],
  List<String> texts = const [],
  PeerView? to,
}) async {
  final peer = to ?? await choosePeer(context, app);
  if (peer == null || !context.mounted) return;
  if (!peer.online) {
    showOfflineHint(context, peer);
    return;
  }
  final transfer = app.send(peer, files: files, texts: texts);
  if (transfer == null) {
    showMessage(context, 'Kunde inte nå ${peer.name}');
  }
}

/// Väljer mottagare. Finns bara en enhet online väljs den direkt.
Future<PeerView?> choosePeer(BuildContext context, AppController app) async {
  final online = app.peers.peers.where((p) => p.online).toList();
  if (online.length == 1) return online.first;
  final desktop = app.platform.isDesktop;
  Widget body(BuildContext ctx) => _PeerChooser(app: app);
  if (desktop) {
    return showDialog<PeerView>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: body(ctx),
        ),
      ),
    );
  }
  return showModalBottomSheet<PeerView>(
    context: context,
    isScrollControlled: true,
    builder: body,
  );
}

class _PeerChooser extends StatelessWidget {
  const _PeerChooser({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: listenTo(app),
      builder: (context, _) {
        final online = app.peers.peers.where((p) => p.online).toList();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Skicka till', style: theme.textTheme.titleMedium?.copyWith(fontSize: 18)),
                const SizedBox(height: 14),
                if (online.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      children: [
                        const SearchingIndicator(size: 56),
                        const SizedBox(height: 8),
                        Text('Letar efter enheter…', style: theme.textTheme.bodySmall),
                      ],
                    ),
                  )
                else
                  CardGroup(children: [
                    for (final peer in online)
                      DeviceRow(
                        peer: peer,
                        onTap: () => Navigator.of(context).pop(peer),
                        trailing: Icon(Icons.chevron_right_rounded,
                            color: context.palette.textMuted),
                      ),
                  ]),
              ],
            ),
          ),
        );
      },
    );
  }
}
