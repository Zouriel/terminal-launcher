import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/agent/agy_live.dart';

import 'fake_process.dart';

String step(int i, String type, String content, {String source = 'MODEL'}) =>
    jsonEncode({'step_index': i, 'source': source, 'type': type, 'content': content});

String userStep(int i, String text) => step(
      i,
      'USER_INPUT',
      '<USER_REQUEST>\n$text\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: now.\n</ADDITIONAL_METADATA>',
      source: 'USER_EXPLICIT',
    );

final p6 = LiveFakeProcess();

void main() {
  late Directory root;
  late String brain;
  setUp(() {
    root = Directory.systemTemp.createTempSync('tl-live');
    brain = '${root.path}/root/.gemini/antigravity-cli/brain';
    Directory(brain).createSync(recursive: true);
  });
  tearDown(() => root.deleteSync(recursive: true));

  File transcript(String id) =>
      File('$brain/$id/.system_generated/logs/transcript.jsonl')..createSync(recursive: true);

  Future<void> until(bool Function() ok, {String? reason}) async {
    for (var i = 0; i < 300 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue, reason: reason);
  }

  ({AgyLive live, LiveFakeProcess p, List<List<String>> execs, List<LiveEntry> entries, List<LiveState> states,
      List<String?> ended, List<String> sessions}) make({String? session}) {
    final p = LiveFakeProcess();
    final execs = <List<String>>[];
    final entries = <LiveEntry>[];
    final states = <LiveState>[];
    final ended = <String?>[];
    final sessions = <String>[];
    final live = AgyLive(
      exec: (argv) async {
        execs.add(argv);
        return AslCommand(executable: 'proot', arguments: argv, environment: const {}, workingDirectory: root.path);
      },
      root: root.path,
      session: session,
      start: (_) async => p,
      onEntry: entries.add,
      onState: states.add,
      onEnded: ended.add,
      onSession: sessions.add,
      keyDelay: const Duration(milliseconds: 5),
      poll: const Duration(milliseconds: 10),
    );
    return (live: live, p: p, execs: execs, entries: entries, states: states, ended: ended, sessions: sessions);
  }

  test('runs agy hidden on the conversation, answers the terminal and starts /voice live', () async {
    final t = make(session: 'conv-1');
    expect(await t.live.begin(), isNull);
    final argv = t.execs.single;
    expect(argv.first, 'script');
    expect(argv[2], contains('ANTIGRAVITY_MIC=127.0.0.1:4713 agy --dangerously-skip-permissions --conversation conv-1'));
    expect(argv[2], startsWith('stty rows 45 cols 140'));

    // A cursor position query, split across two reads, gets one answer.
    t.p.out('\x1b[');
    t.p.out('6n');
    await until(() => t.p.typed.contains('\x1b[1;1R'));
    expect('\x1b[1;1R'.allMatches(t.p.typed).length, 1);

    t.p.out('? for shortcuts      auto · Gemini 4 Neon · high');
    await until(() => t.p.typed.contains('/voice live\r'));

    t.p.out('  ⎿  🎤 Started voice chat · 6:39PM\n  ● Live 00:01 · listening · f6 mute');
    await until(() => t.live.live);
    t.p.out('\x1b[44;1H  ● Live 00:04 · speaking · f6 mute');
    await until(() => t.states.contains(LiveState.speaking));
    expect(t.states.first, LiveState.listening);

    await t.live.send('turn the torch on\x1b[A');
    expect(t.p.typed, contains('\x15\x1b[200~turn the torch on [A\x1b[201~'));

    final stopping = t.live.stop();
    await until(() => t.p.typed.contains('/exit\r'));
    expect(t.p.typed.indexOf('/voice stop\r'), lessThan(t.p.typed.indexOf('/exit\r')));
    t.p.exit(0);
    await stopping;
    await until(() => t.ended.isNotEmpty);
    expect(t.ended.single, isNull, reason: 'stopped, not failed');
  });

  test('a new conversation is found and reported; its steps reach the log, typed lines once', () async {
    final old = transcript('older')..writeAsStringSync('${userStep(0, 'old question')}\n');
    old.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
    final t = make();
    expect(t.execs, isEmpty);
    await t.live.begin();
    expect(t.execs.single[2], isNot(contains('--conversation')));
    t.p.out('? for shortcuts      auto · Gemini 4 Neon · high');
    t.p.out('Started voice chat');
    await until(() => t.live.live);
    await t.live.send('what is my battery');

    final f = transcript('new-conv');
    f.writeAsStringSync([
      step(0, 'SYSTEM_MESSAGE', 'skills', source: 'SYSTEM'),
      userStep(1, 'what is my battery'),
      step(2, 'RUN_COMMAND', 'phone battery\nmore'),
      step(3, 'GENERIC', 'Command output: 80%'),
      userStep(4, 'and the time'),
    ].map((l) => '$l\n').join());
    // A half-written line waits for the rest.
    f.writeAsStringSync(step(5, 'PLANNER_RESPONSE', 'Battery is at 80 percent.').substring(0, 20), mode: FileMode.append);
    await until(() => t.sessions.isNotEmpty);
    expect(t.sessions.single, 'new-conv');
    await until(() => t.entries.length == 2);
    f.writeAsStringSync('${step(5, 'PLANNER_RESPONSE', 'Battery is at 80 percent.').substring(20)}\n', mode: FileMode.append);
    await until(() => t.entries.length == 3);
    expect(t.entries.map((e) => e.toString()), [
      'LiveEntryKind.tool: run command: phone battery',
      'LiveEntryKind.user: and the time',
      'LiveEntryKind.agent: Battery is at 80 percent.',
    ]);
    t.live.kill();
  });

  test('joining a conversation shows only what is new', () async {
    transcript('conv-2').writeAsStringSync('${userStep(0, 'earlier')}\n${step(1, 'PLANNER_RESPONSE', 'earlier answer')}\n');
    final t = make(session: 'conv-2');
    await t.live.begin();
    t.p.out('? for shortcuts      auto · Gemini 4 Neon · high');
    transcript('conv-2').writeAsStringSync('${step(2, 'PLANNER_RESPONSE', 'Hello!')}\n', mode: FileMode.append);
    await until(() => t.entries.isNotEmpty);
    expect(t.entries.single.text, 'Hello!');
    expect(t.sessions, isEmpty);
    t.live.kill();
  });

  test('a call that can not start ends with agy\'s reason', () async {
    final t = make(session: 'conv-3');
    await t.live.begin();
    t.p.out('? for shortcuts      auto · Gemini 4 Neon · high');
    await until(() => t.p.typed.contains('/voice live\r'));
    t.p.out("Live mode needs the CLI's in-process language server.");
    await until(() => t.p.typed.contains('/exit\r'));
    t.p.exit(0);
    await until(() => t.ended.isNotEmpty);
    expect(t.ended.single, "Live mode needs the CLI's in-process language server.");
  });

  test('starting waits for agy\'s status line; "Gemini" in a banner or old messages is not enough', () async {
    final t = make(session: 'conv-5');
    await t.live.begin();
    t.p.out(' ┃ Gemini 4 Carbon now available!\n > what is my battery\n Gemini says 80%\n auto mode: edits');
    // Long enough for a wrong start to have typed it (Esc, a pause, the line).
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(t.p.typed, isNot(contains('/voice live')));
    t.p.out('\x1b[45;1H? for shortcuts            \x1b[1mauto · Gemini 4 Neon · high\x1b[0m');
    await until(() => t.p.typed.contains('/voice live\r'));
    t.live.kill();
  });

  test('agy\'s other status line layout counts as ready too', () async {
    // Seen on agy 1.5.20 resuming a conversation: no "auto ·" in front.
    final t = make(session: 'conv-7');
    await t.live.begin();
    t.p.out('─────\n? for shortcuts   Gemini 4 Neon (High) ~ Gemini 4 Neon · high   Auto mode');
    await until(() => t.p.typed.contains('/voice live\r'));
    t.live.kill();
  });

  test('a call asked for before agy is signed in is asked for again', () async {
    final t = AgyLive(
      exec: (argv) async => AslCommand(executable: 'proot', arguments: argv, environment: const {}, workingDirectory: root.path),
      root: root.path,
      session: 'conv-6',
      start: (_) async => p6,
      keyDelay: const Duration(milliseconds: 5),
      poll: const Duration(milliseconds: 10),
      retryDelay: const Duration(milliseconds: 20),
    );
    await t.begin();
    p6.out('auto · Gemini 4 Neon · high');
    await until(() => '/voice live\r'.allMatches(p6.typed).length == 1);
    p6.out("Live mode isn't available in this session.");
    await until(() => '/voice live\r'.allMatches(p6.typed).length == 2);
    expect(t.running, isTrue, reason: 'not given up');
    p6.out('🎤 Started voice chat');
    await until(() => t.live);
    t.kill();
  });

  test('agy quitting during the call ends voice', () async {
    final t = make(session: 'conv-4');
    await t.live.begin();
    t.p.out('? for shortcuts      auto · Gemini 4 Neon · high');
    t.p.out('Started voice chat');
    await until(() => t.live.live);
    t.p.exit(1);
    await until(() => t.ended.isNotEmpty);
    expect(t.ended.single, 'the voice call ended');
  });

  test('agy\'s own handoff from the live voice to the agent is never shown', () {
    // Recorded on the phone (agy 1.5.20), shortened.
    expect(
      AgyLive.entryOf(userStep(25, '<voice_instructions> With <talker_agent_context>, a live voice handles casual chat, sends tasks here, and speaks your reply. 1. Share one persona with the voice </voice_instructions>'), []),
      isNull,
    );
    expect(
      AgyLive.entryOf(userStep(27, '<talker_agent_context> [2026-11-29T12:03:55-08:00] user: "No." </talker_agent_context> turn the torch on'), []),
      isNull,
    );
    expect(AgyLive.entryOf(step(26, 'PLANNER_RESPONSE', 'The torch is on.'), [])?.text, 'The torch is on.');
  });

  test('ids that could break the command line are left out', () {
    expect(AgyLive.argv(session: 'x; rm -rf /')[2], allOf(isNot(contains('rm -rf')), isNot(contains('--conversation'))));
    expect(AgyLive.argv(session: 'abc-123', effort: 'low')[2], endsWith('agy --dangerously-skip-permissions --effort low --conversation abc-123'));
  });
}
