// The custom voice server (SSH) against a REAL server, watching every frame
// both ways: the app's own SpeechServerVoice drives it (ssh through tl-exec,
// as on the phone); a tap on the process reads what the server says (frames it
// doesn't surface: greeting, ignored, audio codec) and what the phone sends.
// Off by default. One short session; it always ends with bye.
//   TL_SPEECH_OWNER_E2E=1 TL_SPEECH_TARGET=<ssh target> TL_SPEECH_COMMAND=<server command> \
//   TL_SPEECH_WAV=<mono 16-bit wav, a question> [TL_SPEECH_CHECK=<script: exit 0 when the server freed
//   its GPU and left nothing running>] [TL_SPEECH_OUT=<dir>] \
//   flutter test test/e2e/speech_server_owner_e2e_test.dart
//
// The test never asks the server to learn a voice, and speaks only synthetic
// speech (a server with an owner-voice gate refuses it: that is expected and
// reported, not a failure).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';
import 'package:terminal_launcher/agent/speech_server.dart';
import 'package:terminal_launcher/core/agent_platform.dart';

final _env = Platform.environment;
final _on = _env['TL_SPEECH_OWNER_E2E'] == '1';
const _tlExec = 'android/app/src/main/assets/rootfs-overlay/usr/local/libexec/tl-exec';
late Directory _home;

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

Uint8List _wav16k(String path) {
  final b = File(path).readAsBytesSync();
  final d = ByteData.sublistView(b);
  var p = 12;
  while (p + 8 <= b.length) {
    final id = String.fromCharCodes(b.sublist(p, p + 4));
    final n = d.getUint32(p + 4, Endian.little);
    if (id == 'fmt ') expect(d.getUint32(p + 12, Endian.little), 16000, reason: 'a 16 kHz wav');
    if (id == 'data') return Uint8List.fromList(b.sublist(p + 8, p + 8 + n));
    p += 8 + n + (n & 1);
  }
  throw StateError('no data in $path');
}

/// Frames seen on the wire, one direction.
class _Wire {
  _Wire(this.name);
  final String name;
  final decoder = FrameDecoder();
  final json = <Map<String, Object?>>[];
  final jsonAt = <int>[];
  var audioFrames = 0;
  var opusFrames = 0;
  var opusPackets = 0;
  var badOpus = 0;
  var audioBytes = 0;
  var allZeroAudioFrames = 0;
  final sw = Stopwatch()..start();

  void add(List<int> bytes) {
    for (final f in decoder.add(bytes)) {
      switch (f.kind) {
        case frameJson:
          json.add(jsonDecode(utf8.decode(f.payload)) as Map<String, Object?>);
          jsonAt.add(sw.elapsedMilliseconds);
        case frameAudio:
          audioFrames++;
          audioBytes += f.payload.length;
          if (f.payload.every((b) => b == 0)) allZeroAudioFrames++;
        case frameOpus:
          opusFrames++;
          // id (u32) then packets, each a u16 LE length and the packet.
          final d = ByteData.sublistView(f.payload);
          var i = 4;
          while (i + 2 <= f.payload.length) {
            final n = d.getUint16(i, Endian.little);
            if (n == 0 || i + 2 + n > f.payload.length) {
              badOpus++;
              break;
            }
            opusPackets++;
            i += 2 + n;
          }
      }
    }
  }

  Iterable<String> get types => json.map((m) => '${m['type']}');
}

/// The real ssh process with both directions tapped.
class _Tap implements Process {
  _Tap(this._p, this.down, this.up) {
    final c = StreamController<List<int>>();
    stdin = IOSink(c);
    unawaited(_p.stdin.addStream(c.stream.map((b) {
      up.add(b);
      return b;
    })).then((_) => _p.stdin.close(), onError: (_) {}));
  }
  final Process _p;
  final _Wire down;
  final _Wire up;
  @override
  late final IOSink stdin;
  @override
  late final Stream<List<int>> stdout = _p.stdout.map((b) {
    down.add(b);
    return b;
  });
  @override
  Stream<List<int>> get stderr => _p.stderr;
  @override
  Future<int> get exitCode => _p.exitCode;
  @override
  int get pid => _p.pid;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => _p.kill(signal);
}

/// The phone's audio with Opus on: the mic plays [say] at real time, the
/// speaker counts what arrives and reports playing as the phone does.
class _Audio implements SpeechAudioPlatform {
  final _events = StreamController<Object>.broadcast();
  Timer? _mic;
  Uint8List _speech = Uint8List(0);
  int _pos = 0;
  var opusCalls = 0;
  var flushes = 0;
  var stops = 0;
  bool playing = false;
  Timer? _quiet;

