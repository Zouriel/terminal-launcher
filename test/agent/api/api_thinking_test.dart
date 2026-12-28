import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/api/api_providers.dart';
import 'package:terminal_launcher/agent/api/api_thinking.dart';
import 'package:terminal_launcher/core/contracts.dart';

import 'fake_api_server.dart';

const openRouter = 'https://openrouter.ai/api/v1';
const deepSeek = 'https://api.deepseek.com';

ApiAgentConfig config(String base, String thinking, {String effort = 'low'}) =>
    ApiAgentConfig(
      provider: 'compatible',
      baseUrl: base,
      model: 'm',
      thinking: thinking,
      effort: effort,
    );

Map<String, Object?> body(ApiAgentConfig c) =>
    ChatCompletionsProvider(c, 'sys').body(const []);

/// The provider for a real address, sending to the fake server.
class _Routed extends ChatCompletionsProvider {
  _Routed(ApiAgentConfig c, this.to) : super(c, 'sys');
  final String to;
  @override
  Uri get url => Uri.parse('$to/v1/chat/completions');
}

String delta(Map<String, Object?> d, {String? finish}) => chunk({
  'choices': [
    {'index': 0, 'delta': d, 'finish_reason': finish},
  ],
});

/// Thinking in every shape the endpoints stream it, content null or empty.
List<Object> thinkingDeltas() => [
  delta({'role': 'assistant', 'content': '', 'reasoning': 'SECRET one '}),
  delta({
    'content': '',
    'reasoning': 'SECRET two',
    'reasoning_details': [
      {'type': 'reasoning.text', 'text': 'SECRET two', 'index': 0},
    ],
  }),
  delta({'content': null, 'reasoning_content': 'SECRET '}),
  delta({'content': null, 'reasoning_content': 'three'}),
];

