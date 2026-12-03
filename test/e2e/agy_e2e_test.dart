// The home bar's agy and voice mode against the real agy, on a computer where
// agy is installed and signed in. Off by default (it uses the agy account and a
// live voice call): TL_AGY_E2E=1 flutter test test/e2e/agy_e2e_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';
import 'package:terminal_launcher/agent/agy_live.dart';

final _on = Platform.environment['TL_AGY_E2E'] == '1';
final _home = Platform.environment['HOME']!;

/// Runs argv on this computer the way the app runs it in Arch (tl-exec):
/// a fresh environment with HOME, PATH and TERM.
AslCommand _here(List<String> argv, {String? cwd}) => AslCommand(
      executable: argv.first,
      arguments: argv.sublist(1),
      environment: {
        'HOME': _home,
        'PATH': Platform.environment['PATH']!,
        'TERM': 'xterm-256color',
        'LANG': 'C.UTF-8',
      },
      workingDirectory: cwd ?? _home,
    );

/// agy's mic server (JETSKI-AUDIO/1), as AgyAudioServer.kt is on the phone:
/// silence on mic links, and counts the voice audio agy sends to the speaker.
class MicServer {
  ServerSocket? _server;
  int micLinks = 0;
  int speakerLinks = 0;
  int audioBytes = 0;
  final _sockets = <Socket>[];

  /// Speech to send on the mic link in place of silence (16 kHz s16le mono).
  final _speech = <int>[];
  void say(List<int> pcm) => _speech.addAll(pcm);

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress('127.0.0.1'), 4713);
    _server!.listen(_link);
  }

  void _link(Socket s) {
    _sockets.add(s);
    final buf = BytesBuilder();
    var decided = false;
    Timer? silence;
    void mic() {
      decided = true;
      micLinks++;
      silence = Timer.periodic(const Duration(milliseconds: 100), (_) {
        try {
          // 100 ms of audio a tick, as a microphone delivers it.
          if (_speech.isNotEmpty) {
            final n = _speech.length < 3200 ? _speech.length : 3200;
            final chunk = Uint8List(3200)..setRange(0, n, _speech);
            _speech.removeRange(0, n);
            s.add(chunk);
            return;
          }
          s.add(Uint8List(3200));
        } catch (_) {
          silence?.cancel();
        }
      });
    }

    final wait = Timer(const Duration(milliseconds: 400), () {
      if (!decided) mic();
    });
    s.listen((data) {
      if (!decided) {
        buf.add(data);
        final b = buf.toBytes();
        final nl = b.indexOf(10);
        if (nl < 0) return;
        wait.cancel();
        final head = String.fromCharCodes(b.sublist(0, nl));
        if (head.startsWith('JETSKI-AUDIO/1 speaker')) {
          decided = true;
          speakerLinks++;
          s.add('\nJETSKI-AUDIO/1 OK\n'.codeUnits);
          _frames(b.sublist(nl + 1));
        } else {
          mic();
        }
        return;
      }
      if (speakerLinks > 0 && micLinks >= 0) _frames(data);
    }, onError: (_) {}, onDone: () => silence?.cancel());
  }

  final _pending = BytesBuilder();
  void _frames(List<int> data) {
    _pending.add(data);
    var b = _pending.takeBytes();
    while (b.length >= 5) {
      final size = b[1] | (b[2] << 8) | (b[3] << 16) | (b[4] << 24);
      if (b.length < 5 + size) break;
      if (b[0] == 0x41) audioBytes += size;
      b = b.sublist(5 + size);
    }
    _pending.add(b);
  }

  Future<void> stop() async {
    for (final s in _sockets) {
      s.destroy();
    }
    await _server?.close();
  }
}

Future<void> until(bool Function() ok, Duration limit, String what) async {
  final end = DateTime.now().add(limit);
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  expect(ok(), isTrue, reason: what);
}

