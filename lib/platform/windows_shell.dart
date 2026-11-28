import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Pratar med Windows-delen av appen (fönster, ikon i aktivitetsfältet,
/// notiser och autostart). Gör ingenting på andra plattformar.
class WindowsShell {
  WindowsShell._();
  static final WindowsShell instance = WindowsShell._();

  static const _channel = MethodChannel('fastshare/windows');

  bool get available => Platform.isWindows;

  final _openFiles = StreamController<List<String>>.broadcast();
  final _trayMenu = StreamController<int>.broadcast();
  final _visibility = StreamController<bool>.broadcast();
  final _notificationClick = StreamController<void>.broadcast();

  /// Filer som skickades via "Skicka till" eller en andra start av appen.
  Stream<List<String>> get openFiles => _openFiles.stream;
  Stream<int> get trayMenu => _trayMenu.stream;
  Stream<bool> get visibility => _visibility.stream;
  Stream<void> get notificationClick => _notificationClick.stream;

  bool visible = true;

  /// Kopplar upp sig och returnerar filer som väntade innan appen var redo.
  Future<List<String>> init({required bool startHidden}) async {
    visible = !startHidden;
    if (!available) return const [];
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'openFiles':
          final files = (call.arguments as List? ?? const [])
              .whereType<String>()
              .toList();
          _openFiles.add(files);
        case 'trayMenu':
          _trayMenu.add(call.arguments as int);
        case 'trayClick':
          break;
        case 'windowVisibility':
          visible = call.arguments as bool;
          _visibility.add(visible);
        case 'notificationClick':
          _notificationClick.add(null);
      }
      return null;
    });
    try {
      final pending = await _channel.invokeListMethod<String>('ready');
      return pending ?? const [];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _call(String method, [Object? args]) async {
    if (!available) return;
    try {
      await _channel.invokeMethod(method, args);
    } catch (_) {}
  }

  Future<void> show() => _call('show');
  Future<void> hide() => _call('hide');
  Future<void> quit() async {
    if (!available) exit(0);
    await _call('quit');
  }

  Future<void> flash() => _call('flash');

  Future<void> notify(String title, String body) =>
      _call('notify', {'title': title, 'body': body});

  Future<void> setTrayMenu(List<TrayItem> items) => _call('setTrayMenu', {
        'items': [
          for (final i in items)
            {
              'id': i.id,
              'label': i.label,
              'checked': i.checked,
              'separator': i.separator,
            }
        ],
      });

  Future<void> setTrayTooltip(String text) =>
      _call('setTrayTooltip', {'text': text});

  Future<void> setCaptionColor(int argb, {required bool dark}) =>
      _call('setCaptionColor', {'color': argb, 'dark': dark});

  Future<bool> getAutostart() async {
    if (!available) return false;
    try {
      return await _channel.invokeMethod<bool>('getAutostart') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> setAutostart(bool enabled) async {
    if (!available) return false;
    try {
      return await _channel
              .invokeMethod<bool>('setAutostart', {'enabled': enabled}) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

class TrayItem {
  const TrayItem(this.id, this.label, {this.checked = false})
      : separator = false;
  const TrayItem.separator()
      : id = 0,
        label = '',
        checked = false,
        separator = true;
  final int id;
  final String label;
  final bool checked;
  final bool separator;
}
