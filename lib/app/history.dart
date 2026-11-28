import 'dart:io';

import '../core/notifier.dart';
import '../core/transfer.dart';
import '../core/util.dart';

/// Listan över tidigare överföringar.
class HistoryStore extends Notifier {
  HistoryStore(this._file);

  final File _file;
  static const maxItems = 150;
  List<Transfer> _items = [];

  List<Transfer> get items => List.unmodifiable(_items);

  Future<void> load() async {
    _items = await _read();
    notifyListeners();
  }

  Future<List<Transfer>> _read() async {
    final json = await readJsonFile(_file);
    if (json is! List) return [];
    return json.map(Transfer.fromJson).whereType<Transfer>().toList();
  }

  Future<void> add(Transfer transfer) async {
    _items.removeWhere((t) => t.id == transfer.id);
    _items.insert(0, transfer);
    if (_items.length > maxItems) _items = _items.sublist(0, maxItems);
    notifyListeners();
    await _save();
  }

  Future<void> remove(String id) async {
    _items.removeWhere((t) => t.id == id);
    notifyListeners();
    await _save(removed: {id});
  }

  Future<void> clear() async {
    final ids = _items.map((t) => t.id).toSet();
    _items = [];
    notifyListeners();
    await _save(removed: ids, clearAll: true);
  }

  /// Sparar, men slår först ihop med det som finns i filen (delningsmenyn på
  /// Android kan ha lagt till överföringar under tiden).
  Future<void> _save({Set<String> removed = const {}, bool clearAll = false}) async {
    final onDisk = clearAll ? <Transfer>[] : await _read();
    final byId = {for (final t in onDisk) t.id: t};
    for (final id in removed) {
      byId.remove(id);
    }
    for (final t in _items) {
      byId[t.id] = t;
    }
    final merged = byId.values.toList()
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final trimmed = merged.take(maxItems).toList();
    final ownIds = _items.map((t) => t.id).toSet();
    if (trimmed.any((t) => !ownIds.contains(t.id))) {
      _items = trimmed;
      notifyListeners();
    }
    await writeJsonFile(_file, trimmed.map((t) => t.toJson()).toList());
  }
}