  void say(Uint8List pcm) {
    _speech = pcm;
    _pos = 0;
  }

  bool get saying => _pos < _speech.length;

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
  Future<bool> speechAudioOpus() async => true;
  @override
  Future<void> speechAudioPlayOpus(Uint8List packets) async {
    opusCalls++;
    if (!playing) {
      playing = true;
      _events.add(true);
    }
    _quiet?.cancel();
    _quiet = Timer(const Duration(milliseconds: 700), () {
      playing = false;
      _events.add(false);
    });
  }

  @override
  Future<void> speechAudioPlay(Uint8List pcm) => speechAudioPlayOpus(pcm);
  @override
  Future<void> speechAudioFlush() async {
    flushes++;
    _quiet?.cancel();
    if (playing) {
      playing = false;
      _events.add(false);
    }
  }

  @override
  Future<void> speechAudioStop() async {
    stops++;
    _mic?.cancel();
    _quiet?.cancel();
  }
}

void main() {
  setUp(() => _home = Directory.systemTemp.createTempSync('tl-speech-home'));
  tearDown(() => _home.deleteSync(recursive: true));

  test('real server: Opus hello and greet-wait, greeting after the agent, mute sends silence, speech, TTS back, barge, clean end', () async {
    final target = _env['TL_SPEECH_TARGET']!;
    final command = _env['TL_SPEECH_COMMAND']!;
    final speech = _wav16k(_env['TL_SPEECH_WAV']!);
    final down = _Wire('server');
    final up = _Wire('phone');
    final audio = _Audio();
    final log = <String>[];
    final sw = Stopwatch()..start();
    void note(String s) {
      final line = '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(2).padLeft(6)} $s';
      log.add(line);
      // ignore: avoid_print
      print(line);
    }

    final heard = <String>[];
    final agentUp = Completer<Object?>();
    var agentUpAt = -1;
    Stream<AgentEvent> ask(String said) async* {
      note('agent asked: $said');
      if (said.contains('story')) {
        for (final s in const [
          'There once was a lighthouse on a rocky island. ',
          'Its keeper climbed the stairs every evening to light the lamp. ',
          'One stormy night a small boat lost its way in the fog. ',
          'The keeper rang the bell until the boat found the harbour. ',
        ]) {
          yield AgentEvent(AgentEventKind.delta, s);
        }
      } else {
        yield const AgentEvent(AgentEventKind.delta, 'This is the end to end test. ');
        yield const AgentEvent(AgentEventKind.delta, 'The answer comes back as speech.');
      }
      yield const AgentEvent(AgentEventKind.done, '');
    }

    final voice = SpeechServerVoice(
      exec: (argv) async => _arch(argv),
      start: (c) async => _Tap(await startArchProcess(c), down, up),
      audio: audio,
      target: target,
      command: command,
      ask: ask,
      agentReady: agentUp.future,
      onStatus: (t) => note('status: $t'),
      onReady: (s) => note('ready (load $s s)'),
      onUser: (t) {
        heard.add(t);
        note('heard: $t');
      },
      onProblem: (t) => note('problem: $t'),
      onEnded: (f) => note('ended: $f'),
    );
    Future<void> until(bool Function() done, Duration max) async {
      final end = DateTime.now().add(max);
      while (!done() && DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    // The agent "warms up" for 2 s: the greeting must wait for it.
    Timer(const Duration(seconds: 2), () {
      agentUpAt = sw.elapsedMilliseconds;
      note('agent ready');
      agentUp.complete(null);
    });
    final results = <String, Object?>{};
    try {
      final error = await voice.begin();
      note('begin -> $error');
      expect(error, isNull);
      final hello = up.json.first;
      note('hello sent: $hello');
      expect(hello['type'], 'hello');
      expect(hello['audio'], ['opus']);
      expect(hello['greet'], 'wait');
      await until(() => down.types.contains('greeting') || down.types.contains('ready'), const Duration(seconds: 30));
      await until(() => up.types.contains('greet'), const Duration(seconds: 10));
      final codec = down.json.firstWhere((m) => m['type'] == 'audio', orElse: () => const {})['codec'];
      results['codec'] = codec;
      expect(codec, 'opus');
      final greetAt = down.jsonAt[down.types.toList().indexOf('greeting')];
      results['greeting after agent ready (ms)'] = greetAt - agentUpAt;
      expect(greetAt, greaterThanOrEqualTo(agentUpAt), reason: 'the server held its greeting');
      await until(() => voice.ready, const Duration(seconds: 60));
      expect(voice.ready, isTrue);
      await until(() => !audio.playing, const Duration(seconds: 15));
      final greetingPackets = down.opusPackets;
      results['greeting opus packets'] = greetingPackets;
      expect(greetingPackets, greaterThan(10), reason: 'the greeting came back as Opus speech');
      expect(down.badOpus, 0);

      // Muted: the question is said into the mic, but only silence leaves the phone.
      final zeroBefore = up.allZeroAudioFrames;
      final framesBefore = up.audioFrames;
      final muteMark = down.json.length;
      voice.mute(true);
      note('muted; saying the question into the mic');
      audio.say(speech);
      await until(() => !audio.saying, const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(seconds: 2));
      final mutedFrames = up.audioFrames - framesBefore;
      final mutedZero = up.allZeroAudioFrames - zeroBefore;
      results['muted: mic frames sent / all-zero'] = '$mutedFrames / $mutedZero';
      expect(mutedFrames, greaterThan(20));
      expect(mutedZero, mutedFrames, reason: 'nothing the user says leaves the phone while muted');
      expect(up.json.where((m) => m['type'] == 'mute').last, {'type': 'mute', 'on': true});
      final eventsWhileMuted = down.json.sublist(muteMark);
      results['server events while muted'] = eventsWhileMuted.map((m) => m['type']).toList();
      expect(eventsWhileMuted.where((m) => m['type'] == 'speech' || m['type'] == 'transcript'), isEmpty);
      expect(voice.ended, isFalse, reason: 'mute keeps the call up');

      // Unmuted: the same question. A gate that knows the owner's voice refuses it
      // ("ignored"); otherwise it is transcribed and answered.
      voice.mute(false);
      final mark = down.json.length;
      note('unmuted; saying the question');
      audio.say(speech);
      await until(
        () => down.json.skip(mark).any((m) => m['type'] == 'ignored' || m['type'] == 'transcript'),
        const Duration(seconds: 20),
      );
      final reaction = down.json.skip(mark).map((m) => m['type'] == 'ignored' ? 'ignored(${m['reason']}, ${m['score']})' : '${m['type']}').toList();
      results['server reaction to the speech'] = reaction;
      expect(reaction.any((t) => t == 'speech' || t.startsWith('ignored') || t == 'transcript'), isTrue,
          reason: 'the server heard speech (VAD) and either refused or transcribed it');
      if (heard.isNotEmpty) {
        results['ASR text'] = heard.join(' | ');
        await until(() => !voice.turning && !audio.playing, const Duration(seconds: 40));
      }

      // TTS back: a typed line is answered and spoken as Opus.
      final packetsBefore = down.opusPackets;
      voice.typed('say something short');
      await until(() => audio.playing, const Duration(seconds: 20));
      await until(() => !voice.turning && !audio.playing, const Duration(seconds: 40));
      results['tts opus packets for a typed answer'] = down.opusPackets - packetsBefore;
      expect(down.opusPackets - packetsBefore, greaterThan(50), reason: 'over a second of speech');
      expect(up.types, containsAll(['delta', 'flush']));

      // Barge: talk over a long answer.
      voice.typed('Tell me a story about a lighthouse.');
      await until(() => audio.playing, const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final flushes = audio.flushes;
      final bargeMark = down.json.length;
      note('talking over the story');
      audio.say(speech);
      await until(() => audio.flushes > flushes, const Duration(seconds: 8));
      results['barge'] = down.json.skip(bargeMark).map((m) => m['type']).toList();
      results['barge flushed playback'] = audio.flushes > flushes;
    } finally {
      final stopAt = sw.elapsedMilliseconds;
      await voice.stop();
      results['ssh ended after stop (ms)'] = sw.elapsedMilliseconds - stopAt;
      results['killed'] = voice.killed;
      note('stopped');
    }
    expect(up.types.last, 'bye');
    expect(voice.killed, isFalse);
    expect(audio.stops, greaterThan(0));
    final check = _env['TL_SPEECH_CHECK'];
    if (check != null) {
      await Future<void>.delayed(const Duration(seconds: 3));
      final r = await Process.run('bash', [check]);
      results['after (check)'] = '${r.stdout}'.trim();
      note('check: ${'${r.stdout}'.trim()} ${'${r.stderr}'.trim()}');
      expect(r.exitCode, 0, reason: 'the server freed its GPU and left nothing running');
    }
    results['server events'] = down.types.toList();
    results['phone json'] = up.types.toList();
    final report = const JsonEncoder.withIndent('  ').convert(results);
    // ignore: avoid_print
    print(report);
    final out = _env['TL_SPEECH_OUT'];
    if (out != null) {
      File('$out/owner-e2e.json').writeAsStringSync(report);
      File('$out/owner-e2e.log').writeAsStringSync('${log.join('\n')}\n');
    }
  }, skip: !_on, timeout: const Timeout(Duration(minutes: 3)));
}
