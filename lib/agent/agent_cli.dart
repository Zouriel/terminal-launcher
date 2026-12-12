import 'dart:convert';
import 'dart:io';

import '../core/contracts.dart' show CustomAgent;
import 'custom_agent.dart';

/// The coding agents the home bar can talk to. Each runs inside the Arch
/// userland in its non-interactive mode, prints one JSON object per line, and
/// keeps a conversation that the next prompt resumes.
///
/// Pure Dart (no Flutter): the command lines and the output parsers are tested
/// against real output captured from each CLI.
abstract class AgentCli {
  const AgentCli();

  /// claude, codex, agy or grok.
  String get name;

  /// What the user sees: "Claude Code".
  String get title;

  /// The command for one prompt, resuming [session] when given.
  List<String> argv(String prompt, {String? session});

  /// Typed into a terminal tab to log in.
  String get loginCommand;

  /// Typed into a terminal tab to continue the conversation on the agent's
  /// own screen.
  String openCommand(String? session);

  /// Where the program may be, relative to the Arch root.
  List<String> get binaryPaths;

  /// Files that exist once logged in, relative to the Arch root.
  List<String> get credentialPaths;

  /// Events in one line of output. Lines that aren't JSON are ignored.
  List<AgentEvent> parse(String line);

  /// The model it runs ('' for the CLI's own default).
  String get model;

  /// The fast default model, shown in the settings ('' = the CLI's newest).
  String get defaultModel;

  /// The same agent on [model]; empty means [defaultModel].
  AgentCli withModel(String model);

  /// The command for a process kept running for the whole conversation (no
  /// cold start per message), or null when the CLI only runs one prompt.
  List<String>? liveArgv({String? session}) => null;

  /// One message for that running process (a line on its input), in
  /// conversation [session] when the process needs to be told.
  String liveMessage(String text, {String? session}) => text;

  /// Lines written once when that process starts, before any message (a
  /// protocol's handshake). When there are some, the first message waits for
  /// the conversation's id (a session event) or an error, which ends the process.
  List<String> liveHello({String? session}) => const [];

  /// The same agent for a voice conversation: kept running between turns and
  /// streaming its words as it writes them, where the CLI can (claude); the
  /// others are already as quick as they get.
  AgentCli streaming() => this;

  /// What to write on the program's input for [prompt] (then it is closed);
  /// null: nothing, the prompt is in [argv].
  String? stdinFor(String prompt) => null;

  /// Everything it prints is the reply (no JSON events): a user's own agent.
  bool get plainOutput => false;

  /// An agent the user added (no install or login of ours).
  bool get custom => false;

  static const all = <AgentCli>[ClaudeCli(), CodexCli(), AgyCli(), GrokCli()];

  /// Installed in the background when missing; the others only when the user
  /// asks for them (agent login).
  bool get installedByDefault => true;

  /// [name]'s agent on [model] ('' = its fast default): a built-in one, or
  /// one of the user's [custom] agents; claude when there's none of that name.
  static AgentCli byName(String name, {String model = '', List<CustomAgent> custom = const []}) {
    for (final c in custom) {
      if (c.name == name) return CustomAgentCli(c);
    }
    return all.firstWhere((c) => c.name == name, orElse: () => all.first).withModel(model);
  }
}

enum AgentEventKind {
  /// The conversation id to resume next time.
  session,
  /// A piece of what the agent is saying, exactly as sent (agy streams its
  /// answer a few characters at a time, claude kept running too). [AgentRunner]
  /// joins the pieces into one [text]; only voice asks to see them as well.
  delta,
  /// Something the agent said.
  text,
  /// The agent ran a tool (a short description).
  tool,
  /// The turn finished; [AgentEvent.text] is its final answer when known.
  done,
  /// The turn failed; [AgentEvent.text] says why.
  error,
  /// A helper the agent runs in the background (a subagent) started ("+") or
  /// finished ("-"); the agent reports back in a turn of its own afterwards.
  background,
}

