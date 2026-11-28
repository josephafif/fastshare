import 'dart:async';
import 'dart:typed_data';

import 'notifier.dart';

import 'protocol.dart';

enum TransferDirection { incoming, outgoing }

enum TransferStatus {
  /// Väntar på att mottagaren ska godkänna.
  waiting,
  transferring,
  done,
  declined,
  failed,
  canceled;

  bool get isFinished =>
      this == done || this == declined || this == failed || this == canceled;
}

/// En fil eller text som ska skickas (från den här enheten).
abstract class OutgoingFile {
  String get name;

  /// Storlek i byte, eller -1 om den är okänd.
  int get size;
  String? get mime;

  /// Kan man läsa från en viss position? Då kan stora filer skickas i
  /// flera delar samtidigt, vilket går fortare.
  bool get seekable;

  /// Läser filens innehåll i bitar, från [start] till (men inte med) [end].
  Stream<List<int>> openRead([int start = 0, int? end]);

  /// Valfri sökväg/uri som kan visas i historiken.
  String? get location => null;
}

/// Var mottagna filer hamnar. Skiljer sig mellan Windows och Android.
abstract class ReceiveSink {
  Future<ReceiveWriter> open(String fileName, String? mime, int size);
}

abstract class ReceiveWriter {
  /// Skriver data på en viss position i filen. Flera delar kan skrivas
  /// samtidigt (de köas internt).
  Future<void> write(int offset, Uint8List data);

  /// Avslutar skrivningen och returnerar var filen sparades.
  Future<SavedFile> finish();
  Future<void> abort();
}

class SavedFile {
  const SavedFile({required this.name, required this.location});
  final String name;

  /// Sökväg (Windows) eller content-uri (Android).
  final String location;
}

/// En rad i en överföring.
class TransferEntry {
  TransferEntry({
    required this.id,
    required this.kind,
    required this.name,
    required this.size,
    this.mime,
    this.text,
    this.location,
    this.status = TransferStatus.waiting,
  });

  final String id;
  final ItemKind kind;
  String name;
  final int size;
  final String? mime;
  final String? text;
  String? location;
  TransferStatus status;
  int bytesDone = 0;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'name': name,
        'size': size,
        if (mime != null) 'mime': mime,
        if (text != null) 'text': text,
        if (location != null) 'location': location,
        'status': status.name,
      };

  static TransferEntry fromJson(Map json) {
    return TransferEntry(
      id: json['id'] as String? ?? '',
      kind: json['kind'] == 'text' ? ItemKind.text : ItemKind.file,
      name: json['name'] as String? ?? '',
      size: json['size'] as int? ?? 0,
      mime: json['mime'] as String?,
      text: json['text'] as String?,
      location: json['location'] as String?,
      status: TransferStatus.values.firstWhere(
        (s) => s.name == json['status'],
        orElse: () => TransferStatus.failed,
      ),
    );
  }
}

/// En hel överföring: en eller flera filer till/från en annan enhet.
class Transfer extends Notifier {
  Transfer({
    required this.id,
    required this.direction,
    required this.peerId,
    required this.peerName,
    required this.peerPlatform,
    required this.entries,
    DateTime? startedAt,
    TransferStatus status = TransferStatus.waiting,
  })  : startedAt = startedAt ?? DateTime.now(),
        _status = status;

  final String id;
  final TransferDirection direction;
  final String peerId;
  final String peerName;
  final DevicePlatform peerPlatform;
  final List<TransferEntry> entries;
  final DateTime startedAt;
  String? error;

  TransferStatus _status;
  TransferStatus get status => _status;

  /// Anropas för att avbryta överföringen.
  Callback? onCancel;

  final _completer = Completer<TransferStatus>();
  Future<TransferStatus> get done => _completer.future;

