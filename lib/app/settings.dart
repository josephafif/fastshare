import 'dart:io';

import '../core/notifier.dart';
import '../core/util.dart';

enum ThemePreference { system, light, dark }

/// Användarens inställningar.
class AppSettings extends Notifier {
  AppSettings(this._file);

  final File _file;

  /// Var mottagna filer sparas på datorn (null = Hämtade filer\FastShare).
  String? receiveDir;

  /// Kopiera mottagen text (t.ex. länkar) direkt till urklipp.
  bool autoCopyText = true;

  /// Visa notiser när något har tagits emot.
  bool notifications = true;
  ThemePreference theme = ThemePreference.system;

  /// Har användaren sett välkomsttipset?
  bool welcomed = false;

  Future<void> load() async {
    final json = await readJsonFile(_file);
    if (json is Map) {
      receiveDir = json['receiveDir'] as String?;
      autoCopyText = json['autoCopyText'] as bool? ?? true;
      notifications = json['notifications'] as bool? ?? true;
      welcomed = json['welcomed'] as bool? ?? false;
      theme = ThemePreference.values.firstWhere(
        (t) => t.name == json['theme'],
        orElse: () => ThemePreference.system,
      );
    }
  }

  Future<void> save() async {
    notifyListeners();
    await writeJsonFile(_file, {
      if (receiveDir != null) 'receiveDir': receiveDir,
      'autoCopyText': autoCopyText,
      'notifications': notifications,
      'welcomed': welcomed,
      'theme': theme.name,
    });
  }
}