class AgentEvent {
  const AgentEvent(this.kind, [this.text = '', this.from]);
  final AgentEventKind kind;
  final String text;

  /// The conversation it came from, when the agent says (ACP): a helper's own
  /// conversation is not the user's, so its words are not the agent's answer.
  final String? from;

  @override
  String toString() => '${kind.name}: $text';
}

Map<String, Object?>? _json(String line) {
  final t = line.trim();
  if (!t.startsWith('{')) return null;
  try {
    final v = jsonDecode(t);
    return v is Map ? v.cast<String, Object?>() : null;
  } catch (_) {
    return null;
  }
}

/// One line, at most [max] characters, for the log.
String oneLine(String s, [int max = 120]) {
  final flat = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length <= max ? flat : '${flat.substring(0, max - 1)}…';
}

class ClaudeCli extends AgentCli {
  const ClaudeCli({this.model = 'opus', this.effort = 'low', this.live = false});

  /// Kept running between messages (`--input-format stream-json`), its words
  /// streamed as deltas (`--include-partial-messages`): the PC voice's agent,
  /// which must start speaking fast. The home chat runs one `claude -p` per message.
  final bool live;

  /// Every backend runs a reasonably smart model with fast actions: Opus (the
  /// CLI's alias for the newest Opus) at low effort, so each step of a phone
  /// task (run a command, read the screen, tap) comes back quickly.
  @override
  final String model;
  final String effort;

  @override
  String get defaultModel => 'opus';

  @override
  AgentCli withModel(String model) =>
      ClaudeCli(model: model.trim().isEmpty ? defaultModel : model.trim(), effort: effort, live: live);

  @override
  AgentCli streaming() => ClaudeCli(model: model, effort: effort, live: true);

  @override
  List<String>? liveArgv({String? session}) => live
      ? [
          'claude',
          '-p',
          '--input-format',
          'stream-json',
          '--output-format',
          'stream-json',
          '--verbose',
          '--include-partial-messages',
          '--model',
          model,
          '--effort',
          effort,
          '--dangerously-skip-permissions',
          if (session != null && session.isNotEmpty) ...['--resume', session],
        ]
      : null;

  @override
  String liveMessage(String text, {String? session}) => jsonEncode({
        'type': 'user',
        'message': {'role': 'user', 'content': text},
      });

  @override
  String get name => 'claude';
  @override
  String get title => 'Claude Code';

  @override
  List<String> argv(String prompt, {String? session}) => [
        'claude',
        '-p',
        prompt,
        '--model',
        model,
        '--effort',
        effort,
        '--output-format',
        'stream-json',
        '--verbose',
        '--dangerously-skip-permissions',
        if (session != null && session.isNotEmpty) ...['--resume', session],
      ];

  @override
  String get loginCommand => 'claude auth login';

  @override
  String openCommand(String? session) =>
      'claude --model $model --effort $effort --dangerously-skip-permissions'
      '${session == null || session.isEmpty ? '' : ' --resume $session'}';

  @override
  List<String> get binaryPaths =>
      const ['root/.local/bin/claude', 'usr/local/bin/claude', 'usr/bin/claude'];

  @override
  List<String> get credentialPaths => const ['root/.claude/.credentials.json'];