  int get bytesTotal => entries
      .where((e) => e.kind == ItemKind.file && e.size > 0)
      .fold(0, (sum, e) => sum + e.size);
  int get bytesDone => entries.fold(0, (sum, e) => sum + e.bytesDone);
  int get fileCount => entries.where((e) => e.kind == ItemKind.file).length;

  double get progress {
    if (status == TransferStatus.done) return 1;
    final total = bytesTotal;
    if (total <= 0) return 0;
    return (bytesDone / total).clamp(0, 1).toDouble();
  }

  // Hastighetsmätning (glidande medelvärde).
  int _speedBytes = 0;
  DateTime _speedTime = DateTime.now();
  double speed = 0;
  DateTime? _lastNotify;

  void setStatus(TransferStatus status, {String? error}) {
    if (_status.isFinished) return;
    _status = status;
    if (error != null) this.error = error;
    if (status.isFinished) {
      speed = 0;
      for (final e in entries) {
        if (!e.status.isFinished) {
          e.status = status == TransferStatus.done
              ? TransferStatus.done
              : status;
        }
      }
      if (!_completer.isCompleted) _completer.complete(status);
    }
    notifyListeners();
  }

  /// Anropas ofta under överföringen; uppdaterar gränssnittet max 10 ggr/s.
  void reportProgress() {
    final now = DateTime.now();
    final elapsed = now.difference(_speedTime).inMilliseconds;
    if (elapsed >= 500) {
      final current = bytesDone;
      final instant = (current - _speedBytes) * 1000 / elapsed;
      speed = speed == 0 ? instant : speed * 0.6 + instant * 0.4;
      _speedBytes = current;
      _speedTime = now;
    }
    final last = _lastNotify;
    if (last == null || now.difference(last).inMilliseconds >= 100) {
      _lastNotify = now;
      notifyListeners();
    }
  }

  void entryChanged() => notifyListeners();

  Map<String, Object?> toJson() => {
        'id': id,
        'direction': direction.name,
        'peerId': peerId,
        'peerName': peerName,
        'peerPlatform': peerPlatform.name,
        'startedAt': startedAt.toIso8601String(),
        'status': status.name,
        if (error != null) 'error': error,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  static Transfer? fromJson(Object? json) {
    if (json is! Map) return null;
    try {
      final status = TransferStatus.values.firstWhere(
        (s) => s.name == json['status'],
        orElse: () => TransferStatus.failed,
      );
      final t = Transfer(
        id: json['id'] as String,
        direction: json['direction'] == 'incoming'
            ? TransferDirection.incoming
            : TransferDirection.outgoing,
        peerId: json['peerId'] as String? ?? '',
        peerName: json['peerName'] as String? ?? '',
        peerPlatform: DevicePlatform.parse(json['peerPlatform'] as String?),
        entries: (json['entries'] as List? ?? const [])
            .whereType<Map>()
            .map(TransferEntry.fromJson)
            .toList(),
        startedAt: DateTime.tryParse(json['startedAt'] as String? ?? ''),
        status: status.isFinished ? status : TransferStatus.failed,
      );
      t.error = json['error'] as String?;
      for (final e in t.entries) {
        if (e.status == TransferStatus.done) e.bytesDone = e.size;
      }
      if (!t._completer.isCompleted) t._completer.complete(t.status);
      return t;
    } catch (_) {
      return null;
    }
  }
}

/// Samlar små bitar till större block innan de skrivs. Färre skrivningar
/// betyder snabbare överföring, särskilt på Android.
class ChunkBuffer {
  ChunkBuffer([this.threshold = 512 * 1024]);
  final int threshold;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  int get length => _builder.length;

  /// Returnerar ett block när tillräckligt mycket data har samlats.
  Uint8List? add(List<int> chunk) {
    _builder.add(chunk);
    if (_builder.length >= threshold) return _builder.takeBytes();
    return null;
  }

  Uint8List? flush() => _builder.isEmpty ? null : _builder.takeBytes();
}
