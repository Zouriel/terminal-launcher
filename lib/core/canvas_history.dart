import 'dart:convert';
import 'dart:io';

/// A durable record of a `phone show` canvas.  The payload is deliberately the
/// wire event: it preserves every rendered block and its media references
/// without making the UI model part of the on-disk format.
class CanvasHistoryEntry {
  const CanvasHistoryEntry({
    required this.events,
    required this.title,
    required this.time,
  });

  final List<String> events;
  final String title;
  final DateTime time;

  Map<String, Object?> toJson() => {
    'events': events,
    'title': title,
    'time': time.toIso8601String(),
  };

  static CanvasHistoryEntry? fromJson(Object? value) {
    if (value is! Map) return null;
    final time = DateTime.tryParse(value['time']?.toString() ?? '');
    if (time == null) return null;
    final events = value['events'] is List
        ? [
            for (final event in value['events'] as List)
              if (event is String) event,
          ]
        : value['event'] is String
        ? [value['event'] as String]
        : const <String>[];
    if (events.isEmpty) return null;
    return CanvasHistoryEntry(
      events: events,
      title: value['title'] is String ? value['title'] as String : 'canvas',
      time: time,
    );
  }
}

/// Keeps the most recent canvases across launcher restarts.
class CanvasHistoryStore {
  CanvasHistoryStore(this.path);
  static const maxEntries = 50;
  final String path;
  Future<void> _writing = Future.value();

  Future<List<CanvasHistoryEntry>> load() async {
    try {
      final value = jsonDecode(await File(path).readAsString());
      if (value is! Map || value['version'] != 1 || value['entries'] is! List) {
        return const [];
      }
      return [
        for (final item in value['entries'] as List)
          ?CanvasHistoryEntry.fromJson(item),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(List<CanvasHistoryEntry> entries) {
    final payload = jsonEncode({
      'version': 1,
      'entries': entries.take(maxEntries).map((e) => e.toJson()).toList(),
    });
    _writing = _writing.then((_) async {
      try {
        final file = File(path);
        await file.parent.create(recursive: true);
        final temp = File('$path.tmp');
        await temp.writeAsString(payload, flush: true);
        await temp.rename(path);
      } catch (_) {}
    });
    return _writing;
  }
}