  @override
  List<AgentEvent> parse(String line) {
    final j = _json(line);
    if (j == null) return const [];
    final out = <AgentEvent>[];
    final session = j['session_id'];
    switch (j['type']) {
      case 'system':
        if (j['subtype'] == 'init' && session is String) {
          out.add(AgentEvent(AgentEventKind.session, session));
        }
      case 'stream_event':
        // Kept running: its words as it writes them. A text block after another
        // one starts on a new line, so the sentences don't run together.
        final e = j['event'];
        if (!live || e is! Map) break;
        if (e['type'] == 'content_block_delta') {
          final d = e['delta'];
          if (d is Map && d['type'] == 'text_delta' && d['text'] is String && (d['text'] as String).isNotEmpty) {
            out.add(AgentEvent(AgentEventKind.delta, d['text'] as String));
          }
        } else if (e['type'] == 'content_block_start') {
          final b = e['content_block'];
          final index = e['index'];
          if (b is Map && b['type'] == 'text' && index is int && index > 0) {
            out.add(const AgentEvent(AgentEventKind.delta, '\n'));
          }
        }
      case 'assistant':
        final message = j['message'];
        final content = message is Map ? message['content'] : null;
        if (content is List) {
          for (final c in content.whereType<Map>()) {
            // Kept running, its words came already, as deltas.
            if (live && c['type'] == 'text') continue;
            if (c['type'] == 'text' && c['text'] is String && (c['text'] as String).trim().isNotEmpty) {
              out.add(AgentEvent(AgentEventKind.text, (c['text'] as String).trim()));
            } else if (c['type'] == 'tool_use') {
              out.add(AgentEvent(AgentEventKind.tool, _toolSummary('${c['name']}', c['input'])));
            }
          }
        }
      case 'result':
        if (session is String) out.add(AgentEvent(AgentEventKind.session, session));
        final result = j['result'];
        if (j['is_error'] == true || (j['subtype'] is String && j['subtype'] != 'success')) {
          out.add(AgentEvent(
            AgentEventKind.error,
            result is String && result.isNotEmpty ? result : 'claude stopped: ${j['subtype']}',
          ));
        } else {
          out.add(AgentEvent(AgentEventKind.done, result is String ? result.trim() : ''));
        }
    }
    return out;
  }

  static String _toolSummary(String tool, Object? input) {
    if (input is Map) {
      for (final key in const ['command', 'description', 'file_path', 'pattern', 'url', 'query', 'prompt']) {
        final v = input[key];
        if (v is String && v.trim().isNotEmpty) return '$tool: ${oneLine(v, 100)}';
      }
    }
    return tool;
  }
}

class CodexCli extends AgentCli {
  const CodexCli({this.reasoning = 'low', this.model = ''});

  /// Codex's default model is its newest; reasoning is low for fast actions.
  final String reasoning;

  @override
  final String model;

  @override
  String get defaultModel => '';

  @override
  AgentCli withModel(String model) => CodexCli(reasoning: reasoning, model: model.trim());

  @override
  String get name => 'codex';
  @override
  String get title => 'Codex';

  @override
  List<String> argv(String prompt, {String? session}) => [
        'codex',
        'exec',
        '--json',
        '--skip-git-repo-check',
        '--dangerously-bypass-approvals-and-sandbox',
        '-c',
        'model_reasoning_effort="$reasoning"',
        if (model.isNotEmpty) ...['-m', model],
        if (session != null && session.isNotEmpty) ...['resume', session],
        prompt,
      ];

  @override
  String get loginCommand => 'codex login --device-auth';

  @override
  String openCommand(String? session) =>
      session == null || session.isEmpty
          // Typed into a tab's shell: single quotes keep the TOML string's quotes.
          ? 'codex -c \'model_reasoning_effort="$reasoning"\' --dangerously-bypass-approvals-and-sandbox'
          : 'codex resume $session -c \'model_reasoning_effort="$reasoning"\' --dangerously-bypass-approvals-and-sandbox';

  @override
  List<String> get binaryPaths =>
      const ['usr/local/bin/codex', 'root/.local/bin/codex', 'usr/bin/codex'];

  @override
  List<String> get credentialPaths => const ['root/.codex/auth.json'];