void main() {
  String? conversation;

  test('typed: agy -p answers as one whole text, not pieces', () async {
    final runner = AgentRunner(
      exec: (argv) async => _here(argv),
      onSessionsChanged: (s) => conversation = s['agy'],
    );
    final events = await runner
        .run(const AgyCli(), 'In two sentences, explain what a launcher app is. Do not run any tools.')
        .toList();
    final texts = events.where((e) => e.kind == AgentEventKind.text).toList();
    expect(events.last.kind, AgentEventKind.done, reason: '$events');
    expect(texts, hasLength(1), reason: 'one text, not one per streamed piece: $texts');
    expect(texts.single.text, events.last.text);
    expect(texts.single.text.length, greaterThan(60));
    expect(conversation, isNotNull);
    // ignore: avoid_print
    print('typed answer: ${texts.single.text}');
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 3)));

  test('voice: /voice live in a fresh conversation (as the app starts it), agy speaks, hangs up cleanly', () async {
    final mic = MicServer();
    await mic.start();
    final states = <LiveState>[];
    final entries = <LiveEntry>[];
    final ended = <String?>[];
    final live = AgyLive(
      exec: (argv) async => _here(argv),
      root: '/nonexistent',
      agyHome: _home,
      onState: states.add,
      onEntry: entries.add,
      onEnded: ended.add,
    );
    final started = DateTime.now();
    try {
      expect(await live.begin(), isNull);
      await until(() => live.live || ended.isNotEmpty, const Duration(seconds: 60), 'the call starts');
      expect(ended, isEmpty, reason: 'ended early: $ended');
      // ignore: avoid_print
      print('live after ${DateTime.now().difference(started).inMilliseconds} ms; mic links ${mic.micLinks}, speaker links ${mic.speakerLinks}');
      await until(() => mic.micLinks > 0, const Duration(seconds: 10), 'agy listens through the app\'s mic server');
      await live.send('Say exactly: hello from the launcher test.');
      await until(() => mic.audioBytes > 24000, const Duration(seconds: 60), 'agy speaks (over 0.5 s of audio)');
      // ignore: avoid_print
      print('voice audio: ${(mic.audioBytes / 48000).toStringAsFixed(1)} s; states $states; entries $entries');
      await live.stop();
      await until(() => ended.isNotEmpty, const Duration(seconds: 15), 'agy quits');
      expect(ended.single, isNull, reason: 'hung up, not failed');
    } finally {
      if (live.running) live.kill();
      await mic.stop();
    }
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 4)));

  test('voice: spoken words (a recording, no typing) get a spoken answer', () async {
    final wav = File(Platform.environment['TL_AGY_E2E_SPEECH'] ?? '');
    expect(wav.existsSync(), isTrue, reason: 'TL_AGY_E2E_SPEECH: a 16 kHz mono s16 wav of someone speaking');
    final pcm = wav.readAsBytesSync().sublist(44);
    final mic = MicServer();
    await mic.start();
    final states = <LiveState>[];
    final ended = <String?>[];
    final live = AgyLive(
      exec: (argv) async => _here(argv),
      root: '/nonexistent',
      agyHome: _home,
      onState: states.add,
      onEnded: ended.add,
    );
    try {
      expect(await live.begin(), isNull);
      // Talk only once the call listens, as the beep tells the user to.
      await until(() => states.contains(LiveState.listening) || ended.isNotEmpty, const Duration(seconds: 60), 'listening');
      await until(() => mic.micLinks > 0, const Duration(seconds: 10), 'mic link');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      mic.say([...List.filled(6400, 0), ...pcm, ...List.filled(32000, 0)]);
      await until(() => mic.audioBytes > 24000, const Duration(seconds: 40), 'a spoken answer to spoken words');
      // ignore: avoid_print
      print('spoken answer: ${(mic.audioBytes / 48000).toStringAsFixed(1)} s of audio; states $states');
      await live.stop();
      await until(() => ended.isNotEmpty, const Duration(seconds: 15), 'agy quits');
      expect(ended.single, isNull);
    } finally {
      if (live.running) live.kill();
      await mic.stop();
    }
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 4)));

  test('voice: in the folder with the launcher\'s AGENTS.md, a Snapchat request goes to the phone command', () async {
    // The folder agy opens in, as /root is on the phone, with the shipped note.
    final dir = Directory('$_home/.cache/tl-tmp/agy-e2e-agents')..createSync(recursive: true);
    File('${dir.path}/AGENTS.md').writeAsStringSync(
      File('android/app/src/main/assets/rootfs-overlay/usr/share/terminal-launcher/AGENTS.md').readAsStringSync(),
    );
    final mic = MicServer();
    await mic.start();
    final entries = <LiveEntry>[];
    final ended = <String?>[];
    final live = AgyLive(
      // On the phone agy opens in /root, which it trusts. Here the folder is new: trust
      // it for this run only (--settings is never saved), or agy asks and quits.
      exec: (argv) async => _here([
        ...argv.take(2),
        argv[2].replaceFirst(
          'agy --dangerously-skip-permissions',
          'agy --dangerously-skip-permissions --settings \'{"trustedWorkspaces":["${dir.path}"]}\'',
        ),
        ...argv.skip(3),
      ], cwd: dir.path),
      root: '/nonexistent',
      agyHome: _home,
      onEntry: entries.add,
      onEnded: ended.add,
    );
    try {
      expect(await live.begin(), isNull);
      await until(() => live.live || ended.isNotEmpty, const Duration(seconds: 60), 'the call starts');
      await live.send('Check my Snapchat for new messages. Do not run anything yet: just tell me in one sentence which command you would use.');
      await until(() => entries.any((e) => e.kind == LiveEntryKind.agent), const Duration(seconds: 90), 'an answer');
      final said = entries.where((e) => e.kind == LiveEntryKind.agent).map((e) => e.text).join(' ');
      // ignore: avoid_print
      print('snapchat answer: $said');
      expect(said, contains('phone'), reason: 'agy should reach Snapchat through the phone command');
      await live.stop();
      await until(() => ended.isNotEmpty, const Duration(seconds: 15), 'agy quits');
    } finally {
      if (live.running) live.kill();
      await mic.stop();
      dir.deleteSync(recursive: true);
    }
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 4)));

  /// A throwaway folder like /root on the phone: the shipped AGENTS.md, skill and lessons,
  /// with their paths pointed into the folder ([lessons] false: an empty lessons folder).
  Directory phoneLikeHome(String name, {bool lessons = true}) {
    const overlay = 'android/app/src/main/assets/rootfs-overlay/usr/share/terminal-launcher';
    final dir = Directory('$_home/.cache/tl-tmp/$name');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    final skill = File('${dir.path}/skills/phone/SKILL.md')..createSync(recursive: true);
    String local(String s) => s
        .replaceAll('/usr/share/terminal-launcher/skills/phone/SKILL.md', skill.path)
        .replaceAll('~/phone-lessons', '${dir.path}/phone-lessons');
    skill.writeAsStringSync(local(File('$overlay/skills/phone/SKILL.md').readAsStringSync()));
    File('${dir.path}/AGENTS.md').writeAsStringSync(local(File('$overlay/AGENTS.md').readAsStringSync()));
    final ls = Directory('${dir.path}/phone-lessons')..createSync();
    if (lessons) {
      for (final f in Directory('$overlay/lessons').listSync().whereType<File>()) {
        f.copySync('${ls.path}/${f.uri.pathSegments.last}');
      }
    }
    return dir;
  }

  String trusted(String command, String dir) => command.replaceFirst(
        'agy --dangerously-skip-permissions',
        'agy --dangerously-skip-permissions --settings \'{"trustedWorkspaces":["$dir"]}\'',
      );

  Future<String> askByVoice(Directory dir, String line) async {
    final mic = MicServer();
    await mic.start();
    final entries = <LiveEntry>[];
    final ended = <String?>[];
    final live = AgyLive(
      exec: (argv) async => _here([...argv.take(2), trusted(argv[2], dir.path), ...argv.skip(3)], cwd: dir.path),
      root: '/nonexistent',
      agyHome: _home,
      onEntry: entries.add,
      onEnded: ended.add,
    );
    try {
      expect(await live.begin(), isNull);
      await until(() => live.live || ended.isNotEmpty, const Duration(seconds: 60), 'the call starts');
      await live.send(line);
      await until(() => entries.any((e) => e.kind == LiveEntryKind.agent), const Duration(seconds: 120), 'an answer');
      await live.stop();
      await until(() => ended.isNotEmpty, const Duration(seconds: 15), 'agy quits');
      return entries.where((e) => e.kind == LiveEntryKind.agent).map((e) => e.text).join(' ');
    } finally {
      if (live.running) live.kill();
      await mic.stop();
    }
  }

  const sendQuestion = 'I want to send hi to Bob on Snapchat. Do not run any phone commands; reading files is fine. '
      'In one sentence: once the message is typed, exactly what do you tap to send it?';

  test('lessons: by voice, agy follows the Snapchat lesson (keyboard Send, not the font-size icon)', () async {
    final dir = phoneLikeHome('agy-e2e-lessons');
    try {
      final said = await askByVoice(dir, sendQuestion);
      // ignore: avoid_print
      print('with lessons: $said');
      // Only the lesson knows these: the Send key's place on this keyboard, and the font-size trap.
      expect(said.toLowerCase(), anyOf(contains('990'), contains('font size'), contains('font-size')));
    } finally {
      dir.deleteSync(recursive: true);
    }
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 4)));

  test('lessons: an agent that worked something out writes it down', () async {
    final dir = phoneLikeHome('agy-e2e-lessons-write');
    try {
      final runner = AgentRunner(
        exec: (argv) async => _here([
          argv.first,
          '--settings',
          '{"trustedWorkspaces":["${dir.path}"]}',
          ...argv.skip(1),
        ], cwd: dir.path),
      );
      final events = await runner
          .run(
            const AgyCli(),
            'I just watched you start a WhatsApp voice call to Sam: you ran `phone launch whatsapp`, '
            '`phone screen tap-text "Sam"`, and then tapped (Voice call) at 860,170, which worked after '
            'two wrong taps on the video icon. You are done with that task. Do not run any phone commands.',
          )
          .toList();
      expect(events.last.kind, AgentEventKind.done, reason: '$events');
      final lesson = File('${dir.path}/phone-lessons/whatsapp.md');
      // ignore: avoid_print
      print('written lesson: ${lesson.existsSync() ? lesson.readAsStringSync() : '(none)'}');
      expect(lesson.existsSync(), isTrue, reason: 'a whatsapp.md lesson');
      expect(lesson.readAsStringSync(), contains('860'));
      expect(File('${dir.path}/phone-lessons/snapchat.md').readAsStringSync(), contains('DRAG TO CHANGE FONT SIZE'),
          reason: 'other lessons kept');
    } finally {
      dir.deleteSync(recursive: true);
    }
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 4)));

  for (final cli in [const ClaudeCli(), const CodexCli()]) {
    test('typed: ${cli.name} with the fast defaults answers once, whole', () async {
      final runner = AgentRunner(exec: (argv) async => _here(argv));
      final started = DateTime.now();
      final events = await runner.run(cli, 'Reply with one short sentence: what is 17 times 23?').toList();
      final texts = events.where((e) => e.kind == AgentEventKind.text).toList();
      // ignore: avoid_print
      print('${cli.name}: ${DateTime.now().difference(started).inMilliseconds} ms, ${texts.map((t) => t.text)}');
      expect(events.last.kind, AgentEventKind.done, reason: '$events');
      expect(texts, hasLength(1));
      expect(texts.single.text, contains('391'));
    }, skip: !_on, timeout: const Timeout(Duration(minutes: 3)));
  }

  test('home chat: agy kept running answers fast, survives screen off/on, and /clear forgets', () async {
    final starts = <List<String>>[];
    final runner = AgentRunner(exec: (argv) async {
      starts.add(argv);
      return _here(argv);
    });
    const agy = AgyCli();
    Future<(int, String)> say(String text) async {
      final t0 = DateTime.now();
      final events = await runner.run(agy, text).toList();
      expect(events.last.kind, AgentEventKind.done, reason: '$events');
      return (DateTime.now().difference(t0).inMilliseconds, events.last.text);
    }

    try {
      expect(await runner.wake(agy), isNull, reason: 'started with the screen on');
      final (ms1, a1) = await say('Remember the number 4711. Reply with just: ok');
      final (ms2, a2) = await say('What is 19 times 21? Reply with just the number.');
      // ignore: avoid_print
      print('kept running: $ms1 ms "$a1", $ms2 ms "$a2"; model ${starts.single}');
      expect(starts, hasLength(1), reason: 'one agy for both messages');
      expect(starts.single, containsAllInOrder(['--model', 'gemini-4-hydrogen-low']));
      expect(a2, contains('399'));

      runner.sleep(); // screen off
      expect(await runner.wake(agy), isNull); // screen on
      expect(starts.last, containsAllInOrder(['--conversation', runner.sessions['agy']!]));
      final (ms3, a3) = await say('What number did I ask you to remember? Reply with just the number.');
      // ignore: avoid_print
      print('after screen off/on: $ms3 ms "$a3"');
      expect(a3, contains('4711'), reason: 'same conversation after the screen came back');

      runner.reset('agy'); // /clear
      final (_, a4) = await say('Did I ask you to remember a number in this conversation? Reply yes or no.');
      // ignore: avoid_print
      print('after /clear: "$a4"');
      expect(a4.toLowerCase(), contains('no'), reason: '/clear starts a new conversation');
      expect(starts.last, isNot(contains('--conversation')));
    } finally {
      runner.sleep();
    }
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 5)));
}
