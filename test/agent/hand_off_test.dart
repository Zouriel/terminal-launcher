import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/hand_off.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';

import 'home_agent_api_test.dart' show ApiTestPlatform;

/// Fast versions of the real limits, in the same proportions.
const _limits = HandOffLimits(
  work: Duration(milliseconds: 200),
  silence: Duration(milliseconds: 480),
  speaking: Duration(milliseconds: 60),
  check: Duration(milliseconds: 10),
);

const _tool = AgentEvent(AgentEventKind.tool, 'bash: make');
AgentEvent _text(String t) => AgentEvent(AgentEventKind.text, t);
AgentEvent _done(String t) => AgentEvent(AgentEventKind.done, t);
Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// An API agent whose turns the test feeds.
class _Session implements ApiAgentSession {
  _Session(this.config, this.system);
  @override
  final ApiAgentConfig config;
  @override
  String system;
  final prompts = <String>[];
  StreamController<AgentEvent>? turn;
  var resets = 0;
  @override
  bool get busy => turn != null;
  @override
  Stream<AgentEvent> run(
    String prompt, {
    bool deltas = false,
    List<String> images = const [],
  }) {
    prompts.add(prompt);
    return (turn = StreamController<AgentEvent>()).stream;
  }

  void say(AgentEvent e) => turn!.add(e);
  void end(AgentEvent e) {
    final t = turn!;
    turn = null;
    t.add(e);
    unawaited(t.close());
  }

  @override
  void stop() {
    if (turn != null) end(const AgentEvent(AgentEventKind.error, 'stopped'));
  }

  @override
  void reset() => resets++;
}