  @override
  List<AgentEvent> parse(String line) {
    final j = _json(line);
    if (j == null) return const [];
    switch (j['type']) {
      case 'thread.started':
        final id = j['thread_id'];
        return id is String ? [AgentEvent(AgentEventKind.session, id)] : const [];
      case 'item.started':
        final item = j['item'];
        if (item is Map && item['type'] == 'command_execution' && item['command'] is String) {
          return [AgentEvent(AgentEventKind.tool, 'shell: ${oneLine(_unwrapShell(item['command'] as String), 100)}')];
        }
        return const [];
      case 'item.completed':
        final item = j['item'];
        if (item is Map && item['type'] == 'agent_message' && item['text'] is String) {
          return [AgentEvent(AgentEventKind.text, (item['text'] as String).trim())];
        }
        return const [];
      case 'turn.completed':
        return const [AgentEvent(AgentEventKind.done)];
      case 'turn.failed':
        final e = j['error'];
        return [AgentEvent(AgentEventKind.error, _codexError(e is Map ? e['message'] : e))];
      case 'error':
        return [AgentEvent(AgentEventKind.error, _codexError(j['message']))];
    }
    return const [];
  }

  /// `/usr/bin/bash -lc 'echo hi'` -> `echo hi`.
  static String _unwrapShell(String command) {
    final m = RegExp(r"""^\S*(?:bash|sh) -lc (['"])(.*)\1$""", dotAll: true).firstMatch(command);
    return m == null ? command : m.group(2)!;
  }

  /// Codex nests the API's error JSON in the message; show its own words.
  static String _codexError(Object? message) {
    final text = '${message ?? 'codex failed'}';
    final inner = _json(text);
    final e = inner?['error'];
    if (e is Map && e['message'] is String) return e['message'] as String;
    return text;
  }
}

class AgyCli extends AgentCli {
  /// Gemini 4 Hydrogen at low effort for fast actions (the effort is part of
  /// agy's model ids); [effort] is for the voice call's agent.
  const AgyCli({this.effort = 'low', this.model = 'gemini-4-hydrogen-low'});
  final String effort;

  @override
  final String model;

  @override
  String get defaultModel => 'gemini-4-hydrogen-low';

  @override
  AgentCli withModel(String model) => AgyCli(effort: effort, model: model.trim().isEmpty ? defaultModel : model.trim());

  /// agy's model ids carry their effort ("gemini-4-hydrogen-low"); others get [effort].
  List<String> get _modelArgs => [
        '--model',
        model,
        if (!RegExp(r'-(low|medium|high|xhigh|max)$').hasMatch(model)) ...['--effort', effort],
      ];

  @override
  List<String>? liveArgv({String? session}) => [
        'agy',
        '--input-format',
        'stream-json',
        '--output-format',
        'stream-json',
        '--dangerously-skip-permissions',
        ..._modelArgs,
        if (session != null && session.isNotEmpty) ...['--conversation', session],
      ];

  @override
  String liveMessage(String text, {String? session}) => jsonEncode({
        'event': 'user',
        'message': {'content': text},
      });

  @override
  String get name => 'agy';
  @override
  String get title => 'Antigravity';

  @override
  List<String> argv(String prompt, {String? session}) => [
        'agy',
        '-p',
        prompt,
        '--output-format',
        'stream-json',
        '--dangerously-skip-permissions',
        ..._modelArgs,
        if (session != null && session.isNotEmpty) ...['--conversation', session],
      ];

  @override
  String get loginCommand => 'agy';

  @override
  String openCommand(String? session) =>
      'agy --dangerously-skip-permissions ${_modelArgs.join(' ')}'
      '${session == null || session.isEmpty ? '' : ' --conversation $session'}';

  @override
  List<String> get binaryPaths =>
      const ['root/.local/bin/agy', 'usr/local/bin/agy', 'usr/bin/agy'];

  @override
  List<String> get credentialPaths =>
      const ['root/.gemini/antigravity-cli/antigravity-oauth-token'];

