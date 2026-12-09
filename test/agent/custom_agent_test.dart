import 'dart:io';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';
import 'package:terminal_launcher/agent/custom_agent.dart';
import 'package:terminal_launcher/core/contracts.dart';

/// Prompts that would do harm if they ever became shell text.
const hostile = [
  r'$(touch PWNED)',
  r'`touch PWNED`',
  r'"; touch PWNED; echo "',
  r"'; touch PWNED; echo '",
  'a\nb; touch PWNED',
  r'*  ?  [a] ~ $HOME ${PATH} \ \\ !! %s',
  '-n',
  '',
];

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('tl-custom'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// Runs [cli]'s command for [prompt] with this computer's bash (as tl-exec runs it in Arch).
  Future<ProcessResult> run(CustomAgentCli cli, String prompt) async {
    final argv = cli.argv(prompt);
    final p = await Process.start(argv.first, argv.skip(1).toList(),
        workingDirectory: dir.path, environment: {'HOME': dir.path, 'PATH': Platform.environment['PATH']!},
        includeParentEnvironment: false);
    final input = cli.stdinFor(prompt);
    if (input != null) p.stdin.write(input);
    await p.stdin.close();
    final out = await p.stdout.transform(const SystemEncoding().decoder).join();
    final err = await p.stderr.transform(const SystemEncoding().decoder).join();
    return ProcessResult(p.pid, await p.exitCode, out, err);
  }

  CustomAgentCli agent(String command, {String workdir = ''}) =>
      CustomAgentCli(CustomAgent(name: 'mine', command: command, workdir: workdir));

  group('{prompt} becomes a reference to the prompt argument, never the prompt', () {
    test('quoted to suit where it stands', () {
      expect(CustomAgentCli.withPromptArgument('ask {prompt}'), r'ask "$1"');
      expect(CustomAgentCli.withPromptArgument('ask "{prompt}"'), r'ask "$1"');
      expect(CustomAgentCli.withPromptArgument('ask "say: {prompt} now"'), r'ask "say: $1 now"');
      expect(CustomAgentCli.withPromptArgument("ask '{prompt}'"), r"""ask ''"$1"''""");
      expect(CustomAgentCli.withPromptArgument("ask 'say: {prompt}'"), r"""ask 'say: '"$1"''""");
      expect(CustomAgentCli.withPromptArgument(r'echo \"{prompt}'), r'echo \""$1"');
      expect(CustomAgentCli.withPromptArgument('a {prompt} b {prompt}'), r'a "$1" b "$1"');
      expect(CustomAgentCli.withPromptArgument('no placeholder'), 'no placeholder');
      expect(CustomAgentCli.withPromptArgument(r'x "$(echo {prompt})"'), r'x "$(echo "$1")"');
      expect(CustomAgentCli.withPromptArgument("# it's\nx {prompt}"), "# it's\nx \"\$1\"");
      expect(CustomAgentCli.withPromptArgument(r"x $'a{prompt}'"), r"x $'a'" r'"$1"' r"$''");
    });

    test('the prompt is never in the shell text it builds', () {
      for (final p in hostile.where((h) => h.isNotEmpty)) {
        final argv = agent('echo {prompt}').argv(p);
        expect(argv[2], isNot(contains(p)), reason: p);
        expect(argv[4], p, reason: 'the prompt is its own argument');
      }
    });

    for (final command in [
      'printf "%s" {prompt}',
      'printf "%s" "{prompt}"',
      "printf '%s' '{prompt}'",
      'printf "%s" "{prompt}"; true',
      r'printf "%s" "$(printf "%s" {prompt})"',
      r'printf "%s" "`printf "%s" {prompt}`"',
      "# don't worry\nprintf '%s' {prompt}",
      "(printf '%s' {prompt})",
      r"printf '%s' $'{prompt}'",
    ]) {
      test('arrives as one word, exactly as written: $command', () async {
        for (final p in hostile) {
          final r = await run(agent(command), p);
          expect(r.exitCode, 0, reason: '${r.stderr}');
          expect(r.stdout, p, reason: 'prompt ${p.replaceAll('\n', r'\n')}');
        }
        expect(File('${dir.path}/PWNED').existsSync(), isFalse, reason: 'a prompt ran as code');
      });
    }

    test('inside single-quoted text, the prompt still arrives whole', () async {
      final r = await run(agent("printf '%s' 'you said: {prompt}.'"), r"it's $(touch PWNED)");
      expect(r.stdout, r"you said: it's $(touch PWNED).");
      expect(File('${dir.path}/PWNED').existsSync(), isFalse);
    });
  });

  test('without {prompt} the prompt comes on the input, and the argument is empty', () async {
    final cli = agent(r'printf "[%s]" "$1"; tr a-z A-Z');
    expect(cli.stdinFor('hello'), 'hello');
    for (final p in hostile) {
      final r = await run(cli, p);
      expect(r.stdout, '[]${p.toUpperCase()}');
    }
    expect(File('${dir.path}/PWNED').existsSync(), isFalse);
  });

  test('the working folder: given, with ~ as home; missing fails the run', () async {
    Directory('${dir.path}/proj').createSync();
    expect((await run(agent('pwd', workdir: '~/proj'), 'x')).stdout.trim(), endsWith('/proj'));
    expect((await run(agent('pwd', workdir: '${dir.path}/proj'), 'x')).stdout.trim(), '${dir.path}/proj');
    expect((await run(agent('pwd', workdir: '~'), 'x')).stdout.trim(), dir.path);
    final missing = await run(agent('echo ran', workdir: '~/nope'), 'x');
    expect(missing.exitCode, isNot(0));
    expect(missing.stdout, isNot(contains('ran')));
  });

  test('a custom agent needs no install or login, and resolves by name', () {
    const mine = CustomAgent(name: 'mine', command: 'cat');
    final cli = AgentCli.byName('mine', custom: const [mine]);
    expect(cli, isA<CustomAgentCli>());
    expect(cli.custom, isTrue);
    expect(AgentStatus(dir.path).of(cli).installed, isTrue);
    expect(AgentStatus(dir.path).of(cli).loggedIn, isTrue);
    expect(AgentCli.byName('claude', custom: const [mine]).name, 'claude');
    expect(AgentCli.byName('gone', custom: const [mine]).name, 'claude', reason: 'an unknown name falls back');
  });

  group('the runner', () {
    // Arch is this computer here: argv runs as it is.
    Future<AslCommand?> exec(List<String> argv) async => AslCommand(
          executable: argv.first,
          arguments: argv.skip(1).toList(),
          environment: {'HOME': dir.path, 'PATH': Platform.environment['PATH']!},
          workingDirectory: dir.path,
        );

    Future<List<AgentEvent>> turn(AgentRunner r, AgentCli cli, String prompt) => r.run(cli, prompt).toList();

    test('the reply is what it printed; the context comes with every prompt (no conversation)', () async {
      final runner = AgentRunner(exec: exec, context: '[CTX]');
      final cli = agent('cat');
      for (final p in ['first', 'second']) {
        final events = await turn(runner, cli, p);
        expect(events.single.kind, AgentEventKind.done);
        expect(events.single.text, '[CTX]\n\n$p');
      }
      expect(runner.sessions, isEmpty);
    });

    test('with {prompt}: the prompt with its context is one argument', () async {
      final runner = AgentRunner(exec: exec, context: r'[$(touch PWNED)]');
      final events = await turn(runner, agent("printf 'got:%s' {prompt}"), r'"; touch PWNED')
          ;
      expect(events.single.text, 'got:[\$(touch PWNED)]\n\n"; touch PWNED');
      expect(File('${dir.path}/PWNED').existsSync(), isFalse);
    });

    test('a failure says why: its last error line, or the exit code; 127 is not found', () async {
      final runner = AgentRunner(exec: exec);
      var e = await turn(runner, agent('echo partial; echo "no model loaded" >&2; exit 3'), 'x');
      expect(e.single.kind, AgentEventKind.error);
      expect(e.single.text, 'mine failed: no model loaded');
      e = await turn(runner, agent('exit 4'), 'x');
      expect(e.single.text, 'mine failed: exit code 4');
      e = await turn(runner, agent('no-such-program-here {prompt}'), 'x');
      expect(e.single.text, startsWith('mine: command not found'));
    });

    test('stop ends a long run', () async {
      final runner = AgentRunner(exec: exec);
      final events = turn(runner, agent('sleep 20'), 'x');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(runner.busy, isTrue);
      runner.stop();
      final e = await events.timeout(const Duration(seconds: 5));
      expect(e.single.kind, AgentEventKind.error);
      expect(e.single.text, 'stopped');
      expect(runner.busy, isFalse);
    });
  });
}