void main() {
  group('endpoint', () {
    test('by host only', () {
      for (final (url, want) in [
        (openRouter, ApiThinkingEndpoint.openRouter),
        ('https://OpenRouter.ai/api/v1/', ApiThinkingEndpoint.openRouter),
        ('http://openrouter.ai:8124/api/v1', ApiThinkingEndpoint.openRouter),
        (deepSeek, ApiThinkingEndpoint.deepSeek),
        ('https://api.deepseek.com/v1', ApiThinkingEndpoint.deepSeek),
        ('https://notopenrouter.ai/v1', ApiThinkingEndpoint.other),
        ('https://openrouter.ai.example/v1', ApiThinkingEndpoint.other),
        ('http://pc:8080/openrouter.ai/v1', ApiThinkingEndpoint.other),
        ('', ApiThinkingEndpoint.other),
      ]) {
        expect(apiThinkingEndpoint(url), want, reason: url);
      }
    });
  });

  group('request body', () {
    const keys = ['reasoning', 'thinking', 'reasoning_effort'];
    void nothing(Map<String, Object?> b) {
      for (final k in keys) {
        expect(b.containsKey(k), false, reason: k);
      }
    }

    test('default sends nothing anywhere', () {
      for (final base in [openRouter, deepSeek, 'http://pc:8080/v1']) {
        nothing(body(config(base, 'default')));
      }
    });

    test('OpenRouter off and on (with the effort)', () {
      expect(body(config(openRouter, 'off'))['reasoning'], {'enabled': false});
      expect(body(config(openRouter, 'on', effort: 'high'))['reasoning'], {
        'enabled': true,
        'effort': 'high',
      });
      expect(body(config(openRouter, 'on', effort: ''))['reasoning'], {
        'enabled': true,
      });
    });

    test('DeepSeek off; on is its default', () {
      final off = body(config(deepSeek, 'off'));
      expect(off['thinking'], {'type': 'disabled'});
      expect(off.containsKey('reasoning'), false);
      nothing(body(config(deepSeek, 'on')));
    });

    test('an unknown endpoint gets nothing', () {
      nothing(body(config('http://pc:8080/v1', 'off')));
      nothing(body(config('http://pc:8080/v1', 'on')));
    });

    test('OpenAI keeps reasoning_effort and ignores the setting', () {
      final b = body(
        const ApiAgentConfig(provider: 'openai', apiKey: 'k', thinking: 'off'),
      );
      expect(b['reasoning_effort'], 'low');
      expect(b.containsKey('reasoning'), false);
      expect(b.containsKey('thinking'), false);
    });
  });

  group('profile', () {
    const old = {
      'id': 'a',
      'name': 'Router',
      'provider': 'compatible',
      'baseUrl': openRouter,
      'model': 'm',
      'effort': 'low',
      'fast': false,
      'keyName': 'compatible',
    };

    test('an old one is default; a saved one round-trips; junk is default', () {
      final p = ApiProfile.fromJson(old)!;
      expect(p.thinking, 'default');
      final off = p.copyWith(thinking: 'off');
      expect(off, isNot(p));
      expect(ApiProfile.fromJson(off.toJson()), off);
      expect(ApiProfile.fromJson({...old, 'thinking': 7})!.thinking, 'default');
      expect(apiConfigForProfile(off, '').thinking, 'off');
    });

    test('through the whole settings file', () {
      final s = Settings.fromJson({
        'apiProfiles': [old],
        'apiActiveProfile': 'a',
      });
      expect(s.activeApiProfile!.thinking, 'default');
      final saved = s.copyWith(
        apiProfiles: [s.activeApiProfile!.copyWith(thinking: 'off')],
      );
      expect(
        Settings.fromJson(saved.toJson()).activeApiProfile!.thinking,
        'off',
      );
    });
  });

  group('replies', () {
    late FakeApiServer server;
    setUp(() async => server = await FakeApiServer.start());
    tearDown(() => server.close());

    ApiAgentSessionImpl session(ApiAgentConfig c) => ApiAgentSessionImpl(
      config: c,
      shell: (_) async => 'ok',
      system: 'sys',
      provider: _Routed(c, server.base),
      retryDelays: const [Duration(milliseconds: 1)],
    );

    List<Map> sent(int i) =>
        (server.requests[i].body!['messages'] as List).cast<Map>();

    test('thinking never reaches an event, at any endpoint', () async {
      for (final base in [openRouter, deepSeek, 'http://pc:8080/v1']) {
        server.replies.add(
          FakeReply.sse([...thinkingDeltas(), ...openAiAnswer(['The answer.'])]),
        );
        final events = await session(
          config(base, 'on'),
        ).run('hi', deltas: true).toList();
        expect(events.map((e) => e.text).join('|'), isNot(contains('SECRET')));
        expect(
          events
              .where((e) => e.kind == AgentEventKind.delta)
              .map((e) => e.text)
              .join(),
          'The answer.',
        );
        expect(events.last.kind, AgentEventKind.done);
        expect(events.last.text, 'The answer.');
      }
    });

    Future<void> toolTurnThenAnother(ApiAgentConfig c) async {
      server.replies
        ..add(FakeReply.sse([...thinkingDeltas(), ...openAiToolCall('ls')]))
        ..add(FakeReply.sse(openAiAnswer(['One.'])))
        ..add(FakeReply.sse(openAiAnswer(['Two.'])));
      final s = session(c);
      await s.run('first').toList();
      expect((await s.run('second').toList()).last.text, 'Two.');
      expect(server.requests, hasLength(3));
    }

    test('DeepSeek gets its reasoning_content back (it needs it with tools)', () async {
      await toolTurnThenAnother(config(deepSeek, 'default'));
      for (final i in [1, 2]) {
        final call = sent(i).firstWhere((m) => m.containsKey('tool_calls'));
        expect(call['reasoning_content'], 'SECRET three');
      }
    });

    test('nobody else gets any thinking back', () async {
      for (final c in [
        config(openRouter, 'on'),
        config('http://pc:8080/v1', 'default'),
        config(deepSeek, 'off'),
      ]) {
        server.requests.clear();
        await toolTurnThenAnother(c);
        for (final i in [1, 2]) {
          expect(sent(i).toString(), isNot(contains('SECRET')));
        }
      }
    });

    test('a model that must think: asked again with exclude, and remembered', () async {
      server.replies
        ..add(
          FakeReply.json({
            'error': {
              'code': 400,
              'message':
                  'Reasoning is mandatory for this endpoint and cannot be disabled.',
            },
          }, status: 400),
        )
        ..add(FakeReply.sse(openAiAnswer(['One.'])))
        ..add(FakeReply.sse(openAiAnswer(['Two.'])));
      final s = session(config(openRouter, 'off'));
      expect((await s.run('a').toList()).last.text, 'One.');
      expect((await s.run('b').toList()).last.text, 'Two.');
      expect(
        [for (final r in server.requests) r.body!['reasoning']],
        [
          {'enabled': false},
          {'exclude': true},
          {'exclude': true},
        ],
      );
    });

    test('another 400 is not asked again', () async {
      server.replies.add(
        FakeReply.json({
          'error': {'code': 400, 'message': 'm is not a valid model ID'},
        }, status: 400),
      );
      final events = await session(config(openRouter, 'off')).run('a').toList();
      expect(events.last.kind, AgentEventKind.error);
      expect(server.requests, hasLength(1));
    });
  });
}
