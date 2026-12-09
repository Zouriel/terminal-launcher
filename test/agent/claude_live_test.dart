import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';

import 'fake_process.dart';

AslCommand _command(List<String> argv) =>
    AslCommand(executable: 'proot', arguments: ['tl-exec', ...argv], environment: const {}, workingDirectory: '/arch');

/// Claude Code 2.1 kept running for voice (`--input-format stream-json
/// --include-partial-messages`): one turn that says something, runs a tool
/// (after a thinking block) and answers. Recorded from the real CLI.
final _fixture = File('test/agent/fixtures/claude-live.jsonl').readAsLinesSync();

void main() {
  test('the home chat runs claude once per message; for voice it is kept running and streams', () {
    const home = ClaudeCli();
    expect(home.liveArgv(), isNull);
    final voice = home.withModel('sonnet').streaming();
    final argv = voice.liveArgv(session: 's1')!;
    expect(argv, containsAllInOrder(['claude', '-p', '--input-format', 'stream-json', '--output-format', 'stream-json']));
    expect(argv, contains('--include-partial-messages'));
    expect(argv, containsAllInOrder(['--model', 'sonnet', '--effort', 'low']));
    expect(argv.sublist(argv.length - 2), ['--resume', 's1']);
    expect(jsonDecode(voice.liveMessage('hi')), {
      'type': 'user',
      'message': {'role': 'user', 'content': 'hi'},
    });
    // Other agents are as they are.
    expect(const CodexCli().streaming(), isA<CodexCli>());
    expect(const AgyCli().streaming().liveArgv(), isNotNull);
  });

  test('kept running: words come as deltas (not again whole), tools and the result as before', () {
    final cli = const ClaudeCli().streaming();
    final events = [for (final l in _fixture) ...cli.parse(l)];
    expect(events.where((e) => e.kind == AgentEventKind.text), isEmpty);
    final deltas = events.where((e) => e.kind == AgentEventKind.delta).map((e) => e.text).join();
    expect(deltas, 'Let me check.\nAll good, it printed hi.');
    expect(events.where((e) => e.kind == AgentEventKind.tool).single.text, startsWith('Bash: echo hi'));
    expect(events.last.kind, AgentEventKind.done);
    expect(events.last.text, 'All good, it printed hi.');
    // Once per message (the home chat): the same lines give whole texts, no deltas.
    final once = [for (final l in _fixture) ...const ClaudeCli().parse(l)];
    expect(once.where((e) => e.kind == AgentEventKind.delta), isEmpty);
    expect(once.where((e) => e.kind == AgentEventKind.text).map((e) => e.text), ['Let me check.', 'All good, it printed hi.']);
  });

  test('a voice turn on the kept-running claude: deltas as they come, joined texts for the log', () async {
    final procs = <ReplyingProcess>[];
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => ReplyingProcess(_fixture).also(procs.add),
    );
    final cli = const ClaudeCli().streaming();
    final events = await runner.run(cli, 'check', deltas: true).toList();
    expect(events.map((e) => e.kind), [
      AgentEventKind.delta,
      AgentEventKind.text,
      AgentEventKind.tool,
      AgentEventKind.delta,
      AgentEventKind.delta,
      AgentEventKind.delta,
      AgentEventKind.text,
      AgentEventKind.done,
    ]);
    expect(events.where((e) => e.kind == AgentEventKind.text).map((e) => e.text), ['Let me check.', 'All good, it printed hi.']);
    // The same process answers the next turn; the message is a stream-json user line.
    final again = await runner.run(cli, 'again').toList();
    expect(again.where((e) => e.kind == AgentEventKind.delta), isEmpty); // not asked for
    expect(again.last.kind, AgentEventKind.done);
    expect(procs.length, 1);
    expect(procs.single.received.length, 2);
    // The home bar's rules go with every turn (they keep phone ask in view).
    expect(jsonDecode(procs.single.received.last)['message']['content'], '$agentContext\n\nagain');
    expect(runner.sessions['claude'], '0f5c2a1e-session');
  });
}
