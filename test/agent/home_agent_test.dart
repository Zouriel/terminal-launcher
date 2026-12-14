import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart' show screenEvent;

import '../engine/shell_test.dart' show FakePlatform;
import 'fake_process.dart';

/// The shell test's platform plus Linux and speech.
class _AgentPlatform extends FakePlatform
    implements AgentPlatform, AgentQuestionPlatform {
  _AgentPlatform(this.root, this.dataDir);
  final String root;
  final String dataDir;
  final execs = <List<String>>[];
  final heard = <String>[];
  final said = <String>[];
  String? foreground;
  Completer<String?>? question;
  final askedQuestions = <String>[];

  @override
  Future<String?> foregroundPackage() async => foreground;

  @override
  Future<String?> askAgentQuestion(String text) {
    askedQuestions.add(text);
    return (question ??= Completer<String?>()).future;
  }

  @override
  Future<bool> bootstrapInstalled() async => true;
  @override
  Future<String> privateDir() async => dataDir;
  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async {
    execs.add(argv);
    return AslCommand(
      executable: 'proot',
      arguments: argv,
      environment: const {},
      workingDirectory: root,
    );
  }

  @override
  Future<({bool ok, String text})> speech(List<String> args) async {
    if (args.first == 'say') {
      said.add(args[1]);
      return (ok: true, text: 'said it');
    }
    listens++;
    final gate = listenGate;
    if (gate != null) {
      listenGate = null;
      return gate.future;
    }
    if (heard.isEmpty) return (ok: false, text: 'no speech heard');
    return (ok: true, text: heard.removeAt(0));
  }

  @override
  Future<void> speechStop() async => speechStops++;
  var speechStops = 0;

  /// `speech listen` calls so far.
  var listens = 0;

  /// The next listen waits on this (taken by that listen).
  Completer<({bool ok, String text})>? listenGate;

  var readyTones = 0;
  @override
  Future<void> voiceReadyTone() async => readyTones++;

  var screenIsOn = true;
  @override
  Future<bool> screenInteractive() async => screenIsOn;

  final mutes = <bool>[];
  @override
  Future<void> agyAudioMute(bool on) async => mutes.add(on);

  final audio = <bool>[];
  @override
  Future<bool> agyAudio(bool on) async {
    audio.add(on);
    return true;
  }
}

/// agy processes kept running by the home chat, in the order they started.
final lives = <ReplyingProcess>[];

