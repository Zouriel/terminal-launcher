import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';

/// Synthetic representative output from each CLI running "echo hi", then
/// replying "done". These fixtures deliberately contain no account metadata.
List<AgentEvent> replay(AgentCli cli, String file) => [
      for (final line in File('test/agent/fixtures/$file').readAsLinesSync()) ...cli.parse(line),
    ];

void main() {
  test('claude: session, the tool it ran, its text, then done', () {
    final events = replay(const ClaudeCli(), 'claude.jsonl');
    expect(events.first.kind, AgentEventKind.session);
    expect(events.first.text, '00000000-0000-4000-8000-000000000001');
    expect(events.where((e) => e.kind == AgentEventKind.tool).single.text, 'Bash: echo hi');
    expect(events.where((e) => e.kind == AgentEventKind.text).single.text, 'done');
    expect(events.last.kind, AgentEventKind.done);
    expect(events.last.text, 'done');
  });

  test('codex: thread id, command without the bash -lc wrapper, messages, done', () {
    final events = replay(const CodexCli(), 'codex.jsonl');
    expect(events.first, isA<AgentEvent>().having((e) => e.kind, 'kind', AgentEventKind.session));
    expect(events.first.text, '00000000-0000-7000-8000-000000000002');
    expect(events.where((e) => e.kind == AgentEventKind.tool).single.text, 'shell: echo hi');
    expect(events.where((e) => e.kind == AgentEventKind.text).map((e) => e.text), ['I’ll run that command now.', 'done']);
    expect(events.last.kind, AgentEventKind.done);
  });

  test('agy: conversation id, run_command, text, done with the response', () {
    final events = replay(const AgyCli(), 'agy.jsonl');
    expect(events.first.kind, AgentEventKind.session);
    expect(events.where((e) => e.kind == AgentEventKind.tool).single.text, 'run_command: echo hi');
    expect(events.where((e) => e.kind == AgentEventKind.delta).single.text, 'done\n', reason: 'untrimmed');
    expect(events.last.kind, AgentEventKind.done);
    expect(events.last.text, 'done');
  });

  test('agy streams its answer in pieces (some mid-word); they arrive as they were sent', () {
    // Recorded from agy 1.5.20: "A launcher app is a software utility" + " or home-scr" + "een interface..."
    final events = replay(const AgyCli(), 'agy-long.jsonl');
    final pieces = events.where((e) => e.kind == AgentEventKind.delta).map((e) => e.text).toList();
    expect(pieces.length, greaterThan(10));
    expect(pieces[1], ' or home-scr');
    expect(pieces.join().trim(), events.last.text);
  });

  test('grok: session, its tools, its words as they come, done without repeating them', () {
    // Recorded from Grok Build 1.0.106 (ids replaced): read the phone skill, ran
    // `phone battery`, then answered.
    final events = replay(const GrokCli(), 'grok.jsonl');
    expect(events.first.kind, AgentEventKind.session);
    expect(events.first.text, '00000000-0000-7000-8000-000000000004');
    expect(events.where((e) => e.kind == AgentEventKind.tool).map((e) => e.text),
        ['read: /root/.claude/skills/phone/SKILL.md', 'shell: phone battery']);
    final words = events.where((e) => e.kind == AgentEventKind.delta).map((e) => e.text).join();
    expect(words, contains('The phone battery is at 26% and is not charging.'));
    expect(RegExp('not charging').allMatches(words).length, 1, reason: 'the whole-message line is skipped');
    expect(events.last.kind, AgentEventKind.done);
    expect(events.last.text, isEmpty);
    expect(const GrokCli().parse('{"type":"thinking","subtype":"delta","text":"hm"}'), isEmpty);
  });

  test('grok: one prompt, resumed, approving its own tools, low effort', () {
    final argv = const GrokCli().argv('hello', session: 's1');
    expect(argv.take(3), ['grok', '-p', 'hello']);
    expect(argv, containsAllInOrder(['--output-format', 'stream-json', '--include-partial-messages']));
    expect(argv, containsAllInOrder(['--resume', 's1']));
    expect(argv, containsAllInOrder(['--reasoning-effort', 'low']));
    expect(argv, contains('--always-approve'));
    expect(argv, isNot(contains('--model')));
    expect(const GrokCli().withModel('grok-4.7-build-fast').argv('x'), containsAllInOrder(['--model', 'grok-4.7-build-fast']));
    expect(
      const GrokCli().parse('{"type":"result","subtype":"error","is_error":true,"result":"not logged in"}').single,
      isA<AgentEvent>().having((e) => e.kind, 'kind', AgentEventKind.error).having((e) => e.text, 'text', 'not logged in'),
    );
  });

  test('failures come back as one error with the CLI\'s own reason', () {
    expect(
      const ClaudeCli().parse('{"type":"result","subtype":"error_during_execution","is_error":true,"result":"No conversation found with session ID: x"}').single,
      isA<AgentEvent>()
          .having((e) => e.kind, 'kind', AgentEventKind.error)
          .having((e) => e.text, 'text', contains('No conversation found')),
    );
    // Codex nests the API's error JSON in its message.
    final codex = const CodexCli().parse(
      r'{"type":"turn.failed","error":{"message":"{\"type\":\"error\",\"status\":400,\"error\":{\"type\":\"invalid_request_error\",\"message\":\"The model is not supported\"}}"}}',
    );
    expect(codex.single.kind, AgentEventKind.error);
    expect(codex.single.text, 'The model is not supported');
    final agy = const AgyCli().parse('{"event":"result","result":{"status":"ERROR","error":"not signed in"}}');
    expect(agy.last.kind, AgentEventKind.error);
    expect(agy.last.text, 'not signed in');
    expect(const ClaudeCli().parse('not json'), isEmpty);
  });

  test('command lines: top model, no prompts for permission, the conversation resumed', () {
    final claude = const ClaudeCli().argv('hello', session: 'abc');
    expect(claude.sublist(0, 3), ['claude', '-p', 'hello']);
    // Fast by default, on every backend: a smart model at low effort.
    expect(claude, containsAllInOrder(['--model', 'opus', '--effort', 'low']));
    expect(const CodexCli().argv('hi'), containsAllInOrder(['-c', 'model_reasoning_effort="low"']));
    // agy: Gemini 4 Hydrogen, the effort is part of the model id.
    expect(const AgyCli().argv('hi'), containsAllInOrder(['--model', 'gemini-4-hydrogen-low']));
    expect(const AgyCli().argv('hi'), isNot(contains('--effort')));
    expect(AgentCli.byName('agy', model: 'gemini-4-neon').argv('hi'), containsAllInOrder(['--model', 'gemini-4-neon', '--effort', 'low']));
    expect(AgentCli.byName('claude', model: 'sonnet').argv('hi'), containsAllInOrder(['--model', 'sonnet', '--effort', 'low']));
    expect(AgentCli.byName('claude', model: '').argv('hi'), containsAllInOrder(['--model', 'opus']));
    expect(AgentCli.byName('codex', model: 'gpt-6').argv('hi'), containsAllInOrder(['-m', 'gpt-6']));
    expect(AgentCli.byName('codex').argv('hi'), isNot(contains('-m')));
    // Kept running: stream-json in and out, the conversation resumed.
    expect(const AgyCli().liveArgv(session: 'c9'),
        containsAllInOrder(['--input-format', 'stream-json', '--output-format', 'stream-json', '--model', 'gemini-4-hydrogen-low', '--conversation', 'c9']));
    expect(const ClaudeCli().liveArgv(), isNull);
    expect(const AgyCli().liveMessage('hi "you"'), '{"event":"user","message":{"content":"hi \\"you\\""}}');
    expect(const ClaudeCli().openCommand(null), contains('--model opus --effort low'));
    expect(const CodexCli().openCommand('s1'), contains('-c \'model_reasoning_effort="low"\''));
    expect(const AgyCli().openCommand('c1'), contains('--model gemini-4-hydrogen-low --conversation c1'));
    expect(claude, containsAllInOrder(['--resume', 'abc']));
    expect(claude, contains('--dangerously-skip-permissions'));
    expect(const ClaudeCli().argv('hello'), isNot(contains('--resume')));

    final codex = const CodexCli().argv('hello', session: 't1');
    // `resume <id>` comes after exec's options and before the prompt.
    expect(codex.sublist(codex.length - 3), ['resume', 't1', 'hello']);
    expect(codex, contains('--dangerously-bypass-approvals-and-sandbox'));
    expect(codex.last, 'hello');

    final agy = const AgyCli().argv('hello', session: 'c1');
    expect(agy, containsAllInOrder(['--conversation', 'c1']));
    expect(agy, contains('--dangerously-skip-permissions'));
  });

  group('AgentStatus', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('tl-root'));
    tearDown(() => root.deleteSync(recursive: true));

    test('a link into Arch counts as installed even though it dangles from Android', () {
      final status = AgentStatus(root.path);
      expect(status.of(const ClaudeCli()).installed, isFalse);
      Directory('${root.path}/root/.local/bin').createSync(recursive: true);
      Link('${root.path}/root/.local/bin/claude').createSync('/root/.local/share/claude/versions/2.1');
      expect(status.of(const ClaudeCli()).installed, isTrue);
      expect(status.of(const ClaudeCli()).loggedIn, isFalse);
      expect(status.ready(), isEmpty);
    });

    test('logged in once the credentials file has content', () {
      final status = AgentStatus(root.path);
      Directory('${root.path}/usr/local/bin').createSync(recursive: true);
      File('${root.path}/usr/local/bin/codex').writeAsStringSync('x');
      final auth = File('${root.path}/root/.codex/auth.json')..createSync(recursive: true);
      expect(status.of(const CodexCli()).loggedIn, isFalse, reason: 'empty file');
      auth.writeAsStringSync('{"tokens":{}}');
      expect(status.of(const CodexCli()).loggedIn, isTrue);
      expect(status.ready(), ['codex']);
      expect(status.allInstalled, isFalse);
    });

    test('grok is installed only when asked for: everything else is "all installed"', () {
      final status = AgentStatus(root.path);
      for (final p in ['usr/local/bin/claude', 'usr/local/bin/codex', 'usr/local/bin/agy']) {
        File('${root.path}/$p').createSync(recursive: true);
      }
      expect(status.of(const GrokCli()).installed, isFalse);
      expect(status.allInstalled, isTrue);
      File('${root.path}/root/.grok/bin/grok').createSync(recursive: true);
      File('${root.path}/root/.grok/auth.json').writeAsStringSync('{}');
      expect(status.ready(), contains('grok'));
    });
  });
}
