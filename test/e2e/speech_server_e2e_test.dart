// The custom voice server (SSH) end to end: the app's ssh command, run through
// tl-exec as in Arch, against a real speech server; speech from a WAV as the mic.
// Off by default (it needs your own server and ssh access to it):
//   TL_SPEECH_E2E=1 TL_SPEECH_TARGET=<ssh target> TL_SPEECH_COMMAND=<server command> \
//   TL_SPEECH_WAV=<mono 16-bit wav of a question> [TL_SPEECH_AGENT=claude] [TL_SPEECH_OUT=<dir>] \
//   flutter test test/e2e/speech_server_e2e_test.dart
// With TL_SPEECH_AGENT=claude the answer comes from Claude Code on this computer,
// kept running and streaming as the app runs it; otherwise from a scripted reply.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';
import 'package:terminal_launcher/agent/speech_server.dart';
import 'package:terminal_launcher/core/agent_platform.dart';

final _env = Platform.environment;
final _on = _env['TL_SPEECH_E2E'] == '1';
const _tlExec = 'android/app/src/main/assets/rootfs-overlay/usr/local/libexec/tl-exec';

late Directory _home;

/// argv the way the app runs it in Arch: through tl-exec, a fresh environment.
/// (HOME is a scratch folder: tl-exec sets up the phone skill there. ssh finds
/// its config and keys by the user's passwd entry, not HOME.)
AslCommand _arch(List<String> argv) => AslCommand(
      executable: 'bash',
      arguments: ['${Directory.current.path}/$_tlExec', ...argv],
      environment: {
        'HOME': _home.path,
        'PATH': _env['PATH']!,
        'LANG': 'C.UTF-8',
        if (_env['SSH_AUTH_SOCK'] != null) 'SSH_AUTH_SOCK': _env['SSH_AUTH_SOCK']!,
      },
      workingDirectory: _home.path,
    );

/// 16-bit mono WAV to 16 kHz PCM16 LE.
Uint8List _wav16k(String path) {
  final b = File(path).readAsBytesSync();
  final d = ByteData.sublistView(b);
  var p = 12;
  var rate = 16000;
  while (p + 8 <= b.length) {
    final id = String.fromCharCodes(b.sublist(p, p + 4));
    final n = d.getUint32(p + 4, Endian.little);
    if (id == 'fmt ') rate = d.getUint32(p + 12, Endian.little);
    if (id == 'data') {
      final src = Int16List.fromList([for (var i = 0; i + 1 < n && p + 8 + i + 1 < b.length; i += 2) d.getInt16(p + 8 + i, Endian.little)]);
      final outN = src.length * 16000 ~/ rate;
      final out = Uint8List(outN * 2);
      final od = ByteData.sublistView(out);
      for (var i = 0; i < outN; i++) {
        final x = i * (src.length - 1) / (outN - 1);
        final k = x.floor();
        final f = x - k;
        final v = src[k] * (1 - f) + (k + 1 < src.length ? src[k + 1] : src[k]) * f;
        od.setInt16(i * 2, v.round(), Endian.little);
      }
      return out;
    }
    p += 8 + n + (n & 1);
  }
  throw StateError('no data in $path');
}

/// The phone's mic and speaker, simulated: the mic plays [speech] at real time
/// when told, silence otherwise; the speaker "plays" what comes at 24 kHz and
/// reports playing / not playing as the phone does.
class SimAudio implements SpeechAudioPlatform {
  final _events = StreamController<Object>.broadcast();
  final received = BytesBuilder();
  var flushes = 0;
  Timer? _mic;
  Uint8List _speech = Uint8List(0);
  int _pos = 0;
  DateTime _playsUntil = DateTime.now();
  Timer? _quiet;
  bool _playing = false;

  void say(Uint8List pcm) {
    _speech = pcm;
    _pos = 0;
  }

  @override
  Stream<Object> get speechAudioEvents => _events.stream;