Future<void> _settle([int ms = 5]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late Directory root;
  late Directory data;
  setUp(() {
    lives.clear();
    root = Directory.systemTemp.createTempSync('tl-arch');
    data = Directory.systemTemp.createTempSync('tl-data');
  });
  tearDown(() {
    root.deleteSync(recursive: true);
    data.deleteSync(recursive: true);
  });

  void install(String name, {bool login = true}) {
    final bin = switch (name) {
      'codex' => 'usr/local/bin/codex',
      _ => 'root/.local/bin/$name',
    };
    File('${root.path}/$bin').createSync(recursive: true);
    if (!login) return;
    final cred = switch (name) {
      'claude' => 'root/.claude/.credentials.json',
      'codex' => 'root/.codex/auth.json',
      _ => 'root/.gemini/antigravity-cli/antigravity-oauth-token',
    };
    File('${root.path}/$cred')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
  }

  Future<(HomeAgent, _AgentPlatform, List<LogLine>, Shell)> make({
    List<String> Function(List<String> argv)? output,
    Process? Function(List<String> argv)? process,
  }) async {
    final p = _AgentPlatform(root.path, data.path);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    final log = <LogLine>[];
    late HomeAgent agent;
    agent = HomeAgent(
      platform: p,
      shell: shell,
      log: log.addAll,
      openTab: (c) async => log.add(LogLine('TAB: $c')),
      submit: (line) async {
        final r = await shell.run(line);
        if (r.agent?.kind == AgentRequestKind.prompt) {
          return agent.voicePrompt(r.agent!.text, fallback: r.lines);
        }
        log.addAll(r.lines);
        return r.lines.map((l) => l.text).join('. ');
      },
      start: (c) async =>
          process?.call(c.arguments) ??
          (c.arguments.contains('--input-format')
              ? (ReplyingProcess(output?.call(c.arguments) ?? const [])
                  ..also(lives.add))
              : FakeProcess(
                  stdoutLines: output?.call(c.arguments) ?? const [],
                )),
    );
    return (agent, p, log, shell);
  }

  test('nobody logged in: one warning at start; unknown lines keep the not-found error', () async {
    install('claude', login: false);
    install('codex', login: false);
    install('agy', login: false);
    final (agent, p, log, shell) = await make();
    await agent.init();
    await pumpEventQueue();
    expect(log.single.text, contains('not logged in to claude:'));
    expect(log.single.kind, LineKind.error);
    final r = await shell.run('what time is it in tokyo');
    await agent.handle(r.agent!, fallback: r.lines);
    expect(
      log.map((l) => l.text),
      contains('command not found: what. try help'),
    );
    expect(log.last.text, contains('log in: agent login'));
    expect(
      p.execs.where((a) => a.first == 'claude'),
      isEmpty,
      reason: 'nothing ran',
    );
    agent.dispose();
  });

  test('start warning follows the selected CLI agent, not the others', () async {
    // claude (the default) not logged in, codex is: warned, with the switch.
    install('claude', login: false);
    install('codex');
    install('agy', login: false);
    var (agent, _, log, shell) = await make();
    await agent.init();
    await pumpEventQueue();
    expect(log.single.text, contains('not logged in to claude:'));
    expect(log.single.text, contains('switch: agent use codex'));
    agent.dispose();

    // codex selected and logged in: no warning, though claude and agy are not.
    (agent, _, log, shell) = await make();
    await shell.updateSettings(shell.settings.copyWith(agentBackend: 'codex'));
    await agent.init();
    await pumpEventQueue();
    expect(log.where((l) => l.text.contains('not logged in')), isEmpty);
    expect(await agent.credentialProblem(), isNull);
    agent.dispose();
  });

  test('missing agents are installed in the background', () async {
    install('claude');
    final (agent, p, log, _) = await make();
    await agent.init();
    await pumpEventQueue();
    expect(
      p.execs.map((a) => a.join(' ')),
      contains('tl-agents install codex agy'),
    );
    expect(
      log.first.text,
      'installing codex, agy in Linux (in the background)...',
    );
    agent.dispose();
  });

  test(
    'logged in: the line goes to the agent and its answer lands in the log',
    () async {
      for (final n in ['claude', 'codex', 'agy']) {
        install(n);
      }
      final (agent, p, log, shell) = await make(
        output: (_) =>
            File('test/agent/fixtures/claude.jsonl').readAsLinesSync(),
      );
      await agent.init();
      expect(log, isEmpty, reason: 'no warning when logged in');
      final r = await shell.run('echo hi for me');
      final answer = await agent.handle(r.agent!, fallback: r.lines);
      expect(answer, 'done');
      expect(log.map((l) => l.text), ['  › Bash: echo hi', 'done']);
      final argv = p.execs.firstWhere((a) => a.first == 'claude');
      expect(argv[2], endsWith('echo hi for me'));
      // The conversation is saved for the next start.
      await agent.saved;
      expect(
        File('${data.path}/agent.json').readAsStringSync(),
        contains('00000000-0000-4000-8000-000000000001'),
      );
      agent.dispose();
    },
  );

  test(
    'a reply ending in a question is ordinary text, not a pending phone ask',
    () async {
      install('claude');
      final questionTurn = File('test/agent/fixtures/claude.jsonl')
          .readAsStringSync()
          .replaceAll('done', r'I found the draft.\nSend it to Sam now?')
          .split('\n');
      final (agent, p, _, shell) = await make(output: (_) => questionTurn);
      p.foreground = 'com.zouriel.terminal_launcher';
      await agent.init();
      final r = await shell.run('draft a reply to sam');
      await agent.handle(r.agent!, fallback: r.lines);
      await pumpEventQueue();
      expect(agent.activity.value.state, ActivityState.done);
      expect(p.askedQuestions, isEmpty);
      agent.dispose();
    },
  );

  test('rules.md acts on what was asked, and only asks before unrequested irreversible outward actions', () {
    final rules = File(
      'android/app/src/main/assets/rootfs-overlay/usr/share/terminal-launcher/rules.md',
    ).readAsStringSync();
    expect(rules, contains('Acting on requests'));
    expect(rules, contains('do not ask them to confirm what they asked for'));
    expect(rules, contains('Your bank app needs your fingerprint'));
    expect(
      rules,
      isNot(contains('Never send, post, pay, or delete without a clear yes')),
    );
    expect(
      rules,
      isNot(contains('ask for confirmation before `phone sms send`')),
    );
  });

  test('CLI agent gets askBeforeActingNote prepended only when askBeforeActing is on', () async {
    install('claude');
    final (agent, p, _, shell) = await make();
    await agent.init();
    final r1 = await shell.run('send hi to sam');
    await agent.handle(r1.agent!, fallback: r1.lines);
    await pumpEventQueue();
    final offArgs = p.execs.lastWhere((a) => a.first == 'claude').join(' ');
    expect(offArgs, contains('send hi to sam'));
    expect(offArgs, isNot(contains('Ask before acting is on')));

    await shell.updateSettings(shell.settings.copyWith(askBeforeActing: true));
    final r2 = await shell.run('send hi to sam');
    await agent.handle(r2.agent!, fallback: r2.lines);
    await pumpEventQueue();
    final onArgs = p.execs.lastWhere((a) => a.first == 'claude').join(' ');
    expect(onArgs, contains('Ask before acting is on'));
    expect(onArgs, contains('send hi to sam'));
    agent.dispose();
  });

  test('a reply with a question never becomes a hidden phone ask', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    final questionTurn = File('test/agent/fixtures/claude.jsonl')
        .readAsStringSync()
        .replaceAll('done', 'Which account should I use?')
        .split('\n');
    final (agent, p, log, shell) = await make(
      output: (argv) => argv[2].endsWith('personal')
          ? File('test/agent/fixtures/claude.jsonl').readAsLinesSync()
          : questionTurn,
    );
    p.foreground = 'com.example.bank';
    await agent.init();
    final r = await shell.run('pay the bill');
    await agent.handle(r.agent!, fallback: r.lines);
    await pumpEventQueue();
    expect(p.askedQuestions, isEmpty);
    agent.dispose();
  });

  test(
    'a final question stays in the home bar when the launcher is foreground',
    () async {
      for (final n in ['claude', 'codex', 'agy']) {
        install(n);
      }
      final questionTurn = File('test/agent/fixtures/claude.jsonl')
          .readAsStringSync()
          .replaceAll('done', 'Continue?')
          .split('\n');
      final (agent, p, _, shell) = await make(output: (_) => questionTurn);
      p.foreground = 'com.zouriel.terminal_launcher';
      await agent.init();
      final r = await shell.run('do something');
      await agent.handle(r.agent!, fallback: r.lines);
      await pumpEventQueue();
      expect(p.askedQuestions, isEmpty);
      agent.dispose();
    },
  );

  test(
    'an ordinary reply ending in a question does not open a phone ask',
    () async {
      install('claude');
      final (agent, p, _, shell) = await make(
        output: (_) =>
            File('test/agent/fixtures/claude.jsonl')
                .readAsStringSync()
                .replaceAll('done', 'A rhetorical question?')
                .split('\n'),
      );
      await agent.init();
      final r = await shell.run('do something');
      await agent.handle(r.agent!, fallback: r.lines);
      await pumpEventQueue();
      expect(p.askedQuestions, isEmpty);
      expect(agent.activity.value.state, ActivityState.done);
      agent.dispose();
    },
  );

  test('voice: a known command runs locally, the rest goes to the agent, the answer is said', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    final (agent, p, log, _) = await make(
      output: (_) => File('test/agent/fixtures/claude.jsonl').readAsLinesSync(),
    );
    await agent.init();
    p.heard.addAll(['Call 7771234', 'echo hi please', 'stop']);
    await agent.setVoice(true);
    for (var i = 0; i < 50 && agent.voiceOn; i++) {
      await pumpEventQueue();
    }
    expect(agent.voiceOn, isFalse, reason: '"stop" ends it');
    expect(p.called, '7771234', reason: 'call is a known command: no model');
    expect(p.execs.where((a) => a.first == 'claude'), hasLength(1));
    expect(
      p.execs.firstWhere((a) => a.first == 'claude')[2],
      contains('[Voice mode'),
    );
    expect(p.said, ['calling 7771234...', 'done']);
    agent.dispose();
  });

  test('Android speech mute: keeps speaking, drops a result that comes after, no listen while muted, unmute resumes', () async {
    install('claude');
    final (agent, p, log, _) = await make(
      output: (_) => File('test/agent/fixtures/claude.jsonl').readAsLinesSync(),
    );
    await agent.init();
    final gate = Completer<({bool ok, String text})>();
    p.listenGate = gate;
    await agent.setVoice(true);
    await _settle();
    expect(p.listens, 1, reason: 'listening, the result not in yet');
    await agent.setMuted(true);
    expect(agent.voiceMuted, isTrue);
    expect(agent.voiceOn, isTrue);
    expect(
      p.speechStops,
      0,
      reason: 'mute keeps the answer being read aloud (speechStop stops speech output)',
    );
    // What the recognizer hands back after the mute is dropped.
    gate.complete((ok: true, text: 'echo heard while muted'));
    await _settle(700);
    expect(p.execs.where((a) => a.first == 'claude'), isEmpty);
    expect(
      log.map((l) => l.text).join('\n'),
      isNot(contains('heard while muted')),
    );
    expect(p.listens, 1, reason: 'no listen while muted');
    expect(agent.voiceOn, isTrue);
    // Unmuted: it listens again, and what is said now goes to the agent.
    p.heard.addAll(['echo resumed please', 'stop']);
    await agent.setMuted(false);
    expect(agent.voiceMuted, isFalse);
    for (var i = 0; i < 100 && agent.voiceOn; i++) {
      await _settle(10);
    }
    expect(p.listens, greaterThan(1));
    final claude = p.execs.where((a) => a.first == 'claude').toList();
    expect(claude, hasLength(1));
    expect(claude.single[2], endsWith('echo resumed please'));
    expect(p.said, ['done']);
    expect(agent.voiceOn, isFalse, reason: '"stop" ends it');
    agent.dispose();
  });

  test('Android speech: muted and unmuted again before the recognizer returns still drops what it heard', () async {
    install('claude');
    final (agent, p, _, _) = await make(
      output: (_) => File('test/agent/fixtures/claude.jsonl').readAsLinesSync(),
    );
    await agent.init();
    final gate = Completer<({bool ok, String text})>();
    p.listenGate = gate;
    await agent.setVoice(true);
    await _settle();
    await agent.setMuted(true);
    await agent.setMuted(false);
    p.heard.add('stop');
    gate.complete((ok: true, text: 'echo said during the mute'));
    for (var i = 0; i < 100 && agent.voiceOn; i++) {
      await _settle(10);
    }
    expect(
      p.execs.where((a) => a.first == 'claude'),
      isEmpty,
      reason: 'heard across a mute: dropped',
    );
    expect(agent.voiceOn, isFalse);
    agent.dispose();
  });

  test('setMuted while Android voice is off is a no-op', () async {
    install('claude');
    final (agent, p, _, _) = await make();
    await agent.init();
    await agent.setMuted(true);
    expect(agent.voiceMuted, isFalse);
    expect(p.speechStops, 0);
    expect(p.mutes, isEmpty);
    expect(p.listens, 0);
    // Voice on later starts unmuted: the mute asked for while off did not stick.
    p.heard.add('stop');
    await agent.setVoice(true);
    expect(agent.voiceMuted, isFalse);
    for (var i = 0; i < 50 && agent.voiceOn; i++) {
      await _settle(10);
    }
    expect(p.listens, 1, reason: 'it listened at once, not held by a mute');
    expect(p.speechStops, 0);
    agent.dispose();
  });

  test(
    'voice is refused with a reason when no agent or key can answer',
    () async {
      install('claude', login: false);
      install('codex', login: false);
      install('agy', login: false);
      final (agent, _, log, shell) = await make();
      await agent.init();
      await pumpEventQueue(); // the start warning
      log.clear();
      await agent.setVoice(true);
      expect(agent.voiceOn, isFalse);
      expect(log.single.text, contains('voice needs claude logged in'));
      // With an API provider and its key, voice is available.
      await shell.run('voice provider openai');
      await agent.saveKey('openai', 'sk-test');
      expect(agent.voiceAvailable, isTrue);
      await agent.saved;
      expect(
        File('${data.path}/agent.json').readAsStringSync(),
        contains('sk-test'),
      );
      agent.dispose();
    },
  );
  test('voice with agy is agy\'s live voice in a fresh conversation; typing goes into the call', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    File('${data.path}/agent.json')
        .writeAsStringSync('{"sessions":{"agy":"conv-9"}}');
    final live = LiveFakeProcess();
    final (agent, p, log, shell) = await make(
      process: (argv) => argv.first == 'script' ? live : null,
    );
    await shell.run('agent use agy');
    await agent.init();
    log.clear();
    await agent.setVoice(true);
    expect(p.audio, [true], reason: 'the phone\'s mic and speaker for agy');
    // agy had no voice set: the app's default, Tari, is in agy's settings now.
    final agySettings = File(
      '${root.path}/root/.gemini/antigravity-cli/settings.json',
    );
    expect((jsonDecode(agySettings.readAsStringSync()) as Map)['voice'], {
      'voice': 'Tari',
    });
    expect(agent.voiceOn, isTrue);
    expect(
      agent.voicePhase,
      VoicePhase.connecting,
      reason: 'agy is still starting',
    );
    expect(p.said, isEmpty, reason: 'no Android speech');
    final argv = p.execs.firstWhere((a) => a.first == 'script');
    expect(
      argv[2],
      endsWith('agy --dangerously-skip-permissions --effort low'),
      reason: 'a fresh conversation every time, at low effort',
    );
    live.out('? for shortcuts   auto · Gemini 4 Neon · high');
    for (var i = 0; i < 300 && !live.typed.contains('/voice live\r'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    live.out('Started voice chat');
    for (var i = 0; i < 100 && agent.voicePhase != VoicePhase.listening; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(agent.voicePhase, VoicePhase.listening);
    // A beep once agy really listens; the home tab shows only the conversation.
    expect(log.map((l) => l.text).toList(), isEmpty);
    expect(p.readyTones, 1);
    live.out('\x1b[44;1H  ● Live 00:09 · speaking · f6 mute');
    live.out('\x1b[44;1H  ● Live 00:12 · listening · f6 mute');
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      p.readyTones,
      1,
      reason: 'once per call, not on every listening turn',
    );

    // A line typed meanwhile goes into the call, not to a new agy -p turn.
    final r = await shell.run('what is on my calendar');
    await agent.handle(r.agent!, fallback: r.lines);
    expect(live.typed, contains('\x1b[200~what is on my calendar\x1b[201~'));
    expect(
      p.execs.where((a) => a.first == 'agy' && a.contains('-p')),
      isEmpty,
      reason: 'no agy -p turn',
    );

    // Mic tap: mute. The call stays up; agy's mic link sends silence.
    await agent.setMuted(true);
    expect(agent.voiceMuted, isTrue);
    expect(agent.voiceOn, isTrue);
    expect(p.mutes, [true]);
    expect(
      live.typed,
      isNot(contains('/voice stop\r')),
      reason: 'muting does not end the call',
    );
    await agent.setMuted(false);
    expect(agent.voiceMuted, isFalse);
    expect(p.mutes, [true, false]);
    await agent.setMuted(true);

    final off = agent.setVoice(false);
    for (var i = 0; i < 300 && !live.typed.contains('/exit\r'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(live.typed, contains('/voice stop\r'));
    live.exit(0);
    await off;
    for (var i = 0; i < 100 && agent.voiceOn; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(agent.voiceOn, isFalse);
    expect(agent.voiceMuted, isFalse, reason: 'muted ends with voice');
    expect(p.audio, [true, false]);
    expect(log.map((l) => l.text), isNot(contains('voice off')));
    // The home bar's own conversation is still the one it had.
    await agent.saved;
    expect(
      File('${data.path}/agent.json').readAsStringSync(),
      contains('"agy":"conv-9"'),
    );
    agent.dispose();
  });
  test(
    'voice speaker sets agy\'s voice in agy\'s own settings and keeps the rest',
    () async {
      for (final n in ['claude', 'codex', 'agy']) {
        install(n);
      }
      final settings = File(
        '${root.path}/root/.gemini/antigravity-cli/settings.json',
      )..writeAsStringSync('{"trustedWorkspaces":["/root"]}');
      final (agent, _, log, shell) = await make();
      await agent.init();
      log.clear();
      Future<void> run(String line) async {
        final r = await shell.run(line);
        await agent.handle(r.agent!, fallback: r.lines);
      }

      await run('voice speaker');
      expect(log.first.text, 'agy voice: Tari (set when voice starts)');
      await run('voice speaker tari');
      expect(log.last.text, 'agy voice: Tari');
      final j = jsonDecode(settings.readAsStringSync()) as Map;
      expect(j['voice'], {'voice': 'Tari'});
      expect(j['trustedWorkspaces'], [
        '/root',
      ], reason: 'other agy settings stay');
      await run('voice speaker bob');
      expect(log.last.text, startsWith('voice speaker: no voice called bob'));
      expect((jsonDecode(settings.readAsStringSync()) as Map)['voice'], {
        'voice': 'Tari',
      });
      await run('voice speaker');
      expect(log[log.length - 2].text, 'agy voice: Tari');
      agent.dispose();
    },
  );
  test('a voice the user chose is kept when voice starts', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    final agySettings =
        File('${root.path}/root/.gemini/antigravity-cli/settings.json')
          ..writeAsStringSync(
            '{"voice":{"voice":"Cleo"},"trustedWorkspaces":["/root"]}',
          );
    final live = LiveFakeProcess();
    final (agent, p, _, shell) = await make(
      process: (argv) => argv.first == 'script' ? live : null,
    );
    await shell.run('agent use agy');
    await agent.init();
    await agent.setVoice(true);
    expect(p.audio, [true]);
    final j = jsonDecode(agySettings.readAsStringSync()) as Map;
    expect(j['voice'], {'voice': 'Cleo'});
    expect(j['trustedWorkspaces'], ['/root']);
    agent.dispose();
  });
  test(
    'a typed agy answer streamed in pieces shows once, whole, in the log',
    () async {
      for (final n in ['claude', 'codex', 'agy']) {
        install(n);
      }
      final (agent, _, log, shell) = await make(
        output: (_) =>
            File('test/agent/fixtures/agy-long.jsonl').readAsLinesSync(),
      );
      await shell.run('agent use agy');
      await agent.init();
      log.clear();
      final r = await shell.run('what is a launcher app');
      await agent.handle(r.agent!, fallback: r.lines);
      final answer = File('test/agent/fixtures/agy-long.jsonl')
          .readAsLinesSync()
          .map((l) => jsonDecode(l) as Map)
          .firstWhere((j) => j['event'] == 'result')['result']['response']
          .toString()
          .trim();
      expect(log.map((l) => l.text).toList(), [answer]);
      agent.dispose();
    },
  );

  test('agy home chat: running from the start, off with the screen, back on the same conversation; /clear starts fresh', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    File('${data.path}/agent.json')
        .writeAsStringSync('{"sessions":{"agy":"conv-7"}}');
    final turn = File('test/agent/fixtures/agy-long.jsonl').readAsLinesSync();
    final conversation =
        (jsonDecode(turn.first) as Map)['conversation_id'] as String;
    final (agent, p, log, shell) = await make(output: (_) => turn);
    await shell.run('agent use agy');
    await agent.init();
    await pumpEventQueue();
    // Started with the launcher, on the saved conversation, before any message.
    final first = p.execs.where((a) => a.contains('--input-format')).toList();
    expect(first, hasLength(1));
    expect(
      first.single,
      containsAllInOrder([
        '--model',
        'gemini-4-hydrogen-low',
        '--conversation',
        'conv-7',
      ]),
    );
    expect(lives.single.received, isEmpty);

    log.clear();
    final r = await shell.run('what is a launcher app');
    await agent.handle(r.agent!, fallback: r.lines);
    expect(
      lives.single.received,
      hasLength(1),
      reason: 'the message went to the running agy',
    );
    expect(log.single.text, startsWith('A launcher app is a software utility'));
    expect(
      p.execs.where((a) => a.contains('--input-format')),
      hasLength(1),
      reason: 'no new start per message',
    );

    agent.sleep(); // screen off
    await pumpEventQueue();
    expect(lives.single.exited, isTrue);
    await agent.screenOn(); // unlocked
    expect(
      p.execs.last,
      containsAllInOrder(['--conversation', conversation]),
      reason: 'same conversation',
    );
    expect(lives, hasLength(2));

    final clear = await shell.run('/clear');
    expect(clear.clearLog, isTrue);
    final before = lives.last;
    await agent.handle(clear.agent!);
    expect(before.killed, isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await agent.wake();
    expect(
      p.execs.last,
      isNot(contains('--conversation')),
      reason: '/clear: a new conversation, started ahead',
    );
    agent.dispose();
  });

  test('other agents are not kept running', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    final (agent, p, _, _) = await make();
    await agent.init();
    await pumpEventQueue();
    await agent.wake();
    expect(
      p.execs.where((a) => a.contains('--input-format')),
      isEmpty,
      reason: 'claude is the default; nothing kept running',
    );
    agent.dispose();
  });

  test('switching the home chat to claude ends the kept-running agy; back to agy starts it', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    final (agent, p, _, shell) = await make();
    await shell.run('agent use agy');
    await agent.init();
    await pumpEventQueue();
    expect(lives.single.exited, isFalse);
    var r = await shell.run('agent use claude');
    await agent.handle(r.agent!);
    await pumpEventQueue();
    expect(lives.single.exited, isTrue, reason: 'claude chosen: agy ends');
    r = await shell.run('agent use agy');
    await agent.handle(r.agent!);
    await pumpEventQueue();
    expect(
      lives,
      hasLength(2),
      reason: 'agy chosen again: started ahead of the next message',
    );
    agent.dispose();
  });

  test('screen events: off puts the chat to sleep, back on wakes it', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    final (agent, _, _, shell) = await make();
    await shell.run('agent use agy');
    await agent.init();
    await pumpEventQueue();
    screenEvent('screenOff', agent);
    await pumpEventQueue();
    expect(lives.single.exited, isTrue);
    screenEvent('somethingElse', agent);
    screenEvent('screenOn', agent);
    await pumpEventQueue();
    expect(lives, hasLength(2));
    agent.dispose();
  });

  test('screen off: nothing starts agy (a voice call ending, a launcher restart) until the user is back', () async {
    for (final n in ['claude', 'codex', 'agy']) {
      install(n);
    }
    final (agent, p, _, shell) = await make();
    p.screenIsOn =
        false; // the launcher restarted in the background, screen off
    await shell.run('agent use agy');
    await agent.init();
    await pumpEventQueue();
    expect(lives, isEmpty, reason: 'not started with the screen off');
    await agent.screenOn(); // unlocked
    expect(lives, hasLength(1));
    screenEvent('screenOff', agent);
    await pumpEventQueue();
    await agent.wake(); // e.g. a voice call ended in the pocket
    expect(lives, hasLength(1), reason: 'still off: not started again');
    expect(lives.single.exited, isTrue);
    agent.dispose();
  });
}
