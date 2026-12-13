import 'dart:convert';
import 'dart:io';

import 'contracts.dart' show LogLine;
import 'home_history.dart' show logLineTime;

/// A durable record of a `phone show` canvas.  The payload is deliberately the
/// wire event: it preserves every rendered block and its media references
/// without making the UI model part of the on-disk format.
class CanvasHistoryEntry {
  const CanvasHistoryEntry({
    required this.events,
    required this.title,
    required this.time,
    this.after,
    this.afterTime,
    this.overApp = false,
  });

  final List<String> events;
  final String title;
  final DateTime time;

  /// The typed line that was the latest when it showed (this run only, not
  /// saved): the history lists the canvas right after that line's entry.
  final LogLine? after;

  /// When [after] was typed (saved): after a restart the history finds the
  /// restored line by it, so the canvas stays in its place among the entries.
  final DateTime? afterTime;

  /// [after], linked by the line itself this run or by its time after a
  /// restart.
  bool follows(LogLine? line) {
    if (line == null) return false;
    if (identical(after, line)) return true;
    final t = afterTime;
    return after == null &&
        t != null &&
        logLineTime(line)?.microsecondsSinceEpoch == t.microsecondsSinceEpoch;
  }

  /// Shown over another app (the card there), not in the home blob.
  final bool overApp;

  CanvasHistoryEntry withEvents(List<String> events, {String? title}) =>
      CanvasHistoryEntry(
        events: events,
        title: title ?? this.title,
        time: time,
        after: after,
        afterTime: afterTime,
        overApp: overApp,
      );

  Map<String, Object?> toJson() => {
    'events': events,
    'title': title,
    'time': time.toIso8601String(),
    if (afterTime case final t?) 'afterTime': t.toIso8601String(),
    if (overApp) 'overApp': true,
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
      afterTime: DateTime.tryParse(value['afterTime']?.toString() ?? ''),
      overApp: value['overApp'] == true,
    );
  }
}

/// [loaded] (the saved history) under [current] (canvases shown since this
/// run started, newest first), without the same canvas twice, capped.
List<CanvasHistoryEntry> mergeCanvasHistory(
  List<CanvasHistoryEntry> current,
  List<CanvasHistoryEntry> loaded,
) {
  bool same(CanvasHistoryEntry a, CanvasHistoryEntry b) =>
      a.time == b.time && a.title == b.title;
  return [
    ...current,
    for (final e in loaded)
      if (!current.any((c) => same(c, e))) e,
  ].take(CanvasHistoryStore.maxEntries).toList();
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
