import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/api/api_http.dart';

import 'fake_api_server.dart';

/// Fixes from the independent review of round 6 (each failed before its fix).
const key = 'sk-ant-api03-FAKEkeyFAKEkeyFAKEkey0123456789-abcdef';
const fastRetries = [Duration(milliseconds: 10), Duration(milliseconds: 20)];

void main() {
  late FakeApiServer server;
  setUp(() async => server = await FakeApiServer.start());
  tearDown(() => server.close());

  ApiAgentSessionImpl session({String apiKey = key, String model = '', bool fast = false, ApiShell? shell}) =>
      ApiAgentSessionImpl(
        config: ApiAgentConfig(baseUrl: server.base, apiKey: apiKey, model: model, fast: fast),
        shell: shell ?? (c) async => 'ran: $c',
        system: 'sys',
        retryDelays: fastRetries,
      );

  test('reset during a later turn does not leave the session stuck busy', () async {
    final s = session();
    server.replies.add(FakeReply.sse(anthropicAnswer(['First.'])));
    expect((await s.run('one').toList()).last.kind, AgentEventKind.done);
    final hold = Completer<void>();
    server.replies.add(FakeReply.sse(anthropicAnswer(['Slow', hold, ' answer.'])));
    final events = <AgentEvent>[];
    final done = Completer<void>();
    s.run('two', deltas: true).listen((e) {
      events.add(e);
      if (e.kind == AgentEventKind.delta) s.reset();
    }, onDone: done.complete);
    await done.future.timeout(const Duration(seconds: 5));
    hold.complete();
    expect(events.last.kind, AgentEventKind.error);
    expect(events.last.text, 'stopped');
    expect(s.busy, false);
    expect(s.history, isEmpty, reason: 'reset means a new conversation');
    server.replies.add(FakeReply.sse(anthropicAnswer(['Fresh.'])));
    final next = await s.run('three').toList();
    expect(next.last.kind, AgentEventKind.done);
    expect(next.last.text, 'Fresh.');
    final sent = jsonEncode(server.requests.last.body!['messages']);
    expect(sent, isNot(contains('one')));
    expect(sent, isNot(contains('interrupted')), reason: 'no note from the old conversation');
  });

  test('a prompt right after stop waits for the stopped turn instead of being refused', () async {
    final never = Completer<String>();
    final s = session(shell: (c) => never.future);
    server.replies.add(FakeReply.sse(anthropicToolCall('sleep 100')));
    final first = Completer<List<AgentEvent>>();
    final events = <AgentEvent>[];
    s.run('wait').listen(events.add, onDone: () => first.complete(events));
    while (!events.any((e) => e.kind == AgentEventKind.tool)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    s.stop();
    server.replies.add(FakeReply.sse(anthropicAnswer(['Ok.'])));
    final second = await s.run('next').toList();
    expect(second.last.kind, AgentEventKind.done, reason: '${second.last}');
    expect((await first.future).last.text, 'stopped');
  });

  test('a short key (a local server placeholder) does not wreck the answer', () async {
    server.replies.add(FakeReply.sse(anthropicAnswer(['Working on the fix.'])));
    final s = session(apiKey: 'x');
    final events = await s.run('go').toList();
    expect(events.last.text, 'Working on the fix.');
    expect(apiScrub('Working', 'k'), 'Working');
    expect(apiScrub('the key $key leaked', key), isNot(contains(key)));
  });

  test('fast mode only on Opus 5.5; a 400 about speed drops fast and retries', () async {
    expect(apiSupportsFast('anthropic', 'claude-opus-5-5'), true);
    expect(apiSupportsFast('anthropic', 'claude-opus-5'), false);
    expect(apiSupportsFast('anthropic', 'claude-opus-4-8'), false);
    expect(apiSupportsFast('anthropic', 'claude-haiku-5-5'), false);
    expect(apiSupportsFast('openai', 'claude-opus-5-5'), false);
    server.replies
      ..add(FakeReply.json(anthropicError('invalid_request_error', 'speed: fast mode is not available'), status: 400))
      ..add(FakeReply.sse(anthropicAnswer(['ok.'])));
    final s = session(model: 'claude-opus-5-5', fast: true);
    final events = await s.run('hi').toList();
    expect(events.last.text, 'ok.');
    expect(server.requests[0].body!['speed'], 'fast');
    expect(server.requests[1].body!.containsKey('speed'), false);
  });

  test('a tool call cut off at the length limit is not run; the model is told and goes on', () async {
    final ran = <String>[];
    server.replies
      ..add(FakeReply.sse(anthropicToolCall('rm -rf build', stop: 'max_tokens')))
      ..add(FakeReply.sse(anthropicAnswer(['Done.'])));
    final s = session(shell: (c) async {
      ran.add(c);
      return '';
    });
    final events = await s.run('clean').toList();
    expect(ran, isEmpty);
    expect(events.last.kind, AgentEventKind.done);
    final sent = jsonEncode(server.requests.last.body!['messages']);
    expect(sent, contains('tool_result'));
    expect(sent, contains('cut off by the length limit'));
  });
}