  @override
  Future<bool> speechAudioStart() async {
    _mic = Timer.periodic(const Duration(milliseconds: 40), (_) {
      final chunk = Uint8List(1280);
      if (_pos < _speech.length) {
        final n = (_speech.length - _pos).clamp(0, 1280);
        chunk.setRange(0, n, _speech, _pos);
        _pos += n;
      }
      _events.add(chunk);
    });
    return true;
  }

  @override
  Future<bool> speechAudioOpus() async => false;
  @override
  Future<void> speechAudioPlayOpus(Uint8List packets) async {}

  @override
  Future<void> speechAudioPlay(Uint8List pcm) async {
    received.add(pcm);
    final now = DateTime.now();
    final start = _playsUntil.isAfter(now) ? _playsUntil : now;
    _playsUntil = start.add(Duration(microseconds: pcm.length ~/ 2 * 1000000 ~/ 24000));
    if (!_playing) {
      _playing = true;
      _events.add(true);
    }
    _quiet?.cancel();
    _quiet = Timer(_playsUntil.difference(now) + const Duration(milliseconds: 250), () {
      _playing = false;
      _events.add(false);
    });
  }

  @override
  Future<void> speechAudioFlush() async {
    flushes++;
    _quiet?.cancel();
    _playsUntil = DateTime.now();
    if (_playing) {
      _playing = false;
      _events.add(false);
    }
  }

  @override
  Future<void> speechAudioStop() async {
    _mic?.cancel();
    _quiet?.cancel();
  }
}

