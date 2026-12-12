import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';

import 'fake_process.dart';

AslCommand _command(List<String> argv) =>
    AslCommand(executable: 'proot', arguments: ['tl-exec', ...argv], environment: const {}, workingDirectory: '/arch');

/// Lines as Grok Build 1.0.106 writes them over ACP (`grok agent stdio`), cut down.
String _chunk(String t) => jsonEncode({
      'jsonrpc': '2.0',
      'method': 'session/update',
      'params': {
        'sessionId': 'g1',
        'update': {
          'sessionUpdate': 'agent_message_chunk',
          'content': {'type': 'text', 'text': t},
        },
      },
    });

const _toolCall = '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"g1","update":'
    '{"sessionUpdate":"tool_call","toolCallId":"call-1","title":"run_terminal_command",'
    '"rawInput":{"command":"phone battery","description":"Read phone battery status"}}}}';
const _noise = '{"jsonrpc":"2.0","method":"_x.ai/session/setup","params":{"method":"session/new","phase":"auth","sessionId":null}}';

/// The requests written so far (one JSON-RPC object per line).
List<Map<String, Object?>> _requests(LiveFakeProcess p) => [
      for (final l in const LineSplitter().convert(p.typed))
        if (l.trim().isNotEmpty) (jsonDecode(l) as Map).cast<String, Object?>(),
    ];

