/// En liten, fristående motsvarighet till Flutters ChangeNotifier, så att
/// kärnan kan köras och testas utan Flutter.
typedef Callback = void Function();

class Notifier {
  final List<Callback> _listeners = [];
  bool _disposed = false;

  void addListener(Callback listener) {
    if (!_disposed) _listeners.add(listener);
  }

  void removeListener(Callback listener) => _listeners.remove(listener);

  bool get hasListeners => _listeners.isNotEmpty;

  void notifyListeners() {
    if (_disposed) return;
    for (final l in List<Callback>.of(_listeners)) {
      try {
        l();
      } catch (_) {}
    }
  }

  void dispose() {
    _disposed = true;
    _listeners.clear();
  }
}
