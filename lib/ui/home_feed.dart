import '../core/contracts.dart';
import '../core/home_history.dart' show isRunStart;

/// One command typed on home and what it printed: a row of the history blob,
/// and the body of the command blob.
class FeedEntry {
  FeedEntry(this.command, this.output);

  /// The typed line (as logged), or null for lines that came before any
  /// command (setup progress, the agent's own notes).
  final LogLine? command;
  final List<LogLine> output;

  bool get failed => output.any((l) => l.kind == LineKind.error);

  /// The first line it printed, for the history row.
  String get summary => output.isEmpty ? '' : output.firstWhere((l) => l.text.trim().isNotEmpty, orElse: () => output.first).text.trim();
}

/// Is [l] a typed line (and so the start of an entry)? Agent tool lines are
/// logged as commands too ("  › Bash: ls"), indented: those belong to the entry.
bool startsEntry(LogLine l) => l.kind == LineKind.command && !l.text.startsWith(' ');

/// A message another agent left (`phone inbox`), as the log keeps it:
/// "[inbox · name] summary" (see `inboxLogLine`). Null for any other line.
({String from, String summary})? inboxLine(String command) {
  final m = _inboxLine.firstMatch(command);
  return m == null ? null : (from: m[1]!, summary: m[2]!);
}

final _inboxLine = RegExp(r'^\[inbox · ([^\]]+)\] (.*)$', dotAll: true);

/// How a typed line reads as a title: spoken ones keep their quotes, another
/// agent's message names its sender, the rest get a prompt.
String commandTitle(String command) {
  if (command.startsWith('“')) return command;
  if (inboxLine(command) case final m?) return 'inbox · ${m.from}: ${m.summary}';
  return '\$ $command';
}

/// Groups the home log into entries, oldest first.
List<FeedEntry> feedEntries(List<LogLine> lines) {
  final out = <FeedEntry>[];
  LogLine? cmd;
  var body = <LogLine>[];
  var any = false;
  for (final l in lines) {
    if (isRunStart(l)) {
      // A restart: what follows is not part of the last entry before it.
      if (any) out.add(FeedEntry(cmd, body));
      cmd = null;
      body = [];
      any = false;
      continue;
    }
    if (startsEntry(l)) {
      if (any) out.add(FeedEntry(cmd, body));
      cmd = l;
      body = [];
      any = true;
    } else {
      body.add(l);
      any = true;
    }
  }
  if (any) out.add(FeedEntry(cmd, body));
  return out;
}