void _writeWav(String path, Uint8List pcm) {
  final h = ByteData(44);
  void s(int o, String t) => t.codeUnits.asMap().forEach((i, c) => h.setUint8(o + i, c));
  s(0, 'RIFF');
  h.setUint32(4, 36 + pcm.length, Endian.little);
  s(8, 'WAVEfmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, 24000, Endian.little);
  h.setUint32(28, 48000, Endian.little);
  h.setUint16(32, 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  s(36, 'data');
  h.setUint32(40, pcm.length, Endian.little);
  File(path).writeAsBytesSync([...h.buffer.asUint8List(), ...pcm]);
}

void main() {
  setUp(() => _home = Directory.systemTemp.createTempSync('tl-speech-home'));
  tearDown(() => _home.deleteSync(recursive: true));

  final target = _env['TL_SPEECH_TARGET'] ?? '';
  final command = _env['TL_SPEECH_COMMAND'] ?? '';

  test('the path to the server is binary-clean: every byte value, both ways, 1 MiB', () async {
    final argv = speechServerArgv(target, 'cat');
    final p = await startArchProcess(_arch(argv));
    final data = Uint8List.fromList(List<int>.generate(1 << 20, (i) => (i * 7 + (i >> 8)) & 0xff));
    final got = BytesBuilder();
    final done = p.stdout.forEach(got.add);
    final err = StringBuffer();
    unawaited(p.stderr.forEach((b) => err.write(String.fromCharCodes(b))));
    p.stdin.add(data);
    await p.stdin.close();
    expect(await p.exitCode.timeout(const Duration(seconds: 30)), 0, reason: '$err');
    await done;
    final back = got.takeBytes();
    expect(back.length, data.length);
    expect(back, data);
  }, skip: !_on, timeout: const Timeout(Duration(seconds: 60)));

  /// One session with the real server. [scenario]: `qa` (the WAV's question,
  /// answered and spoken), `barge` (the WAV said while a long answer plays),
  /// `stop` (voice turned off in the middle of a long answer).
  Future<void> session(String scenario) async {
    final audio = SimAudio();
    final out = _env['TL_SPEECH_OUT'];
    final useClaude = _env['TL_SPEECH_AGENT'] == 'claude';
    final work = Directory.systemTemp.createTempSync('tl-speech-agent');
    final runner = AgentRunner(
      exec: (argv) async => AslCommand(
        executable: argv.first,
        arguments: argv.sublist(1),
        environment: {'HOME': _env['HOME']!, 'PATH': _env['PATH']!, 'LANG': 'C.UTF-8'},
        workingDirectory: work.path,
      ),
    );
    final cli = const ClaudeCli().streaming();
    final events = <String>[];
    final latencies = <SpeechServerLatency>[];
    final heard = <String>[];
    final sw = Stopwatch()..start();
    void note(String s) {
      final line = '[$scenario] ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(2).padLeft(6)} $s';
      events.add(line);
      // ignore: avoid_print
      print(line);
    }

    Stream<AgentEvent> ask(String said) async* {
      if (!useClaude && said.contains('story')) {
        for (final s in const [
          'There once was a lighthouse on a rocky island. ',
          'Its keeper climbed the stairs every evening to light the lamp. ',
          'One stormy night a small boat lost its way in the fog. ',
          'The keeper rang the bell until the boat found the harbour. ',
          'In the morning the fishermen brought him bread and fresh fish.',
        ]) {
          yield AgentEvent(AgentEventKind.delta, s);
        }
        yield const AgentEvent(AgentEventKind.done, '');
        return;
      }
      if (!useClaude) {
        yield const AgentEvent(AgentEventKind.delta, 'Sure, let me look. ');
        yield const AgentEvent(AgentEventKind.delta, 'Your main drive has 24 gigabytes free, about 84% used.');
        yield const AgentEvent(AgentEventKind.done, '');
        return;
      }
      await for (final e in runner.run(cli,
          '[Voice mode: the user said this aloud and your reply will be read aloud. Answer in one to three short spoken sentences, no markdown. If the request needs work that takes more than a moment (commands, searches, files), say one short line like "Sure, give me a sec." once, at the very start, then do the work, then give the result in a sentence or two. Never say it again later in the same request, after a question, or for a quick answer. If you need something from the user, ask and stop: do nothing more until they answer. Do not run `phone say` yourself.] $said',
          deltas: true)) {
        if (e.kind == AgentEventKind.tool || e.kind == AgentEventKind.done || e.kind == AgentEventKind.error) {
          note('agent ${e.kind.name}: ${e.text}');
        }
        yield e;
      }
    }

    final voice = SpeechServerVoice(
      exec: (argv) async => _arch(argv),
      audio: audio,
      target: target,
      command: command,
      ask: ask,
      onStatus: (t) => note('status: $t'),
      onReady: (s) => note('ready (server load $s s)'),
      onUser: (t) {
        heard.add(t);
        note('heard: $t');
      },
      onLatency: (l) {
        latencies.add(l);
        note('latency: $l');
      },
      onProblem: (t) => note('problem: $t'),
      onEnded: (f) => note('ended: $f'),
    );
    if (useClaude) unawaited(runner.wake(cli)); // warm-up, as the app does
    final error = await voice.begin();
    note('begin -> $error (${sw.elapsedMilliseconds} ms)');
    expect(error, isNull);
    final speech = _wav16k(_env['TL_SPEECH_WAV']!);
    Future<void> until(bool Function() done, Duration max) async {
      final end = DateTime.now().add(max);
      while (!done() && DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    await Future<void>.delayed(const Duration(milliseconds: 300));
    var flushesBefore = 0;
    switch (scenario) {
      case 'qa':
        note('mic: the question (${(speech.length / 32000).toStringAsFixed(1)} s)');
        audio.say(speech);
        await until(() => latencies.isNotEmpty && !voice.turning && !audio._playing, const Duration(seconds: 90));
      case 'barge':
        voice.typed('Tell me a story about a lighthouse, in five sentences.');
        await until(() => audio._playing, const Duration(seconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 600));
        flushesBefore = audio.flushes;
        note('mic: talking over the answer');
        audio.say(speech);
        await until(() => audio.flushes > flushesBefore, const Duration(seconds: 8));
        note('barge: ${audio.flushes - flushesBefore} flush, ${(audio.received.length / 48000).toStringAsFixed(1)} s played');
        // The question said over it is answered next.
        await until(() => heard.isNotEmpty && !voice.turning && !audio._playing, const Duration(seconds: 60));
      case 'stop':
        voice.typed('Tell me a story about a lighthouse, in five sentences.');
        await until(() => audio._playing, const Duration(seconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        note('stopping in the middle of the answer');
    }
    final stopAt = sw.elapsedMilliseconds;
    await voice.stop();
    final stopMs = sw.elapsedMilliseconds - stopAt;
    note('ssh ended $stopMs ms after stop${voice.killed ? ' (killed)' : ' (by itself)'}');
    // A turn under way is read to its end; then the agent rests.
    await until(() => !voice.turning, const Duration(seconds: 60));
    runner.sleep();
    final pcm = audio.received.takeBytes();
    note('received ${(pcm.length / 48000).toStringAsFixed(1)} s of voice; mic sent ${(voice.sentAudioBytes / 32000).toStringAsFixed(1)} s');
    final check = _env['TL_SPEECH_CHECK'];
    var checked = 0;
    if (check != null) {
      final r = await Process.run('bash', [check]);
      checked = r.exitCode;
      note('after: ${'${r.stdout}'.trim()} (check exit ${r.exitCode})');
    }
    if (out != null) {
      _writeWav('$out/$scenario-out.wav', pcm);
      File('$out/$scenario-events.txt').writeAsStringSync('${events.join('\n')}\n');
    }
    work.deleteSync(recursive: true);
    expect(stopMs, lessThan(2000));
    expect(voice.killed, isFalse);
    expect(checked, 0, reason: 'the server freed its GPU and left no processes');
    expect(pcm.length, greaterThan(48000)); // over a second of voice
    if (scenario == 'qa') expect(latencies, isNotEmpty);
    if (scenario == 'barge') {
      expect(audio.flushes, greaterThan(flushesBefore), reason: 'barge-in');
      expect(heard, isNotEmpty);
    }
  }

  for (final s in ['qa', 'barge', 'stop']) {
    test('a real session: $s', () => session(s), skip: !_on, timeout: const Timeout(Duration(minutes: 4)));
  }

  /// A session that can't start: its message, how long it took, and nothing left open.
  Future<String?> failing(String target, String command) async {
    final audio = SimAudio();
    final sw = Stopwatch()..start();
    final voice = SpeechServerVoice(
      exec: (argv) async => _arch(argv),
      audio: audio,
      target: target,
      command: command,
      ask: (_) => const Stream.empty(),
    );
    final error = await voice.begin();
    // ignore: avoid_print
    print('[fail $target $command] ${sw.elapsedMilliseconds} ms: $error');
    expect(voice.ended, isTrue);
    return error;
  }

  test('a wrong target: ssh says it can\'t resolve it', () async {
    final e = await failing('no-such-host.invalid', 'speech-server');
    expect(e, contains('did not start'));
    expect(e, contains('no-such-host.invalid'));
  }, skip: !_on, timeout: const Timeout(Duration(seconds: 40)));

  test('an unreachable host: given up after the connect timeout, saying so', () async {
    final sw = Stopwatch()..start();
    final e = await failing(_env['TL_SPEECH_UNREACHABLE'] ?? '192.0.2.1', 'speech-server');
    expect(e, contains('did not start'));
    expect(e!.toLowerCase(), anyOf(contains('timed out'), contains('unreachable'), contains('no route')));
    expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
  }, skip: !_on, timeout: const Timeout(Duration(seconds: 40)));

  test('a missing command on the server', () async {
    final e = await failing(target, '/nonexistent/speech-server');
    expect(e, contains('did not start'));
    expect(e, anyOf(contains('/nonexistent/speech-server'), contains('No such file')));
  }, skip: !_on, timeout: const Timeout(Duration(seconds: 40)));
}