  @override
  List<AgentEvent> parse(String line) {
    final j = _json(line);
    if (j == null) return const [];
    switch (j['event']) {
      case 'init':
        final id = j['conversation_id'];
        return id is String ? [AgentEvent(AgentEventKind.session, id)] : const [];
      case 'step_update':
        final u = j['step_update'];
        if (u is! Map) return const [];
        if (u['step_type'] == 'agent_response' && u['text_delta'] is String) {
          // Untrimmed: a piece can end mid-word or on the space between words.
          final t = u['text_delta'] as String;
          return t.isEmpty ? const [] : [AgentEvent(AgentEventKind.delta, t)];
        }
        if (u['step_type'] == 'tool' && u['state'] == 'ACTIVE') {
          final info = u['tool_info'];
          final params = info is Map ? info['parameters'] : null;
          final command = params is Map ? params['CommandLine'] : null;
          final tool = '${u['tool_name'] ?? 'tool'}';
          return [
            AgentEvent(
              AgentEventKind.tool,
              command is String ? '$tool: ${oneLine(command, 100)}' : tool,
            ),
          ];
        }
        return const [];
      case 'result':
        final r = j['result'];
        if (r is! Map) return const [];
        final out = <AgentEvent>[
          if (r['conversation_id'] is String) AgentEvent(AgentEventKind.session, r['conversation_id'] as String),
        ];
        if (r['status'] == 'SUCCESS') {
          out.add(AgentEvent(AgentEventKind.done, '${r['response'] ?? ''}'.trim()));
        } else {
          out.add(AgentEvent(AgentEventKind.error, '${r['error'] ?? r['response'] ?? 'agy stopped: ${r['status']}'}'));
        }
        return out;
      case 'error':
        return [AgentEvent(AgentEventKind.error, '${j['message'] ?? j['error'] ?? 'agy failed'}')];
    }
    return const [];
  }
}

class GrokCli extends AgentCli {
  /// Grok Build's default model (its newest) at low reasoning effort, for fast actions.
  const GrokCli({this.effort = 'low', this.model = '', this.live = false});
  final String effort;

  /// Kept running between messages, as an ACP agent (`grok agent stdio`): the
  /// voice's agent, which must start speaking fast (a `grok -p` per message
  /// pays about three seconds of start-up each time). The home chat runs one
  /// `grok -p` per message.
  final bool live;

  @override
  final String model;

  @override
  String get defaultModel => '';

  @override
  AgentCli withModel(String model) => GrokCli(effort: effort, model: model.trim(), live: live);

  @override
  AgentCli streaming() => GrokCli(effort: effort, model: model, live: true);

  @override
  List<String>? liveArgv({String? session}) => live
      ? [
          'grok',
          'agent',
          '--always-approve',
          '--reasoning-effort',
          effort,
          if (model.isNotEmpty) ...['-m', model],
          'stdio',
        ]
      : null;

  /// Where its conversations live: the agents run as root in Arch.
  static const home = '/root';

