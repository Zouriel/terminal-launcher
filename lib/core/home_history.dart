import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'contracts.dart' show LineKind, LogLine;

/// When each typed line was logged (its entry's time).  Kept beside the line
/// rather than in it, so a line keeps its identity (canvases and open views
/// point at it) and [LogLine] stays a plain value.
final Expando<DateTime> _lineTimes = Expando('logLineTime');

/// When [line] was logged, if known.
DateTime? logLineTime(LogLine? line) => line == null ? null : _lineTimes[line];

/// Gives [line] a time (now, unless it has one) and returns it.
DateTime stampLogLine(LogLine line, [DateTime? time]) =>
    _lineTimes[line] ??= time ?? DateTime.now();

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// When something in the history (or a notice) happened, as its row shows
/// it, in the phone's local time, 24 h: "14:06" today, "17 Dec 14:06" earlier
/// this year, "17 Dec 2025 14:06" before that.
String historyTimeLabel(DateTime time, DateTime now) {
  final t = time.toLocal();
  final n = now.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final clock = '${two(t.hour)}:${two(t.minute)}';
  if (t.year == n.year && t.month == n.month && t.day == n.day) return clock;
  final day = '${t.day} ${_monthNames[t.month - 1]}';
  return t.year == n.year ? '$day $clock' : '$day ${t.year} $clock';
}

/// Where a launcher run starts in a restored log: lines logged before the
/// new run's first typed line (a startup notice) don't join the last restored
/// entry.  Never shown; saved as such.
final LogLine runStart = LogLine('', LineKind.output);

bool isRunStart(LogLine l) => identical(l, runStart);

/// Is [l] a typed line, the start of a history entry?  (Agent tool lines are
/// logged as commands too, indented: those belong to the entry.)
bool _startsEntry(LogLine l) =>
    l.kind == LineKind.command && !l.text.startsWith(' ');

/// The home log cut to its last [entries] typed lines (and what followed
/// them), and at most [lines] lines.
List<LogLine> trimHomeLog(
  List<LogLine> log, {
  int entries = HomeHistoryStore.maxEntries,
  int lines = HomeHistoryStore.maxLines,
}) {
  var start = 0;
  var seen = 0;
  for (var i = log.length - 1; i >= 0; i--) {
    if (_startsEntry(log[i]) && ++seen == entries) {
      start = i;
      break;
    }
  }
  if (log.length - start > lines) start = log.length - lines;
  return start == 0 ? log : log.sublist(start);
}

/// Keeps the home log (typed lines and the agent's replies: the history's
/// entries) across launcher restarts, so a killed launcher comes back with
/// its history.
class HomeHistoryStore {
  HomeHistoryStore(this.path);

  /// Typed lines (history entries) kept.
  static const maxEntries = 100;

  /// Lines kept in all (a bound on the file whatever the entries hold).
  static const maxLines = 3000;

  /// One line's saved text at most (a reply this long already went to a file
  /// in ~/.agent-history; the history keeps its start).
  static const maxLineChars = 200000;

  final String path;
  Future<void> _writing = Future.value();

  Future<List<LogLine>> load() async {
    try {
      final value = jsonDecode(await File(path).readAsString());
      if (value is! Map || value['version'] != 1 || value['lines'] is! List) {
        return const [];
      }
      final out = <LogLine>[];
      for (final item in value['lines'] as List) {
        if (item is Map && item['run'] == true) {
          if (out.isNotEmpty && !isRunStart(out.last)) out.add(runStart);
          continue;
        }
        if (item is! Map || item['text'] is! String) continue;
        final kind = LineKind.values.asNameMap()[item['kind']];
        final line = LogLine(item['text'] as String, kind ?? LineKind.output);
        final time = DateTime.tryParse(item['time']?.toString() ?? '');
        if (time != null) stampLogLine(line, time);
        out.add(line);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Lines from which the JSON is made in another isolate: a full log takes
  /// longer than a frame, and it is saved again and again while a reply
  /// streams in. (Strings are shared between isolates, not copied.)
  static const _encodeAwayFrom = 200;

  Future<void> save(List<LogLine> lines) {
    // Taken now: the log (and its lines' times) may move on before the write.
    final rows = <_SavedLine>[
      for (final l in trimHomeLog(lines))
        isRunStart(l) ? null : (l.text, l.kind.name, logLineTime(l)),
    ];
    _writing = _writing.then((_) async {
      try {
        final payload = rows.length < _encodeAwayFrom
            ? _encodeLines(rows)
            : await _encodeAway(rows);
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

/// A line as it is saved: text, kind, time; null where a run starts.
typedef _SavedLine = (String, String, DateTime?)?;

/// On its own, so the closure sent to the isolate holds the rows only.
Future<String> _encodeAway(List<_SavedLine> rows) =>
    Isolate.run(() => _encodeLines(rows));

String _encodeLines(List<_SavedLine> rows) => jsonEncode({
  'version': 1,
  'lines': [
    for (final row in rows)
      if (row case (final text, final kind, final time))
        {
          'text': text.length > HomeHistoryStore.maxLineChars
              ? text.substring(0, HomeHistoryStore.maxLineChars)
              : text,
          'kind': kind,
          if (time != null) 'time': time.toIso8601String(),
        }
      else
        {'run': true},
  ],
});