void main() {
  test('the real limits: five seconds of work', () {
    expect(const HandOffLimits().work, const Duration(seconds: 5));
    // Before the voice server's own "still working on it" at 15 s.
    expect(const HandOffLimits().silence, lessThan(const Duration(seconds: 15)));
  });

  group('handOffWhenLong', () {
    late StreamController<AgentEvent> turn;
    late List<AgentEvent> seen;
    HelperResult? result;
    var handed = 0;
    var ended = false;
    StreamSubscription<AgentEvent> listen({bool deltas = false, bool may = true}) {
      turn = StreamController();
      seen = [];
      result = null;
      handed = 0;
      ended = false;
      return handOffWhenLong(
        turn.stream,
        deltas: deltas,
        limits: _limits,
        may: () => may,
        onHandOff: (r) {
          handed++;
          r.then((v) => result = v);
          return 'over';
        },
      ).listen(seen.add, onDone: () => ended = true);
    }

    test('a quick turn passes through untouched', () async {
      listen();
      turn.add(_tool);
      turn.add(_done('ok'));
      unawaited(turn.close());
      await _wait(300);
      expect([for (final e in seen) e.text], ['bash: make', 'ok']);
      expect((handed, ended), (0, true));
    });

    test('work past the limit: the listener is done, the turn goes on to its answer', () async {
      listen();
      turn.add(_tool);
      await _wait(320);
      expect((handed, ended), (1, true));
      expect(seen.last.kind, AgentEventKind.done);
      expect(seen.last.text, 'over');
      expect(result, isNull);
      turn.add(_text('Built.'));
      turn.add(_done('Built, 3 warnings.'));
      unawaited(turn.close());
      await _wait(20);
      expect(result, (text: 'Built, 3 warnings.', error: null));
      expect(seen, hasLength(2), reason: 'nothing more reaches the listener');
    });

    test('silence without any tool is long too, a little later', () async {
      listen();
      await _wait(300);
      expect(handed, 0);
      await _wait(300);
      expect(handed, 1);
      await turn.close();
    });

    test('an answer being given is not cut off', () async {
      listen(deltas: true);
      turn.add(_tool);
      for (var i = 0; i < 20; i++) {
        turn.add(const AgentEvent(AgentEventKind.delta, 'word '));
        await _wait(20);
      }
      expect(handed, 0);
      turn.add(_done(''));
      await turn.close();
      await _wait(10);
      expect(ended, isTrue);
    });

    test('a question to the owner waits for them; not allowed: stays a turn', () async {
      listen();
      turn.add(const AgentEvent(AgentEventKind.tool, 'bash: phone ask "Which one?" --options "A,B"'));
      await _wait(320);
      expect(handed, 0);
      turn.add(_tool);
      await _wait(50);
      expect(handed, 1);
      await turn.close();
      listen(may: false);
      turn.add(_tool);
      await _wait(320);
      expect(handed, 0);
      await turn.close();
    });

    test('a listener that leaves ends the turn', () async {
      final sub = listen();
      turn.add(_tool);
      await _wait(10);
      await sub.cancel();
      expect(turn.hasListener, isFalse);
      await _wait(300);
      expect(handed, 0);
    });
  });

  group('home agent', () {
    late HomeAgent agent;
    late List<LogLine> log;
    late List<_Session> sessions;
    late Directory root, data;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('ho-root');
      data = Directory.systemTemp.createTempSync('ho-data');
      final p = ApiTestPlatform(root.path, data.path);
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      await shell.updateSettings(
        shell.settings.copyWith(
          agentBackend: 'api',
          apiProfiles: const [
            ApiProfile(id: 'claude', name: 'Claude', keyName: 'anthropic'),
          ],
          apiActiveProfile: 'claude',
        ),
      );
      log = [];
      sessions = [];
      agent = HomeAgent(
        platform: p,
        shell: shell,
        log: log.addAll,
        openTab: (_) async {},
        submit: (_) async => null,
        handOff: _limits,
        apiSessionFactory:
            ({
              required config,
              required shell,
              required system,
              imageReader,
            }) {
              final s = _Session(config, system);
              sessions.add(s);
              return s;
            },
      );
      await agent.init();
    });
    tearDown(() {
      agent.dispose();
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });

    Future<String?> ask(String text) =>
        agent.handle(AgentRequest(AgentRequestKind.prompt, text));
    Iterable<String> texts() => log.map((l) => l.text);

    test('a long task frees the agent; the next request is answered; then the result comes', () async {
      final first = ask('build the app');
      await _wait(20);
      sessions.single.say(_tool);
      expect(await first, HomeAgent.handedOver);
      expect((agent.busy, agent.helpers), (false, 1));
      expect(agent.activity.value.title, HomeAgent.handedOverTitle);

      final second = ask('what day is it');
      await _wait(20);
      expect(sessions, hasLength(2), reason: 'a conversation of its own');
      final prompt = sessions[1].prompts.single;
      expect(prompt, contains('User: build the app'));
      expect(prompt, contains('"build the app"'), reason: 'told who is at work');
      expect(prompt, endsWith('what day is it'));

      // The helper ends while the second is being answered: told after it.
      sessions[0].end(_done('Built, 3 warnings.'));
      await _wait(50);
      expect(texts(), isNot(contains('Built, 3 warnings.')));
      sessions[1].end(_done('Thursday.'));
      expect(await second, 'Thursday.');
      await _wait(400);
      expect(
        texts(),
        containsAllInOrder(['Thursday.', 'helper: build the app', 'Built, 3 warnings.']),
      );
      expect(agent.helpers, 0);
      expect(agent.activity.value.state, ActivityState.done);
      expect(agent.activity.value.title, isNot(HomeAgent.handedOverTitle));

      // Back on the first conversation, which hears what it missed.
      final third = ask('fix the warnings');
      await _wait(20);
      expect(sessions, hasLength(2));
      expect(sessions[0].prompts.last, contains('User: what day is it\nYou: Thursday.'));
      expect(sessions[0].prompts.last, isNot(contains('A helper finished')));
      sessions[0].end(_done('Fixed.'));
      expect(await third, 'Fixed.');
      expect(sessions[0].prompts.last, endsWith('fix the warnings'));
    });

    test('two long tasks: both report, the side one\'s result reaches the main conversation', () async {
      final a = ask('task one');
      await _wait(20);
      sessions[0].say(_tool);
      await a;
      final b = ask('task two');
      await _wait(20);
      sessions[1].say(_tool);
      expect(await b, HomeAgent.handedOver);
      expect(agent.helpers, 2);
      sessions[1].end(_done('two is done'));
      await _wait(350);
      expect(texts(), contains('two is done'));
      sessions[0].end(_done('one is done'));
      await _wait(350);
      expect(texts(), contains('one is done'));
      unawaited(ask('and?'));
      await _wait(20);
      expect(sessions[0].prompts.last, contains('A helper finished "task two". Its answer: two is done'));
      sessions[0].end(_done('ok'));
      await _wait(20);
    });

    test('agent stop ends helpers, which then say nothing; a failure is reported', () async {
      final a = ask('task one');
      await _wait(20);
      sessions[0].say(_tool);
      await a;
      await agent.handle(const AgentRequest(AgentRequestKind.stop, ''));
      await _wait(50);
      expect(agent.helpers, 0);
      expect(texts(), contains('stopped: task one'));
      expect(texts().where((t) => t.startsWith('helper:')), isEmpty);

      final b = ask('task two');
      await _wait(20);
      expect(sessions, hasLength(1), reason: 'back on its conversation');
      sessions[0].say(_tool);
      await b;
      sessions[0].end(const AgentEvent(AgentEventKind.error, 'no credit left'));
      await _wait(350);
      expect(texts(), containsAllInOrder(['helper: task two', 'api: no credit left']));
      expect(agent.activity.value.state, ActivityState.failed);
    });

    test('a new conversation while a helper works stays the user\'s', () async {
      final a = ask('task one');
      await _wait(20);
      sessions[0].say(_tool);
      await a;
      await agent.handle(const AgentRequest(AgentRequestKind.reset, ''));
      sessions[0].end(_done('one is done'));
      await _wait(350);
      expect(texts(), contains('one is done'));
      unawaited(ask('hello'));
      await _wait(20);
      expect(sessions[0].prompts, hasLength(1));
      expect(sessions.last.prompts.last, contains('A helper finished "task one"'));
      sessions.last.end(_done('hi'));
      await _wait(20);
    });
  });
}