  static String _rpc(Object id, String method, Map<String, Object?> params) =>
      jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params});

  /// Opens the conversation: `session/load` on [session] (its id rides in the
  /// request's id, so the answer says which one it was), else `session/new`.
  @override
  List<String> liveHello({String? session}) => [
        _rpc('init', 'initialize', {'protocolVersion': 1, 'clientCapabilities': <String, Object?>{}}),
        if (session != null && session.isNotEmpty)
          _rpc('load:$session', 'session/load', {'sessionId': session, 'cwd': home, 'mcpServers': <Object?>[]})
        else
          _rpc('new', 'session/new', {'cwd': home, 'mcpServers': <Object?>[]}),
      ];

  static int _prompts = 0;

  @override
  String liveMessage(String text, {String? session}) => _rpc('p-${++_prompts}', 'session/prompt', {
        'sessionId': session ?? '',
        'prompt': [
          {'type': 'text', 'text': text},
        ],
      });

  /// Not installed unless asked for: it needs a SuperGrok or X Premium+ plan.
  @override
  bool get installedByDefault => false;

  @override
  String get name => 'grok';
  @override
  String get title => 'Grok Build';

  @override
  List<String> argv(String prompt, {String? session}) => [
        'grok',
        '-p',
        prompt,
        '--output-format',
        'stream-json',
        // Its words as it writes them (the assistant lines with a timestamp).
        '--include-partial-messages',
        '--always-approve',
        '--reasoning-effort',
        effort,
        if (model.isNotEmpty) ...['--model', model],
        if (session != null && session.isNotEmpty) ...['--resume', session],
      ];

  @override
  String get loginCommand => 'grok login';

  @override
  String openCommand(String? session) =>
      'grok --always-approve --reasoning-effort $effort${model.isEmpty ? '' : ' --model $model'}'
      '${session == null || session.isEmpty ? '' : ' --resume $session'}';

  @override
  List<String> get binaryPaths =>
      const ['root/.grok/bin/grok', 'usr/local/bin/grok', 'root/.local/bin/grok'];

  @override
  List<String> get credentialPaths => const ['root/.grok/auth.json'];

  @override
  List<AgentEvent> parse(String line) {
    final j = _json(line);
    if (j == null) return const [];
    if (j['jsonrpc'] == '2.0') return _parseAcp(j);
    final session = j['session_id'];
    switch (j['type']) {
      case 'system':
        if (j['subtype'] == 'init' && session is String) return [AgentEvent(AgentEventKind.session, session)];
      case 'assistant':
        // With partial messages its words come a few at a time, each line with a
        // timestamp; the line without one repeats the last message whole: skip it.
        if (j['timestamp_ms'] == null) return const [];
        final message = j['message'];
        final content = message is Map ? message['content'] : null;
        if (content is! List) return const [];
        return [
          for (final c in content.whereType<Map>())
            if (c['type'] == 'text' && c['text'] is String && (c['text'] as String).isNotEmpty)
              AgentEvent(AgentEventKind.delta, c['text'] as String),
        ];
      case 'tool_call':
        if (j['subtype'] != 'started') return const [];
        final call = j['tool_call'];
        if (call is! Map || call.isEmpty) return const [];
        final key = '${call.keys.first}';
        final tool = key.endsWith('ToolCall') ? key.substring(0, key.length - 'ToolCall'.length) : key;
        final body = call.values.first;
        final args = body is Map ? body['args'] : null;
        if (args is Map) {
          for (final k in const ['command', 'path', 'pattern', 'url', 'query', 'description']) {
            final v = args[k];
            if (v is String && v.trim().isNotEmpty) return [AgentEvent(AgentEventKind.tool, '$tool: ${oneLine(v, 100)}')];
          }
        }
        return [AgentEvent(AgentEventKind.tool, tool)];
      case 'result':
        final out = <AgentEvent>[if (session is String) AgentEvent(AgentEventKind.session, session)];
        final result = j['result'];
        if (j['is_error'] == true || (j['subtype'] is String && j['subtype'] != 'success')) {
          out.add(AgentEvent(
            AgentEventKind.error,
            result is String && result.isNotEmpty ? result : 'grok stopped: ${j['subtype']}',
          ));
        } else {
          // Its result runs every message together; the words came already, as deltas.
          out.add(const AgentEvent(AgentEventKind.done));
        }
        return out;
      case 'error':
        final e = j['error'];
        return [AgentEvent(AgentEventKind.error, '${j['message'] ?? (e is Map ? e['message'] : e) ?? 'grok failed'}')];
    }
    return const [];
  }

  /// The kept-running agent's ACP lines: answers to our requests (by id) and
  /// session updates. Its own `_x.ai/...` notifications are ignored.
  static List<AgentEvent> _parseAcp(Map<String, Object?> j) {
    final id = j['id'];
    if (j['method'] == '_x.ai/session_notification') {
      // Its own notices: background helpers starting and finishing, and the
      // end of a turn it began by itself (a helper reported back).
      final params = j['params'];
      final u = params is Map ? params['update'] : null;
      final sid = params is Map && params['sessionId'] is String ? params['sessionId'] as String : null;
      if (u is! Map || sid == null) return const [];
      switch (u['sessionUpdate']) {
        case 'subagent_spawned':
          return [AgentEvent(AgentEventKind.background, '+', sid)];
        case 'subagent_finished':
          return [AgentEvent(AgentEventKind.background, '-', sid)];
        case 'turn_completed':
          return [AgentEvent(AgentEventKind.done, '', sid)];
      }
      return const [];
    }
    if (j['method'] == 'session/update') {
      final params = j['params'];
      final u = params is Map ? params['update'] : null;
      if (u is! Map) return const [];
      final sid = params is Map && params['sessionId'] is String ? params['sessionId'] as String : null;
      switch (u['sessionUpdate']) {
        case 'agent_message_chunk':
          final c = u['content'];
          final t = c is Map ? c['text'] : null;
          return t is String && t.isNotEmpty ? [AgentEvent(AgentEventKind.delta, t, sid)] : const [];
        case 'tool_call':
          final title = '${u['title'] ?? 'tool'}';
          final tool = title == 'run_terminal_command' ? 'shell' : title;
          final input = u['rawInput'];
          if (input is Map) {
            for (final k in const ['command', 'path', 'pattern', 'url', 'query', 'description']) {
              final v = input[k];
              if (v is String && v.trim().isNotEmpty) return [AgentEvent(AgentEventKind.tool, '$tool: ${oneLine(v, 100)}', sid)];
            }
          }
          return [AgentEvent(AgentEventKind.tool, tool, sid)];
      }
      return const [];
    }
    if (id is! String || j.containsKey('method')) return const [];
    final e = j['error'];
    final why = e is Map ? '${e['message'] ?? e}' : '$e';
    if (id == 'new') {
      final r = j['result'];
      final sid = r is Map ? r['sessionId'] : null;
      if (sid is String && sid.isNotEmpty) return [AgentEvent(AgentEventKind.session, sid)];
      return [AgentEvent(AgentEventKind.error, 'grok could not start a conversation: $why')];
    }
    if (id.startsWith('load:')) {
      if (e == null) return [AgentEvent(AgentEventKind.session, id.substring(5))];
      // Words home_agent knows: the conversation is started afresh.
      return [AgentEvent(AgentEventKind.error, 'grok: no session to resume ($why)')];
    }
    if (id == 'init') return e == null ? const [] : [AgentEvent(AgentEventKind.error, 'grok: $why')];
    if (id.startsWith('p-')) {
      return e == null ? const [AgentEvent(AgentEventKind.done)] : [AgentEvent(AgentEventKind.error, 'grok: $why')];
    }
    return const [];
  }
}

