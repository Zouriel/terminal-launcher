import 'agent_cli.dart';

/// What the home agent is doing, for the blob over the rail (the design's
/// "blob · agent status" board).
enum ActivityState {
  idle,
  thinking,
  running,
  reading,
  editing,
  copying,
  web,
  subAgent,
  needsYou,
  done,
  failed;

  /// Work in progress (the blob stays open while it lasts).
  bool get working => switch (this) {
    thinking || running || reading || editing || copying || web || subAgent => true,
    _ => false,
  };

  /// Finished states that stay open until tapped.
  bool get sticky => this == needsYou || this == failed;
}

class AgentActivity {
  const AgentActivity(this.state, {this.title = '', this.detail = '', this.steps});

  static const idle = AgentActivity(ActivityState.idle);

  final ActivityState state;

  /// First line: "running", "reading", "$ flutter test", "done"...
  final String title;

  /// Second line: the file, the query, the answer's first line...
  final String detail;

  /// Done and total steps, when the agent says (no backend does yet).
  final ({int done, int total})? steps;

  @override
  bool operator ==(Object other) =>
      other is AgentActivity && other.state == state && other.title == title && other.detail == detail && other.steps == steps;

  @override
  int get hashCode => Object.hash(state, title, detail, steps);

  @override
  String toString() => '${state.name}: $title · $detail';
}

/// The tool groups of the design, by the tool's name as each backend reports
/// it (Claude Code, Codex, agy).
ActivityState stateForTool(String tool) {
  final t = tool.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  if (t.isEmpty) return ActivityState.running;
  const reading = {'read', 'grep', 'glob', 'ls', 'viewfile', 'listdir', 'grepsearch', 'findbyname', 'viewcodeitem', 'notebookread', 'viewfileoutline'};
  const editing = {'edit', 'write', 'multiedit', 'notebookedit', 'replacefilecontent', 'writetofile', 'multireplacefilecontent', 'applypatch'};
  const web = {'websearch', 'webfetch', 'searchweb', 'readurlcontent', 'browser'};
  const sub = {'task', 'agent', 'subagent', 'spawnagent'};
  const copying = {'cp', 'mv', 'copy', 'move', 'clipboard'};
  if (reading.contains(t)) return ActivityState.reading;
  if (editing.contains(t)) return ActivityState.editing;
  if (web.contains(t)) return ActivityState.web;
  if (sub.contains(t)) return ActivityState.subAgent;
  if (copying.contains(t)) return ActivityState.copying;
  return ActivityState.running;
}

/// The blob's lines for one tool event ("Bash: flutter test", "Read: lib/x.dart").
AgentActivity activityForTool(String summary) {
  final i = summary.indexOf(': ');
  final tool = i < 0 ? summary.trim() : summary.substring(0, i).trim();
  final arg = i < 0 ? '' : oneLine(summary.substring(i + 2), 80);
  var state = stateForTool(tool);
  // A shell command that copies or moves is "copying".
  if (state == ActivityState.running && RegExp(r'^(cp|mv|rsync)\s').hasMatch(arg)) state = ActivityState.copying;
  final title = switch (state) {
    ActivityState.running => arg.isEmpty ? 'running $tool' : '\$ $arg',
    ActivityState.reading => 'reading',
    ActivityState.editing => 'editing',
    ActivityState.copying => 'copying',
    ActivityState.web => 'searching web',
    ActivityState.subAgent => 'helper working',
    _ => tool,
  };
  final detail = state == ActivityState.running ? (arg.isEmpty ? '' : tool) : arg;
  return AgentActivity(state, title: title, detail: detail);
}

/// What the blob shows for an [AgentEvent], given what it showed before; null
/// leaves it as it is.
AgentActivity? activityForEvent(AgentEvent e, AgentActivity current, {required String agent}) => switch (e.kind) {
  AgentEventKind.tool => activityForTool(e.text),
  AgentEventKind.text when current.state == ActivityState.idle => AgentActivity(ActivityState.thinking, title: 'thinking', detail: agent),
  AgentEventKind.done => AgentActivity(ActivityState.done, title: 'done', detail: oneLine(e.text, 200)),
  AgentEventKind.error when e.text == 'stopped' => const AgentActivity(ActivityState.done, title: 'stopped'),
  AgentEventKind.error => AgentActivity(ActivityState.failed, title: 'failed', detail: oneLine(e.text, 200)),
  _ => null,
};
