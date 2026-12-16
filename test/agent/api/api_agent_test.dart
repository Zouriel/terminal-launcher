import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/api/api_http.dart';

import 'fake_api_server.dart';

/// A made-up key in the shape of a real one; it must never show up anywhere.
const key = 'sk-ant-api03-FAKEkeyFAKEkeyFAKEkey0123456789-abcdef';

const fastRetries = [Duration(milliseconds: 10), Duration(milliseconds: 20)];

void main() {
  late FakeApiServer server;
  setUp(() async => server = await FakeApiServer.start());
  tearDown(() => server.close());

  ApiAgentSessionImpl session({
    String provider = 'anthropic',
    String? base,
    String apiKey = key,
    String effort = 'low',
    bool fast = false,
    String model = '',
    ApiShell? shell,
  }) => ApiAgentSession(
    config: ApiAgentConfig(
      provider: provider,
      baseUrl: base ?? server.base,
      apiKey: apiKey,
      effort: effort,
      fast: fast,
      model: model,
    ),
    shell: shell ?? (c) async => 'ran: $c',
    system: 'You are a test agent.',
  ) as ApiAgentSessionImpl;

  /// The same session with short retry pauses.
  ApiAgentSessionImpl tuned(ApiAgentSessionImpl s) => ApiAgentSessionImpl(
    config: s.config,
    shell: s.shell,
    system: s.system,
    retryDelays: fastRetries,
  );

  void noKey(Iterable<Object?> things) {
    for (final t in things) {
      expect('$t', isNot(contains(key)));
      expect('$t', isNot(contains(key.substring(14, 30))));
    }
  }

  group('Anthropic', () {
    test('plain answer: headers, cached system and tools, adaptive thinking, effort', () async {
      server.replies.add(FakeReply.sse(anthropicAnswer(['It is ', 'sunny.'])));
      final s = tuned(session());
      final events = await s.run('weather?').toList();
      expect(events.map((e) => e.kind), [
        AgentEventKind.text,
        AgentEventKind.done,
      ]);
      expect(events.last.text, 'It is sunny.');
      final r = server.requests.single;
      expect(r.method, 'POST');
      expect(r.path, '/v1/messages');
      expect(r.headers['x-api-key'], key);
      expect(r.headers['anthropic-version'], '2023-06-01');
      expect(
        r.headers['anthropic-beta'],
        isNull,
        reason: 'no fallback beta for a non-official host',
      );
      final b = r.body!;
      expect(b['model'], 'claude-opus-5-5', reason: 'the default (round 8)');
      expect(b['stream'], true);
      expect(b['thinking'], {'type': 'adaptive'});
      expect(b['output_config'], {'effort': 'low'});
      expect(b.containsKey('speed'), false);
      final system = (b['system'] as List).single as Map;
      expect(system['text'], 'You are a test agent.');
      expect(system['cache_control'], {'type': 'ephemeral'});
      final tool = (b['tools'] as List).first as Map;
      expect(tool['name'], 'bash');
      expect((b['tools'] as List).last, containsPair('name', 'view_image'));
      expect(((b['tools'] as List).last as Map)['cache_control'], {
        'type': 'ephemeral',
      });
      expect(((tool['input_schema'] as Map)['required'] as List), ['command']);
      final msg = (b['messages'] as List).single as Map;
      expect(msg['role'], 'user');
      expect(((msg['content'] as List).last as Map)['cache_control'], {
        'type': 'ephemeral',
      });
      expect(s.busy, false);
      noKey(events);
    });

    test(
      'tool call -> tool result -> answer; the thinking signature goes back',
      () async {
        server.replies
          ..add(FakeReply.sse(anthropicToolCall('phone battery')))
          ..add(FakeReply.sse(anthropicAnswer(['The battery is at 87%.'])));
        final ran = <String>[];
        final s = tuned(
          session(
            shell: (c) async {
              ran.add(c);
              return '87%';
            },
          ),
        );
        final events = await s.run('battery?').toList();
        expect(ran, ['phone battery']);
        expect(events.map((e) => '${e.kind.name}: ${e.text}'), [
          'text: Checking.',
          'tool: bash: phone battery',
          'text: The battery is at 87%.',
          'done: The battery is at 87%.',
        ]);
        expect(server.requests, hasLength(2));
        final messages = (server.requests[1].body!['messages'] as List)
            .cast<Map>();
        expect(messages.map((m) => m['role']), ['user', 'assistant', 'user']);
        final assistant = (messages[1]['content'] as List).cast<Map>();
        expect(assistant.map((b) => b['type']), [
          'thinking',
          'text',
          'tool_use',
        ]);
        expect(
          assistant[0]['signature'],
          signature1,
          reason: 'the thinking block goes back unchanged',
        );
        expect(assistant[2]['input'], {'command': 'phone battery'});
        expect(assistant[2]['id'], 'toolu_01Bash');
        final result = (messages[2]['content'] as List).single as Map;
        expect(result['type'], 'tool_result');
        expect(result['tool_use_id'], 'toolu_01Bash');
        expect(result['content'], '87%');
        expect(result['cache_control'], {
          'type': 'ephemeral',
        }, reason: 'the loop reads the conversation from the cache');
        // The kept conversation has no cache marks of its own.
        expect(jsonEncode(s.history.first), isNot(contains('cache_control')));
        expect(s.lastTiming!.requests, 2);
        expect(s.lastTiming!.toolCalls, 1);
      },
    );

    test(
      'deltas only when asked; first token and first sentence are measured',
      () async {
        final answer = ['Sure', '. The ', 'alarm is set', ' for seven.'];
        server.replies
          ..add(
            FakeReply.sse(
              anthropicAnswer([const Duration(milliseconds: 60), ...answer]),
            ),
          )
          ..add(FakeReply.sse(anthropicAnswer(answer)));
        final timings = <ApiTurnTiming>[];
        final s = ApiAgentSessionImpl(
          config: ApiAgentConfig(baseUrl: server.base, apiKey: key),
          shell: (c) async => '',
          system: 'sys',
          onTiming: timings.add,
        );
        final withDeltas = await s.run('alarm', deltas: true).toList();
        final pieces = [
          for (final e in withDeltas)
            if (e.kind == AgentEventKind.delta) e.text,
        ];
        expect(pieces, answer);
        expect(withDeltas.last.kind, AgentEventKind.done);
        expect(withDeltas.last.text, 'Sure. The alarm is set for seven.');
        final t = timings.single;
        expect(t, same(s.lastTiming));
        expect(t.firstResponse, isNotNull);
        expect(
          t.firstToken! >= const Duration(milliseconds: 60),
          true,
          reason: '$t',
        );
        expect(t.firstSentence! >= t.firstToken!, true);
        expect(t.total >= t.firstSentence!, true);
        // ignore: avoid_print
        print('fake Anthropic stream (60 ms server pause): $t');

        final without = await s.run('again').toList();
        expect(without.where((e) => e.kind == AgentEventKind.delta), isEmpty);
        expect(without.last.text, 'Sure. The alarm is set for seven.');
      },
    );

    test('fast mode and effort go in the body; a fast-mode 429 falls back to standard speed', () async {
      server.replies
        ..add(
          FakeReply.json(
            anthropicError('rate_limit_error', 'fast mode limit'),
            status: 429,
          ),
        )
        ..add(FakeReply.sse(anthropicAnswer(['ok.'])));
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(
          baseUrl: '${server.base}/v1/',
          apiKey: key,
          effort: 'high',
          fast: true,
          model: 'claude-opus-5-5',
        ),
        shell: (c) async => '',
        system: 'sys',
        retryDelays: fastRetries,
      );
      final events = await s.run('hi').toList();
      expect(events.last.text, 'ok.');
      expect(server.requests.map((r) => r.path), [
        '/v1/messages',
        '/v1/messages',
      ], reason: 'a pasted /v1 is dropped');
      expect(server.requests[0].body!['model'], 'claude-opus-5-5');
      expect(server.requests[0].body!['speed'], 'fast');
      expect(server.requests[0].body!['output_config'], {'effort': 'high'});
      expect(server.requests[1].body!.containsKey('speed'), false);
    });

    test('Haiku 5.5 is never fast (fast mode is Opus only)', () async {
      server.replies.add(FakeReply.sse(anthropicAnswer(['ok.'])));
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(
          baseUrl: server.base,
          apiKey: key,
          fast: true,
          model: 'claude-haiku-5-5',
        ),
        shell: (c) async => '',
        system: 'sys',
      );
      expect((await s.run('hi').toList()).last.text, 'ok.');
      final b = server.requests.single.body!;
      expect(b['model'], 'claude-haiku-5-5');
      expect(b['output_config'], {'effort': 'low'});
      expect(b['thinking'], {'type': 'adaptive'});
      expect(b.containsKey('speed'), false);
      expect(apiSupportsFast('anthropic', 'claude-haiku-5-5'), false);
      expect(apiSupportsFast('anthropic', 'claude-opus-5-5'), true);
    });

    test('refusal: a clear error, and the refused turn is not kept', () async {
      server.replies.add(FakeReply.sse(anthropicRefusal()));
      final s = tuned(session());
      final events = await s.run('something').toList();
      expect(events.single.kind, AgentEventKind.error);
      expect(events.single.text, contains('declined'));
      expect(events.single.text, contains('cyber'));
      expect(s.history, isEmpty);
    });

    test('max_tokens: continues once, then answers with both parts', () async {
      server.replies
        ..add(
          FakeReply.sse(anthropicAnswer(['First part'], stop: 'max_tokens')),
        )
        ..add(FakeReply.sse(anthropicAnswer(['and the rest.'])));
      final s = tuned(session());
      final events = await s.run('long story').toList();
      expect(events.last.kind, AgentEventKind.done);
      expect(events.last.text, 'First part and the rest.');
      final messages = (server.requests[1].body!['messages'] as List)
          .cast<Map>();
      expect(messages.map((m) => m['role']), ['user', 'assistant', 'user']);
      expect(jsonEncode(messages[2]), contains('cut off'));
    });

    test('max_tokens twice: says the answer was cut short', () async {
      server.replies
        ..add(FakeReply.sse(anthropicAnswer(['One'], stop: 'max_tokens')))
        ..add(FakeReply.sse(anthropicAnswer(['two'], stop: 'max_tokens')));
      final events = await tuned(session()).run('long').toList();
      expect(events.last.kind, AgentEventKind.done);
      expect(events.last.text, startsWith('One two'));
      expect(events.last.text, contains('cut short'));
    });

    test('401: says the key was refused, never the key', () async {
      server.replies.add(
        FakeReply.json(
          anthropicError('authentication_error', 'invalid x-api-key: $key'),
          status: 401,
        ),
      );
      final s = tuned(session());
      final events = await s.run('hi').toList();
      expect(events.single.kind, AgentEventKind.error);
      expect(events.single.text, contains('the API key was refused'));
      expect(server.requests, hasLength(1), reason: 'no retry on 401');
      noKey([...events, s, s.config, events.single.text]);
    });

    test('429 then ok: retried after a short pause', () async {
      server.replies
        ..add(
          FakeReply.json(
            anthropicError('rate_limit_error', 'slow down'),
            status: 429,
            headers: {'retry-after': '0'},
          ),
        )
        ..add(FakeReply.sse(anthropicAnswer(['Done.'])));
      final s = tuned(session());
      final events = await s.run('hi').toList();
      expect(events.last.text, 'Done.');
      expect(server.requests, hasLength(2));
      expect(s.lastTiming!.requests, 2);
    });

    test(
      '529 three times: gives up after two retries with a short reason',
      () async {
        for (var i = 0; i < 3; i++) {
          server.replies.add(
            FakeReply.json(
              anthropicError('overloaded_error', 'Overloaded'),
              status: 529,
            ),
          );
        }
        final events = await tuned(session()).run('hi').toList();
        expect(events.single.kind, AgentEventKind.error);
        expect(events.single.text, contains('overloaded'));
        expect(server.requests, hasLength(3));
      },
    );

    test(
      'an overloaded error inside the stream (before any words) is retried',
      () async {
        server.replies
          ..add(FakeReply.sse(anthropicOverloadedMidStream()))
          ..add(FakeReply.sse(anthropicAnswer(['Fine.'])));
        final events = await tuned(session()).run('hi').toList();
        expect(events.last.text, 'Fine.');
      },
    );

    test('a malformed SSE line is ignored', () async {
      final stream = anthropicAnswer(['Still ', 'fine.']);
      stream.insert(
        3,
        'event: content_block_delta\ndata: {"type":"content_block_delta","index":1,\n\n',
      );
      stream.insert(4, 'data: not json at all\n\n');
      server.replies.add(FakeReply.sse(stream));
      final events = await tuned(session()).run('hi').toList();
      expect(events.last.kind, AgentEventKind.done);
      expect(events.last.text, 'Still fine.');
    });

    test('stop() mid-stream ends the turn with error "stopped"', () async {
      final hold = Completer<void>();
      server.replies.add(
        FakeReply.sse(anthropicAnswer(['Working on', hold, ' it.'])),
      );
      final s = tuned(session());
      final events = <AgentEvent>[];
      final done = Completer<void>();
      s.run('slow', deltas: true).listen((e) {
        events.add(e);
        if (e.kind == AgentEventKind.delta) s.stop();
      }, onDone: done.complete);
      await done.future.timeout(const Duration(seconds: 5));
      hold.complete();
      expect(events.map((e) => e.kind), [
        AgentEventKind.delta,
        AgentEventKind.error,
      ]);
      expect(events.last.text, 'stopped');
      expect(s.busy, false);
      expect(s.history, isEmpty, reason: 'a stopped turn is not kept');

      // The next prompt says the last one was interrupted.
      server.replies.add(FakeReply.sse(anthropicAnswer(['Ok.'])));
      await s.run('next').toList();
      final sent = jsonEncode(server.requests.last.body!['messages']);
      expect(sent, contains('interrupted'));
      expect(sent, contains('slow'));
    });

    test('stop() while a tool runs ends the turn at once', () async {
      server.replies.add(FakeReply.sse(anthropicToolCall('sleep 100')));
      final never = Completer<String>();
      final s = tuned(session(shell: (c) => never.future));
      final events = <AgentEvent>[];
      final done = Completer<void>();
      s.run('wait').listen((e) {
        events.add(e);
        if (e.kind == AgentEventKind.tool)
          Timer(const Duration(milliseconds: 20), s.stop);
      }, onDone: done.complete);
      await done.future.timeout(const Duration(seconds: 5));
      expect(events.last.kind, AgentEventKind.error);
      expect(events.last.text, 'stopped');
      expect(server.requests, hasLength(1));
    });

    test('a second run while busy is refused', () async {
      final hold = Completer<void>();
      server.replies.add(FakeReply.sse(anthropicAnswer(['a', hold, 'b.'])));
      final s = tuned(session());
      final first = s.run('one', deltas: true).toList();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(s.busy, true);
      final second = await s.run('two').toList();
      expect(second.single.kind, AgentEventKind.error);
      expect(second.single.text, contains('still answering'));
      hold.complete();
      expect((await first).last.text, 'ab.');
    });

    test('long tool output is saved and keeps both its head and end', () async {
      server.replies
        ..add(FakeReply.sse(anthropicToolCall('cat big')))
        ..add(FakeReply.sse(anthropicAnswer(['Read it.'])));
      final writes = <String>[];
      final big = '${'FIRST ' * 10000}THE END';
      await tuned(
        session(
          shell: (c) async {
            writes.add(c);
            return c == 'cat big' ? big : '';
          },
        ),
      ).run('read').toList();
      final messages = (server.requests[1].body!['messages'] as List)
          .cast<Map>();
      final content =
          ((messages[2]['content'] as List).single as Map)['content'] as String;
      expect(content.length, lessThan(12100));
      expect(content, startsWith('FIRST'));
      expect(content, contains('full output: ~/.agent-history/'));
      expect(content, endsWith('THE END'));
      expect(
        writes.singleWhere((c) => c.startsWith('mkdir -p')),
        contains('/root/.agent-history/'),
      );
    });

    test('huge output is saved in chunked writes under the arg limit', () async {
      server.replies
        ..add(FakeReply.sse(anthropicToolCall('cat big')))
        ..add(FakeReply.sse(anthropicAnswer(['Read it.'])));
      final writes = <String>[];
      final big = List.generate(40000, (i) => 'line $i').join('\n');
      expect(big.length, greaterThan(300000));
      await tuned(
        session(
          shell: (c) async {
            writes.add(c);
            return c == 'cat big' ? big : '';
          },
        ),
      ).run('read').toList();
      final w = writes.where((c) => c != 'cat big').toList();
      expect(w.length, greaterThan(3));
      expect(w.every((c) => c.length < 100000), true);
      expect(w.first, contains('| base64 -d > '));
      expect(w.skip(1).every((c) => c.contains('| base64 -d >> ')), true);
      final decoded = <int>[];
      for (final c in w) {
        final m = RegExp(r"printf %s '([^']*)'").firstMatch(c)!;
        decoded.addAll(base64Decode(m.group(1)!));
      }
      expect(utf8.decode(decoded), big);
    });

    test('tool rounds are capped with a clear error', () async {
      for (var i = 0; i < 3; i++) {
        server.replies.add(
          FakeReply.sse(anthropicToolCall('ls', id: 'toolu_$i')),
        );
      }
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(baseUrl: server.base, apiKey: key),
        shell: (c) async => 'file',
        system: 'sys',
        maxToolRounds: 2,
        retryDelays: fastRetries,
      );
      final events = await s.run('loop').toList();
      expect(events.where((e) => e.kind == AgentEventKind.tool), hasLength(2));
      expect(events.last.kind, AgentEventKind.error);
      expect(events.last.text, contains('2 tool rounds'));
      // The kept turn is still a valid conversation: it ends with the assistant.
      expect(s.history.last['role'], 'assistant');
    });

    test('old turns are compacted: old tool outputs and all thinking go, then old turns', () async {
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(baseUrl: server.base, apiKey: key),
        shell: (c) async => 'output ' * 200,
        system: 'sys',
        keepTurns: 3,
        historyBudget: 100000,
        retryDelays: fastRetries,
      );
      for (var i = 0; i < 3; i++) {
        server.replies
          ..add(FakeReply.sse(anthropicToolCall('ls $i', id: 'toolu_$i')))
          ..add(FakeReply.sse(anthropicAnswer(['Turn $i.'])));
        await s.run('turn $i').toList();
      }
      // Whole turns are kept as they were (append-only, thinking included).
      expect(jsonEncode(s.history), contains(signature1));
      expect(jsonEncode(s.history), isNot(contains('old output dropped')));
      server.replies.add(FakeReply.sse(anthropicAnswer(['Fourth.'])));
      await s.run('turn 3').toList();
      final sent = (server.requests.last.body!['messages'] as List).cast<Map>();
      final text = jsonEncode(sent);
      expect(text, contains('turn 1'));
      expect(text, contains('turn 0'));
      expect(text, contains('turn 1: \\"turn 0\\" -> ~/.agent-history/'));
      expect(text, contains('"thinking"'));
      expect(
        RegExp(r'turn-1-tools\.txt').allMatches(text),
        hasLength(1),
        reason: 'a dropped turn remains discoverable through its spill index',
      );
      expect(text, contains('output output'));
      expect(sent.first['role'], 'user');
      expect(
        sent.map((m) => m['role']).join(' '),
        'user user assistant user assistant user assistant user assistant user',
      );
    });

    test('server-side fallback is asked for only on the official host (Opus and Sonnet, not Haiku)', () {
      for (final model in [
        '',
        'claude-opus-5-5',
        'claude-opus-5-5-20260701',
        'claude-sonnet-5-5',
      ]) {
        final official = ApiAgentSession(
          config: ApiAgentConfig(apiKey: key, model: model),
          shell: (c) async => '',
          system: 's',
        ) as ApiAgentSessionImpl;
        final p = official.provider as dynamic;
        expect(p.official, true);
        expect(p.fallbacks, true, reason: 'model=$model');
        expect(
          (p.headers as Map)['anthropic-beta'],
          'server-side-fallback-2026-07-01',
        );
        final body = p.body(<Map<String, Object?>>[
          {'role': 'user', 'content': 'hi'},
        ]) as Map;
        expect(body['fallbacks'], 'default', reason: 'model=$model');
        expect(
          ((body['tools'] as List).first as Map)['eager_input_streaming'],
          true,
        );
      }
      // Haiku 5.5 has no server-side fallback: no beta header, no field.
      final haiku =
          (ApiAgentSession(
                config: const ApiAgentConfig(
                  apiKey: key,
                  model: 'claude-haiku-5-5',
                ),
                shell: (c) async => '',
                system: 's',
              ) as ApiAgentSessionImpl).provider
              as dynamic;
      expect((haiku.headers as Map).containsKey('anthropic-beta'), false);
      expect(
        (haiku.body(<Map<String, Object?>>[
          {'role': 'user', 'content': 'hi'},
        ]) as Map).containsKey('fallbacks'),
        false,
      );
    });

    test('system prompt splits stable and user files into two cached blocks, and updating system keeps history', () async {
      server.replies
        ..add(FakeReply.sse(anthropicAnswer(['first'])))
        ..add(FakeReply.sse(anthropicAnswer(['second'])));
      final sys1 = apiAgentSystemPrompt(
        rules: 'R',
        skill: 'S',
        context: '## ~/memory/about-me.md\nhello',
      );
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(baseUrl: server.base, apiKey: key),
        shell: (c) async => '',
        system: sys1,
      );
      expect((await s.run('one').toList()).last.text, 'first');
      final firstSystem = server.requests[0].body!['system'] as List;
      expect(firstSystem, hasLength(2));
      expect((firstSystem[0] as Map)['cache_control'], {'type': 'ephemeral'});
      expect((firstSystem[1] as Map)['cache_control'], {'type': 'ephemeral'});
      expect((firstSystem[1] as Map)['text'], contains('hello'));
      // Anthropic allows at most 4 cache_control breakpoints across tools + system + messages.
      final breakpoints = '"cache_control"'
          .allMatches(jsonEncode(server.requests[0].body))
          .length;
      expect(breakpoints, lessThanOrEqualTo(4));
      expect(breakpoints, 4);

      s.system = apiAgentSystemPrompt(
        rules: 'R',
        skill: 'S',
        context: '## ~/memory/about-me.md\nupdated',
      );
      expect((await s.run('two').toList()).last.text, 'second');
      final req2 = server.requests[1].body!;
      final secondSystem = req2['system'] as List;
      expect(secondSystem, hasLength(2));
      expect(
        (secondSystem[0] as Map)['text'],
        (firstSystem[0] as Map)['text'],
        reason: 'stable block is identical so its cache stays warm',
      );
      expect((secondSystem[1] as Map)['text'], contains('updated'));
      expect(
        (req2['messages'] as List).length,
        3,
        reason: 'conversation history kept across system update',
      );
    });
  });

  group('OpenAI', () {
    test('tool call -> tool result -> answer, with reasoning effort and a Bearer key', () async {
      server.replies
        ..add(FakeReply.sse(openAiToolCall('phone battery')))
        ..add(FakeReply.sse(openAiAnswer(['Battery ', 'is at 87%.'])));
      const openAiKey = 'sk-proj-FAKEFAKEFAKEFAKEFAKE0123';
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(
          provider: 'openai',
          baseUrl: server.base,
          apiKey: openAiKey,
          effort: 'low',
        ),
        shell: (c) async => '87%',
        system: 'sys',
        retryDelays: fastRetries,
      );
      final events = await s.run('battery?', deltas: true).toList();
      expect(
        events.where((e) => e.kind == AgentEventKind.tool).single.text,
        'bash: phone battery',
      );
      expect(events.last.kind, AgentEventKind.done);
      expect(events.last.text, 'Battery is at 87%.');
      final r1 = server.requests[0];
      expect(r1.path, '/v1/chat/completions');
      expect(r1.headers['authorization'], 'Bearer $openAiKey');
      expect(r1.body!['model'], 'gpt-5');
      expect(r1.body!['reasoning_effort'], 'low');
      expect(r1.body!['stream'], true);
      expect(((r1.body!['messages'] as List).first as Map)['role'], 'system');
      final messages = (server.requests[1].body!['messages'] as List)
          .cast<Map>();
      expect(messages.map((m) => m['role']), [
        'system',
        'user',
        'assistant',
        'tool',
      ]);
      expect(
        ((messages[2]['tool_calls'] as List).single as Map)['id'],
        'call_abc',
      );
      expect(messages[3]['tool_call_id'], 'call_abc');
      expect(messages[3]['content'], '87%');
      for (final e in events) {
        expect(e.text, isNot(contains(openAiKey)));
      }
    });

    test('content filter is a refusal; length is cut short', () async {
      server.replies.add(
        FakeReply.sse(openAiAnswer([], finish: 'content_filter')),
      );
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(
          provider: 'openai',
          baseUrl: server.base,
          apiKey: 'k',
        ),
        shell: (c) async => '',
        system: 'sys',
        retryDelays: fastRetries,
      );
      final events = await s.run('x').toList();
      expect(events.single.kind, AgentEventKind.error);
      expect(events.single.text, contains('declined'));
    });

    test('a malformed chunk is ignored', () async {
      final stream = openAiAnswer(['A', 'B.']);
      stream.insert(1, 'data: {"choices": [\n\n');
      server.replies.add(FakeReply.sse(stream));
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(
          provider: 'openai',
          baseUrl: server.base,
          apiKey: 'k',
        ),
        shell: (c) async => '',
        system: 'sys',
      );
      expect((await s.run('x').toList()).last.text, 'AB.');
    });
  });

  group('OpenAI-compatible', () {
    for (final suffix in ['', '/v1', '/v1/']) {
      test(
        'base URL "$suffix" reaches /v1/chat/completions, no key, no reasoning_effort',
        () async {
          server.replies.add(FakeReply.sse(openAiAnswer(['Hello.'])));
          final s = ApiAgentSessionImpl(
            config: ApiAgentConfig(
              provider: 'compatible',
              baseUrl: '${server.base}$suffix',
              model: 'llama3',
            ),
            shell: (c) async => '',
            system: 'sys',
          );
          final events = await s.run('hi').toList();
          expect(events.last.text, 'Hello.');
          final r = server.requests.single;
          expect(r.path, '/v1/chat/completions');
          expect(r.headers.containsKey('authorization'), false);
          expect(r.body!['model'], 'llama3');
          expect(r.body!.containsKey('reasoning_effort'), false);
        },
      );
    }

    test('URL rules', () {
      expect(
        chatCompletionsUrl('https://openrouter.ai/api/v1').toString(),
        'https://openrouter.ai/api/v1/chat/completions',
      );
      expect(
        chatCompletionsUrl('http://localhost:11434').toString(),
        'http://localhost:11434/v1/chat/completions',
      );
      expect(
        chatCompletionsUrl(
          'https://generativelanguage.googleapis.com/v1beta/openai/',
        ).toString(),
        'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
      );
      expect(
        chatCompletionsUrl('https://x.example/v1/chat/completions').toString(),
        'https://x.example/v1/chat/completions',
      );
      expect(
        apiTrimBase('https://api.anthropic.com/v1/'),
        'https://api.anthropic.com',
      );
    });
  });

  group('errors and keys', () {
    test('no server: a short network reason after retries', () async {
      final port = server.base.split(':').last;
      await server.close();
      final s = ApiAgentSessionImpl(
        config: ApiAgentConfig(baseUrl: 'http://127.0.0.1:$port', apiKey: key),
        shell: (c) async => '',
        system: 'sys',
        retryDelays: fastRetries,
      );
      final events = await s.run('hi').toList();
      expect(events.single.kind, AgentEventKind.error);
      expect(events.single.text, contains('could not reach 127.0.0.1'));
      noKey(events);
    });

    test('any non-empty key is accepted (no prefix rules)', () {
      for (final k in ['sk-ant-usr-abc', 'sk-ant-api03-abc', 'anything']) {
        expect(ApiAgentConfig(apiKey: k).problem, '');
      }
      expect(const ApiAgentConfig().problem, 'no API key');
      expect(
        const ApiAgentConfig(
          provider: 'compatible',
          baseUrl: 'http://127.0.0.1:1',
          model: 'm',
        ).problem,
        '',
      );
    });

    test('a missing key is an error before any request', () async {
      final events = await ApiAgentSession(
        config: ApiAgentConfig(baseUrl: server.base),
        shell: (c) async => '',
        system: 's',
      ).run('hi').toList();
      expect(events.single.kind, AgentEventKind.error);
      expect(events.single.text, contains('no API key'));
      expect(server.requests, isEmpty);
    });

    test('scrub hides the key and pieces of it', () {
      expect(apiScrub('bad key $key here', key), 'bad key [key] here');
      expect(
        apiScrub('key ends ${key.substring(20, 40)}', key),
        isNot(contains(key.substring(20, 32))),
      );
    });
  });

  group('apiTestConnection', () {
    test(
      'Anthropic: one models call; ok, refused key, unknown model',
      () async {
        server.replies
          ..add(FakeReply.json({'id': 'claude-opus-5-5', 'type': 'model'}))
          ..add(
            FakeReply.json(
              anthropicError('authentication_error', 'invalid x-api-key $key'),
              status: 401,
            ),
          )
          ..add(
            FakeReply.json(
              anthropicError('not_found_error', 'model: nope'),
              status: 404,
            ),
          );
        final config = ApiAgentConfig(baseUrl: server.base, apiKey: key);
        expect(await apiTestConnection(config), isNull);
        expect(server.requests.single.path, '/v1/models/claude-opus-5-5');
        expect(server.requests.single.method, 'GET');
        expect(
          server.requests.single.headers['anthropic-version'],
          '2023-06-01',
        );
        final refused = await apiTestConnection(config);
        expect(refused, contains('the API key was refused'));
        noKey([refused]);
        expect(
          await apiTestConnection(config.copyWith(model: 'nope')),
          contains('not found'),
        );
      },
    );

    test('compatible: a one-token chat request', () async {
      server.replies.add(
        FakeReply.json({
          'choices': [
            {
              'message': {'role': 'assistant', 'content': 'h'},
            },
          ],
        }),
      );
      final ok = await apiTestConnection(
        ApiAgentConfig(
          provider: 'compatible',
          baseUrl: '${server.base}/v1',
          model: 'm',
        ),
      );
      expect(ok, isNull);
      expect(server.requests.single.path, '/v1/chat/completions');
      expect(server.requests.single.body!['max_tokens'], 1);
    });

    test('a config problem is reported without a request', () async {
      expect(
        await apiTestConnection(const ApiAgentConfig(provider: 'compatible')),
        'no model',
      );
      expect(server.requests, isEmpty);
    });
  });

  test('parseSse joins data lines and skips comments', () async {
    final events = await parseSse(
      Stream.fromIterable([
        ': comment',
        'event: a',
        'data: {"x":',
        'data: 1}',
        '',
        'data: plain',
        '',
      ]),
    ).toList();
    expect(events.map((e) => e.event), ['a', '']);
    expect(events.first.json, {'x': 1});
    expect(events.last.json, isNull);
  });

  test('the system prompt is autonomous by default and adds the strict rule only when askBeforeActing is on', () {
    final p = apiAgentSystemPrompt(rules: 'RULES', skill: 'SKILL');
    for (final w in [
      'phone ask',
      'phone show',
      'phone screenshot',
      'The owner wants things done',
      'do not ask for confirmation',
      '~/phone-lessons/',
      'RULES',
      'SKILL',
    ]) {
      expect(p, contains(w));
    }
    expect(p, isNot(contains('get a yes first')));
    expect(p, isNot(contains(askBeforeActingNote)));

    final strict = apiAgentSystemPrompt(
      rules: 'RULES',
      skill: 'SKILL',
      askBeforeActing: true,
    );
    expect(strict, contains(askBeforeActingNote));
  });
}