/// What is installed and logged in, read straight from the Arch root on the
/// phone's storage (no process needed, so the home bar can check it often).
class AgentInstall {
  const AgentInstall({required this.installed, required this.loggedIn});
  final bool installed;
  final bool loggedIn;
}

class AgentStatus {
  AgentStatus(this.rootfs);

  /// The Arch root folder on the phone (its `/`).
  final String rootfs;

  static bool _present(String path) {
    // Links point inside Arch (/root/.local/share/...): seen from Android
    // they dangle, so the link itself counts.
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    return type != FileSystemEntityType.notFound;
  }

  AgentInstall of(AgentCli cli) {
    // The user's own command: nothing of ours to install or log in to.
    if (cli.custom) return const AgentInstall(installed: true, loggedIn: true);
    final installed = cli.binaryPaths.any((p) => _present('$rootfs/$p'));
    final loggedIn = cli.credentialPaths.any((p) {
      final f = File('$rootfs/$p');
      try {
        return f.existsSync() && f.lengthSync() > 0;
      } catch (_) {
        return false;
      }
    });
    return AgentInstall(installed: installed, loggedIn: loggedIn);
  }

  /// Names of the agents that are installed and logged in.
  List<String> ready() => [
        for (final c in AgentCli.all)
          if (of(c).installed && of(c).loggedIn) c.name,
      ];

  bool get allInstalled => AgentCli.all.where((c) => c.installedByDefault).every((c) => of(c).installed);
}