Future<Map<String, Object?>> _waitFor(LiveFakeProcess p, String method) async {
  for (var i = 0; i < 200; i++) {
    final r = _requests(p).where((r) => r['method'] == method);
    if (r.isNotEmpty) return r.last;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('no $method');
}

void main() {
  test('the home chat runs grok -p per message; for voice it is kept running over ACP', () {
    const home = GrokCli();
    expect(home.liveArgv(), isNull);
    final voice = home.streaming();
    expect(voice.liveArgv(), ['grok', 'agent', '--always-approve', '--reasoning-effort', 'low', 'stdio']);
    expect(home.withModel('grok-4.7-build-fast').streaming().liveArgv(), containsAllInOrder(['-m', 'grok-4.7-build-fast', 'stdio']));
    final hello = [for (final l in voice.liveHello()) jsonDecode(l)];
    expect(hello.map((h) => h['method']), ['initialize', 'session/new']);
    final resume = [for (final l in voice.liveHello(session: 'g0')) jsonDecode(l)];
    expect(resume.last['method'], 'session/load');
    expect(resume.last['id'], 'load:g0');
    expect(resume.last['params']['sessionId'], 'g0');
    final prompt = jsonDecode(voice.liveMessage('hi', session: 'g1'));
    expect(prompt['method'], 'session/prompt');
    expect(prompt['params'], {
      'sessionId': 'g1',
      'prompt': [
        {'type': 'text', 'text': 'hi'},
      ],
    });
  });

  test('ACP lines: words as deltas, tools, done on the prompt\'s answer; its own notices ignored', () {
    final cli = const GrokCli().streaming();
    expect(cli.parse(_noise), isEmpty);
    expect(cli.parse('{"jsonrpc":"2.0","id":"init","result":{"protocolVersion":1}}'), isEmpty);
    expect(cli.parse('{"jsonrpc":"2.0","id":"new","result":{"sessionId":"g1"}}').single.text, 'g1');
    expect(cli.parse('{"jsonrpc":"2.0","id":"load:g0","result":{}}').single.text, 'g0');
    expect(
      cli.parse('{"jsonrpc":"2.0","id":"load:g0","error":{"code":-32602,"message":"Session not found"}}').single,
      isA<AgentEvent>().having((e) => e.kind, 'kind', AgentEventKind.error).having((e) => e.text, 'text', contains('no session')),
    );
    expect(cli.parse(_chunk(' battery')).single.text, ' battery');
    expect(cli.parse(_toolCall).single.text, 'shell: phone battery');
    expect(cli.parse('{"jsonrpc":"2.0","id":"p-3","result":{"stopReason":"end_turn"}}').single.kind, AgentEventKind.done);
    expect(cli.parse('{"jsonrpc":"2.0","id":"p-3","error":{"message":"rate limited"}}').single.text, 'grok: rate limited');
  });

  test('a voice turn: the conversation opens first, then the prompt; deltas, tool, done; the next turn reuses it', () async {
    final procs = <LiveFakeProcess>[];
    final saved = <Map<String, String>>[];
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => LiveFakeProcess().also(procs.add),
      onSessionsChanged: saved.add,
    );
    final cli = const GrokCli().streaming();
    final events = <AgentEvent>[];
    final done = runner.run(cli, 'battery?', deltas: true).listen(events.add).asFuture<void>();
    final p = await () async {
      while (procs.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return procs.single;
    }();
    await _waitFor(p, 'session/new');
    expect(_requests(p).where((r) => r['method'] == 'session/prompt'), isEmpty, reason: 'waits for the conversation');
    p.out('$_noise\n{"jsonrpc":"2.0","id":"init","result":{}}\n{"jsonrpc":"2.0","id":"new","result":{"sessionId":"g1"}}\n');
    final prompt = await _waitFor(p, 'session/prompt');
    expect((prompt['params'] as Map)['sessionId'], 'g1');
    expect(((prompt['params'] as Map)['prompt'] as List).single['text'], '$agentContext\n\nbattery?');
    p.out('$_toolCall\n${_chunk('It is ')}\n${_chunk('25%.')}\n{"jsonrpc":"2.0","id":"${prompt['id']}","result":{"stopReason":"end_turn"}}\n');
    await done;
    expect(events.map((e) => e.kind), [
      AgentEventKind.tool,
      AgentEventKind.delta,
      AgentEventKind.delta,
      AgentEventKind.text,
      AgentEventKind.done,
    ]);
    expect(events.firstWhere((e) => e.kind == AgentEventKind.text).text, 'It is 25%.');
    expect(runner.sessions['grok'], 'g1');
    expect(saved.last, {'grok': 'g1'});

    final again = <AgentEvent>[];
    final done2 = runner.run(cli, 'thanks').listen(again.add).asFuture<void>();
    for (var i = 0; i < 200 && _requests(p).where((r) => r['method'] == 'session/prompt').length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final second = _requests(p).where((r) => r['method'] == 'session/prompt').last;
    expect(second['id'], isNot(prompt['id']));
    expect(((second['params'] as Map)['prompt'] as List).single['text'], '$agentContext\n\nthanks');
    p.out('${_chunk('Sure.')}\n{"jsonrpc":"2.0","id":"${second['id']}","result":{"stopReason":"end_turn"}}\n');
    await done2;
    expect(again.last.kind, AgentEventKind.done);
    expect(procs.length, 1);
    expect(_requests(p).where((r) => r['method'] == 'initialize').length, 1);
  });

  test('a conversation it can no longer load: the turn fails with "no session" and the process ends', () async {
    final procs = <LiveFakeProcess>[];
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => LiveFakeProcess().also(procs.add),
      sessions: const {'grok': 'gone'},
    );
    final cli = const GrokCli().streaming();
    final events = <AgentEvent>[];
    final done = runner.run(cli, 'hi').listen(events.add).asFuture<void>();
    while (procs.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final p = procs.single;
    final load = await _waitFor(p, 'session/load');
    expect(load['id'], 'load:gone');
    // A resumed conversation's history is replayed first: not part of any turn.
    p.out('${_chunk('old words')}\n{"jsonrpc":"2.0","id":"load:gone","error":{"message":"Session not found"}}\n');
    await done;
    expect(events.single.kind, AgentEventKind.error);
    expect(events.single.text, contains('no session'));
    expect(p.killed, isNotEmpty);
    expect(runner.warm, isFalse);
  });

  test('background helpers: their own words are dropped; the report comes later; the process waits for them', () async {
    final cli = const GrokCli().streaming();
    String note(String sid, Map<String, Object?> update) =>
        jsonEncode({'jsonrpc': '2.0', 'method': '_x.ai/session_notification', 'params': {'sessionId': sid, 'update': update}});
    String helperChunk(String t) => _chunk(t).replaceFirst('"g1"', '"h1"');
    expect(cli.parse(helperChunk('03:22:40')).single.from, 'h1');
    expect(cli.parse(note('g1', {'sessionUpdate': 'subagent_spawned', 'subagent_id': 'h1'})).single.kind, AgentEventKind.background);
    expect(cli.parse(note('g1', {'sessionUpdate': 'subagent_finished', 'subagent_id': 'h1'})).single.text, '-');
    expect(cli.parse(note('g1', {'sessionUpdate': 'turn_completed'})).single.from, 'g1');

    final procs = <LiveFakeProcess>[];
    final runner = AgentRunner(exec: (argv) async => _command(argv), start: (_) async => LiveFakeProcess().also(procs.add));
    var changes = 0;
    runner.onBackgroundChanged = () => changes++;
    final later = <AgentEvent>[];
    runner.later.listen(later.add);
    final events = <AgentEvent>[];
    final done = runner.run(cli, 'check my mail', deltas: true).listen(events.add).asFuture<void>();
    while (procs.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final p = procs.single;
    await _waitFor(p, 'session/new');
    p.out('{"jsonrpc":"2.0","id":"init","result":{}}\n{"jsonrpc":"2.0","id":"new","result":{"sessionId":"g1"}}\n');
    final prompt = await _waitFor(p, 'session/prompt');
    // It hands the job to a helper and ends its turn at once; its own turn notice comes before the answer.
    p.out('${note('g1', {'sessionUpdate': 'subagent_spawned', 'subagent_id': 'h1'})}\n${_chunk('On it.')}\n'
        '${helperChunk('helper thinking')}\n${note('g1', {'sessionUpdate': 'turn_completed'})}\n'
        '{"jsonrpc":"2.0","id":"${prompt['id']}","result":{"stopReason":"end_turn"}}\n');
    await done;
    expect(events.where((e) => e.kind == AgentEventKind.text).single.text, 'On it.');
    expect(runner.background, 1);
    // The screen goes off: the helper is still at work, so the process stays.
    runner.sleep();
    expect(runner.warm, isTrue);
    expect(p.killed, isEmpty);
    // The helper's chatter isn't the agent's; then it finishes and the agent reports back by itself.
    p.out('${helperChunk('03:22:40')}\n${note('h1', {'sessionUpdate': 'turn_completed'})}\n'
        '${note('g1', {'sessionUpdate': 'subagent_finished', 'subagent_id': 'h1'})}\n'
        '${_chunk('You have two ')}\n${_chunk('important emails.')}\n${note('g1', {'sessionUpdate': 'turn_completed'})}\n');
    for (var i = 0; i < 200 && !later.any((e) => e.kind == AgentEventKind.done); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(later.where((e) => e.kind == AgentEventKind.delta).map((e) => e.text).join(), 'You have two important emails.');
    expect(runner.background, 0);
    expect(changes, greaterThanOrEqualTo(2));
    // Reported back: the end that the screen asked for happens now.
    expect(runner.warm, isFalse);
  });
}
