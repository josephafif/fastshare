import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app/controller.dart';
import '../app/settings.dart';
import '../platform/windows_shell.dart';
import 'theme.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.app});
  final AppController app;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _name =
      TextEditingController(text: widget.app.identity.name);
  bool? _autostart;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    if (WindowsShell.instance.available) {
      WindowsShell.instance.getAutostart().then((v) {
        if (mounted) setState(() => _autostart = v);
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _saveName() async {
    await app.rename(_name.text);
    if (mounted) FocusScope.of(context).unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: p.background,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        title: Text('Inställningar', style: theme.textTheme.titleMedium?.copyWith(fontSize: 17)),
      ),
      body: ListenableBuilder(
        listenable: listenTo(app),
        builder: (context, _) {
          final s = app.settings;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SectionLabel('Den här enheten'),
                      CardGroup(
                        padding: const EdgeInsets.all(14),
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Namn som andra ser',
                                  style: theme.textTheme.bodySmall),
                              const SizedBox(height: 8),
                              TextField(
                                controller: _name,
                                textInputAction: TextInputAction.done,
                                onSubmitted: (_) => _saveName(),
                                onTapOutside: (_) => _saveName(),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SectionLabel('Mottagning'),
                      CardGroup(children: [
                        _Row(
                          icon: Icons.folder_outlined,
                          title: 'Mottagna filer sparas i',
                          subtitle: app.platform.receivedFolderLabel(s),
                          onTap: app.platform.isDesktop
                              ? _chooseFolder
                              : () => app.platform.openReceivedFolder(s),
                          trailing: app.platform.isDesktop
                              ? Text('Ändra',
                                  style: TextStyle(
                                      color: p.accent,
                                      fontWeight: FontWeight.w600))
                              : null,
                        ),
                        _Switch(
                          icon: Icons.content_paste_rounded,
                          title: 'Kopiera mottagen text',
                          subtitle: 'Länkar och text hamnar direkt i urklipp',
                          value: s.autoCopyText,
                          onChanged: (v) {
                            s.autoCopyText = v;
                            s.save();
                          },
                        ),
                        if (app.platform.isDesktop)
                          _Switch(
                            icon: Icons.notifications_none_rounded,
                            title: 'Notiser',
                            subtitle: 'Visa en notis när något tagits emot',
                            value: s.notifications,
                            onChanged: (v) {
                              s.notifications = v;
                              s.save();
                            },
                          ),
                        if (_autostart != null)
                          _Switch(
                            icon: Icons.power_settings_new_rounded,
                            title: 'Starta med Windows',
                            subtitle: 'Körs tyst i bakgrunden så att du alltid kan ta emot',
                            value: _autostart!,
                            onChanged: (v) async {
                              final ok = await WindowsShell.instance.setAutostart(v);
                              if (ok && mounted) setState(() => _autostart = v);
                            },
                          ),
                      ]),
                      const SectionLabel('Utseende'),
                      CardGroup(
                        padding: const EdgeInsets.all(12),
                        children: [
                          SegmentedButton<ThemePreference>(
                            showSelectedIcon: false,
                            style: SegmentedButton.styleFrom(
                              selectedBackgroundColor: p.accentSoft,
                              selectedForegroundColor: p.accent,
                              side: BorderSide(color: p.border),
                            ),
                            segments: const [
                              ButtonSegment(
                                  value: ThemePreference.system,
                                  label: Text('Automatiskt')),
                              ButtonSegment(
                                  value: ThemePreference.light, label: Text('Ljust')),
                              ButtonSegment(
                                  value: ThemePreference.dark, label: Text('Mörkt')),
                            ],
                            selected: {s.theme},
                            onSelectionChanged: (v) {
                              s.theme = v.first;
                              s.save();
                            },
                          ),
                        ],
                      ),
                      const SectionLabel('Godkända enheter'),
                      if (app.trust.peers.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            'När du tar emot från en ny enhet kan du välja att lita på den. '
                            'Då tas filer från den emot direkt utan att du behöver godkänna.',
                            style: theme.textTheme.bodySmall,
                          ),
                        )
                      else
                        CardGroup(children: [
                          for (final peer in app.trust.peers)
                            _Row(
                              leading: DeviceAvatar(
                                platform: peer.platform,
                                online: false,
                                size: 36,
                              ),
                              title: peer.name,
                              subtitle: 'Tas emot direkt',
                              trailing: TextButton(
                                onPressed: () => _confirmForget(peer.id, peer.name),
                                child: Text('Glöm',
                                    style: TextStyle(color: p.danger)),
                              ),
                            ),
                        ]),
                      const SizedBox(height: 28),
                      Center(
                        child: Text(
                          'FastShare · filer skickas direkt och krypterat mellan dina enheter',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _chooseFolder() async {
    final path = await getDirectoryPath(confirmButtonText: 'Välj mapp');
    if (path == null) return;
    app.settings.receiveDir = path;
    await app.settings.save();
  }

  Future<void> _confirmForget(String id, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Glöm $name?'),
        content: const Text(
            'Nästa gång enheten vill skicka något får du godkänna den igen.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Avbryt')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Glöm')),
        ],
      ),
    );
    if (ok == true) await app.forget(id);
  }
}

class _Row extends StatelessWidget {
  const _Row({
    this.icon,
    this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData? icon;
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 13, 12, 13),
        child: Row(
          children: [
            SizedBox(
              width: 38,
              child: leading ?? Icon(icon, size: 22, color: p.textMuted),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall),
                  ],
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

class _Switch extends StatelessWidget {
  const _Switch({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return _Row(
      icon: icon,
      title: title,
      subtitle: subtitle,
      onTap: () => onChanged(!value),
      trailing: Switch(value: value, onChanged: onChanged),
    );
  }
}
