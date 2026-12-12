import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';

import 'fake_process.dart';

AslCommand _command(List<String> argv) => AslCommand(
  executable: 'proot',
  arguments: ['tl-exec', ...argv],
  environment: const {},
  workingDirectory: '/arch',
);

void main() {
  test('home-bar context reminds agents to ask over other apps', () {
    expect(agentContext, contains('briefly in plain text'));
    expect(agentContext, contains('phone ask'));
    expect(agentContext, contains('question bubble = phone ask'));
    expect(agentContext, contains('phone screenshot <path>'));
    expect(agentContext, contains('fingerprint/PIN/login'));
    expect(agentContext.length, lessThan(500));
  });

  test('agy\'s answer pieces become one text, the whole answer, and done adds nothing new', () async {
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => ReplyingProcess(
        File('test/agent/fixtures/agy-long.jsonl').readAsLinesSync(),
      ),
    );
    final events = await runner.run(const AgyCli(), 'explain').toList();
    expect(events.map((e) => e.kind), [
      AgentEventKind.text,
      AgentEventKind.done,
    ]);
    expect(
      events.first.text,
      startsWith(
        'A launcher app is a software utility or home-screen interface that lets you',
      ),
    );
    expect(events.first.text, events.last.text);
  });

  test(
    'a turn streams the answer and keeps the conversation for the next one',
    () async {
      final argvs = <List<String>>[];
      final saved = <Map<String, String>>[];
      final runner = AgentRunner(
        exec: (argv) async {
          argvs.add(argv);
          return _command(argv);
        },
        start: (_) async => FakeProcess(
          stdoutLines: File('test/agent/fixtures/claude.jsonl')
              .readAsLinesSync(),
        ),
        onSessionsChanged: saved.add,
      );
      final first = await runner.run(const ClaudeCli(), 'hello').toList();
      expect(first.map((e) => e.kind), [
        AgentEventKind.tool,
        AgentEventKind.text,
        AgentEventKind.done,
      ]);
      // The launcher's safety reminder goes with every prompt.
      expect(argvs.single[2], startsWith(agentContext));
      expect(argvs.single[2], endsWith('hello'));
      expect(saved.last, {'claude': '00000000-0000-4000-8000-000000000001'});

      await runner.run(const ClaudeCli(), 'again').toList();
      expect(argvs.last[2], '$agentContext\n\nagain');
      expect(
        argvs.last,
        containsAllInOrder([
          '--resume',
          '00000000-0000-4000-8000-000000000001',
        ]),
      );

      runner.reset('claude');
      await runner.run(const ClaudeCli(), 'fresh').toList();
      expect(argvs.last, isNot(contains('--resume')));
    },
  );

  test('a process that dies without an answer reports why, once', () async {
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => FakeProcess(
        stderrLines: ['Error: not logged in. Run claude auth login'],
        exit: 1,
      ),
    );
    final events = await runner.run(const ClaudeCli(), 'hi').toList();
    expect(events.single.kind, AgentEventKind.error);
    expect(events.single.text, contains('not logged in'));
    expect(runner.busy, isFalse);
  });

  test('a saved conversation that never reopens is stopped, in words that start a new one', () async {
    final proc = LiveFakeProcess();
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => proc,
      sessions: const {'claude': '00000000-0000-4000-8000-000000000009'},
      reopenTimeout: const Duration(milliseconds: 200),
    );
    final watch = Timer.periodic(const Duration(milliseconds: 20), (_) {
      if (proc.killed.isNotEmpty) proc.exit(143);
    });
    final events = await runner.run(const ClaudeCli(), 'hi').toList();
    watch.cancel();
    expect(proc.killed, isNotEmpty);
    expect(events.single.kind, AgentEventKind.error);
    expect(events.single.text, contains('no session'));
  });

  test('a new conversation is never cut short for being slow', () async {
    final proc = LiveFakeProcess();
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => proc,
      reopenTimeout: const Duration(milliseconds: 100),
    );
    Timer(const Duration(milliseconds: 400), () => proc.exit(0));
    await runner.run(const ClaudeCli(), 'hi').toList();
    expect(proc.killed, isEmpty);
  });

  test('a missing program says to install it', () async {
    final runner = AgentRunner(
      exec: (argv) async => _command(argv),
      start: (_) async => FakeProcess(
        stderrLines: ['tl-exec: line 17: exec: codex: not found'],
        exit: 127,
      ),
    );
    final events = await runner.run(const CodexCli(), 'hi').toList();
    expect(events.single.text, contains('agent install'));
  });

  group('agy kept running for the conversation', () {
    final turn = File('test/agent/fixtures/agy-long.jsonl').readAsLinesSync();
    final conversation =
        (jsonDecode(turn.first) as Map)['conversation_id'] as String;
    late List<List<String>> argvs;
    late List<ReplyingProcess> procs;
    late AgentRunner runner;
    setUp(() {
      argvs = [];
      procs = [];
      runner = AgentRunner(
        exec: (argv) async {
          argvs.add(argv);
          return _command(argv);
        },
        start: (c) async => c.arguments.contains('claude')
            ? FakeProcess(
                stdoutLines: File('test/agent/fixtures/claude.jsonl')
                    .readAsLinesSync(),
              )
            : procs.last,
      );
    });
    Future<List<AgentEvent>> say(String text) {
      procs.add(
        procs.isEmpty || procs.last.exited
            ? ReplyingProcess(turn, errors: ['quota exhausted'])
            : procs.last,
      );
      return runner.run(const AgyCli(), text).toList();
    }

    test('one process answers every message; every message carries the launcher context', () async {
      final a = await say('first');
      final b = await say('second');
      expect(argvs, hasLength(1), reason: 'started once');
      expect(
        argvs.single,
        containsAllInOrder([
          '--input-format',
          'stream-json',
          '--model',
          'gemini-4-hydrogen-low',
        ]),
      );
      expect(argvs.single, isNot(contains('--conversation')));
      expect(a.last.kind, AgentEventKind.done);
      expect(b.map((e) => e.kind), [AgentEventKind.text, AgentEventKind.done]);
      final sent = procs.last.received
          .map((l) => (jsonDecode(l) as Map)['message']['content'] as String)
          .toList();
      expect(sent.first, startsWith(agentContext));
      expect(sent.last, '$agentContext\n\nsecond');
      expect(runner.warm, isTrue);
      expect(runner.sessions['agy'], conversation);
    });

    test('screen off ends it; the next message (or screen on) resumes the same conversation', () async {
      await say('first');
      final first = procs.last;
      runner.sleep();
      await pumpEventQueue();
      expect(
        first.exited,
        isTrue,
        reason: 'its input closed: it quits by itself',
      );
      expect(first.killed, isEmpty, reason: 'no signal needed');
      expect(runner.warm, isFalse);
      procs.add(ReplyingProcess(turn));
      expect(await runner.wake(const AgyCli()), isNull);
      expect(argvs.last, containsAllInOrder(['--conversation', conversation]));
      final again = await say('after the screen came back');
      expect(again.last.kind, AgentEventKind.done);
      expect(
        argvs,
        hasLength(2),
        reason: 'wake started it; the message used it',
      );
      expect(
        (jsonDecode(procs.last.received.single) as Map)['message']['content'],
        '$agentContext\n\nafter the screen came back',
      );
    });

    test(
      '/clear (reset) ends it; the next one is a new conversation',
      () async {
        await say('first');
        runner.reset('agy');
        expect(procs.last.killed, isNotEmpty);
        await Future<void>.delayed(
          const Duration(milliseconds: 30),
        ); // agy takes a moment to exit
        await say('fresh');
        expect(argvs.last, isNot(contains('--conversation')));
        expect(
          (jsonDecode(procs.last.received.single) as Map)['message']['content'],
          startsWith(agentContext),
        );
      },
    );

    test(
      'it dies mid-turn: the turn says why, the next message starts it again',
      () async {
        await say('first');
        final dying = ReplyingProcess(const [], errors: ['quota exhausted']);
        runner.sleep();
        procs.add(dying);
        final turnFuture = runner.run(const AgyCli(), 'second').toList();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        dying.die(1);
        final failed = await turnFuture;
        expect(failed.last.kind, AgentEventKind.error);
        expect(failed.last.text, 'agy stopped: quota exhausted');
        expect(runner.busy, isFalse);
        final ok = await say('third');
        expect(ok.last.kind, AgentEventKind.done);
        expect(
          argvs.last,
          containsAllInOrder(['--conversation', conversation]),
        );
      },
    );

    test('agent stop ends the turn as stopped', () async {
      await say('first');
      final quiet = ReplyingProcess(const []);
      runner.sleep();
      procs.add(quiet);
      final turnFuture = runner.run(const AgyCli(), 'long task').toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(runner.busy, isTrue);
      runner.stop();
      final events = await turnFuture;
      expect(events.last.text, 'stopped');
    });

    test('choosing another agent ends the kept-running agy', () async {
      await say('first');
      final p = procs.last;
      await runner.run(const ClaudeCli(), 'hello').toList();
      await pumpEventQueue();
      expect(p.exited, isTrue);
      expect(runner.warm, isFalse);
    });
  });

  group('kept running: what agy really does (found by the independent review)', () {
    final turn = File('test/agent/fixtures/agy-long.jsonl').readAsLinesSync();
    late List<List<String>> argvs;
    late List<ReplyingProcess> procs;
    late Completer<void> execGate;
    late AgentRunner runner;
    setUp(() {
      argvs = [];
      procs = [];
      execGate = Completer<void>()..complete();
      runner = AgentRunner(
        exec: (argv) async {
          await execGate.future;
          argvs.add(argv);
          return _command(argv);
        },
        start: (_) async => procs.removeAt(0),
      );
    });
    String sentText(ReplyingProcess p, int i) =>
        (jsonDecode(p.received[i]) as Map)['message']['content'] as String;

    test('/clear while it runs: its goodbye (with the old id) does not bring the old conversation back', () async {
      runner.sessions = {'agy': 'old-conversation'};
      final p = ReplyingProcess(turn, conversation: 'old-conversation');
      procs.add(p);
      expect(await runner.wake(const AgyCli()), isNull);
      runner.reset('agy');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(p.exited, isTrue);
      expect(
        runner.sessions['agy'],
        isNull,
        reason: 'still a new conversation after the old process said goodbye',
      );
    });

    test('a new conversation started ahead (screen on) gets the launcher context on every message', () async {
      final p = ReplyingProcess(turn, conversation: 'conv-new');
      procs.add(p);
      expect(await runner.wake(const AgyCli()), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        runner.sessions['agy'],
        'conv-new',
        reason: 'agy announced its id before any message',
      );
      await runner.run(const AgyCli(), 'hello').toList();
      expect(sentText(p, 0), startsWith(agentContext));
      await runner.run(const AgyCli(), 'again').toList();
      expect(sentText(p, 1), '$agentContext\n\nagain');
    });

    test(
      'screen off during a task: the task finishes, then agy ends',
      () async {
        final p = ReplyingProcess(
          turn,
          replyDelay: const Duration(milliseconds: 80),
        );
        procs.add(p);
        final task = runner.run(const AgyCli(), 'text mum I am late').toList();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        runner.sleep();
        expect(p.exited, isFalse, reason: 'not cut off mid-task');
        final events = await task;
        expect(events.last.kind, AgentEventKind.done);
        await pumpEventQueue();
        expect(p.exited, isTrue, reason: 'ended once the task was done');
        expect(runner.warm, isFalse);
      },
    );

    test('agent stop says "stopped", not agy\'s cancelled message', () async {
      final p = ReplyingProcess(const [], conversation: 'c1');
      procs.add(p);
      final task = runner.run(const AgyCli(), 'long task').toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      runner.stop();
      final events = await task;
      expect(events.last.kind, AgentEventKind.error);
      expect(events.last.text, 'stopped');
    });

    test('screen off while agy is starting: it is not left running', () async {
      execGate = Completer<void>();
      final p = ReplyingProcess(turn);
      procs.add(p);
      final waking = runner.wake(const AgyCli());
      await pumpEventQueue();
      runner.sleep();
      execGate.complete();
      await waking;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(p.exited, isTrue);
      expect(runner.warm, isFalse);
    });

    test('busy while agy starts: a second message waits its turn instead of hanging the first', () async {
      execGate = Completer<void>();
      procs.add(ReplyingProcess(turn));
      final first = runner.run(const AgyCli(), 'one').toList();
      await pumpEventQueue();
      expect(runner.busy, isTrue);
      final second = await runner.run(const AgyCli(), 'two').toList();
      expect(second.single.text, contains('still answering'));
      execGate.complete();
      final events = await first.timeout(const Duration(seconds: 5));
      expect(events.last.kind, AgentEventKind.done);
    });

    test(
      'back on the phone during the answer: agy keeps running after it',
      () async {
        final p = ReplyingProcess(
          turn,
          replyDelay: const Duration(milliseconds: 60),
        );
        procs.add(p);
        final task = runner.run(const AgyCli(), 'hi').toList();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        runner.sleep(); // screen off
        runner.cancelSleep(); // unlocked again before the answer
        await task;
        await pumpEventQueue();
        expect(p.exited, isFalse);
        expect(runner.warm, isTrue);
      },
    );

    test(
      'agent stop while a message waits for the screen-on start: no second agy',
      () async {
        execGate = Completer<void>();
        procs.addAll([ReplyingProcess(turn), ReplyingProcess(turn)]);
        final waking = runner.wake(const AgyCli());
        await pumpEventQueue();
        final message = runner.run(const AgyCli(), 'hi').toList();
        await pumpEventQueue();
        runner.stop();
        execGate.complete();
        await waking;
        final events = await message.timeout(const Duration(seconds: 5));
        expect(events.last.text, 'stopped');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(procs, hasLength(1), reason: 'only the first start ran');
        expect(runner.warm, isFalse);
      },
    );

    test('a model chosen while another is starting: the message runs on the new one', () async {
      execGate = Completer<void>();
      procs.addAll([ReplyingProcess(turn), ReplyingProcess(turn)]);
      final waking = runner.wake(const AgyCli());
      await pumpEventQueue();
      final message = runner
          .run(AgentCli.byName('agy', model: 'gemini-4-neon-low'), 'hi')
          .toList();
      execGate.complete();
      await waking;
      final events = await message.timeout(const Duration(seconds: 5));
      expect(events.last.kind, AgentEventKind.done);
      expect(argvs.last, containsAllInOrder(['--model', 'gemini-4-neon-low']));
    });
  });

  test('no Linux yet: a clear error, nothing started', () async {
    var started = false;
    final runner = AgentRunner(
      exec: (_) async => null,
      start: (_) async {
        started = true;
        return FakeProcess();
      },
    );
    final events = await runner.run(const AgyCli(), 'hi').toList();
    expect(events.single.kind, AgentEventKind.error);
    expect(events.single.text, contains('terminal tab'));
    expect(started, isFalse);
  });
}
