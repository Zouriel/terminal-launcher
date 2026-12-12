import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/speech_server.dart';
import 'package:terminal_launcher/core/agent_platform.dart';

/// ssh running a speech server: what the phone writes is decoded into
/// [frames]; the test plays the server with [json], [audio] and [raw].
class ServerProcess implements Process {
  ServerProcess({this.exitOnClose = true}) {
    _input.stream.listen((b) {
      for (final f in _decoder.add(b)) {
        frames.add(f);
      }
    }, onDone: () {
      inputClosed = true;
      if (exitOnClose) exit(0);
    });
  }

  final bool exitOnClose;
  final _decoder = FrameDecoder();
  final frames = <SpeechFrame>[];
  bool inputClosed = false;
  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final _input = StreamController<List<int>>();
  final _exit = Completer<int>();
  final killed = <ProcessSignal>[];

  List<Map<String, Object?>> get messages => [for (final f in frames) if (f.kind == frameJson) f.json!];
  List<String> get types => [for (final m in messages) '${m['type']}'];
  List<Uint8List> get mic => [for (final f in frames) if (f.kind == frameAudio) f.payload];

  void json(Map<String, Object?> m) => raw(encodeJsonFrame(m));
  void audio(int id, List<int> pcm) {
    final p = Uint8List(4 + pcm.length);
    ByteData.sublistView(p).setUint32(0, id, Endian.little);
    p.setRange(4, p.length, pcm);
    raw(encodeFrame(frameAudio, p));
  }

  void raw(List<int> bytes) {
    if (!_out.isClosed) _out.add(bytes);
  }

  void err(String line) => _err.add(utf8.encode('$line\n'));

  void exit(int code) {
    if (_exit.isCompleted) return;
    _out.close();
    _err.close();
    _exit.complete(code);
  }

  bool get exited => _exit.isCompleted;

  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  late final IOSink stdin = IOSink(_input);
  @override
  int get pid => 4;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed.add(signal);
    if (signal == ProcessSignal.sigkill) exit(-9);
    return true;
  }
}

class FakeAudio implements SpeechAudioPlatform {
  final events = StreamController<Object>.broadcast();
  final played = <List<int>>[];
  var flushes = 0;
  var started = 0;
  var stopped = 0;
  bool opens = true;

  @override
  Stream<Object> get speechAudioEvents => events.stream;
  @override
  Future<bool> speechAudioStart() async {
    started++;
    return opens;
  }

  @override
  Future<void> speechAudioPlay(Uint8List pcm) async => played.add(pcm.toList());
  bool opus = false;
  final playedOpus = <List<int>>[];
  @override
  Future<bool> speechAudioOpus() async => opus;
  @override
  Future<void> speechAudioPlayOpus(Uint8List packets) async => playedOpus.add(packets.toList());
  @override
  Future<void> speechAudioFlush() async => flushes++;
  @override
  Future<void> speechAudioStop() async => stopped++;
}

/// The agent, scripted: each call to [ask] returns the next turn's events,
/// delivered as the test releases them.
class FakeAgent {
  final asked = <String>[];
  final turns = <StreamController<AgentEvent>>[];

  Stream<AgentEvent> ask(String said) {
    asked.add(said);
    final c = StreamController<AgentEvent>();
    turns.add(c);
    return c.stream;
  }
}

AslCommand _cmd(List<String> argv) => AslCommand(executable: argv.first, arguments: argv.sublist(1), environment: const {}, workingDirectory: '/');

Future<void> _settle([int ms = 5]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  group('frames', () {
    test('round trip, in pieces of any size, several in one chunk', () {
      final a = encodeJsonFrame({'type': 'transcript', 'text': 'how much disk is free?'});
      final pcm = List<int>.generate(1000, (i) => i & 0xff);
      final b = encodeFrame(frameAudio, pcm);
      final empty = encodeFrame(frameJson, const []);
      final all = [...a, ...b, ...empty, ...a];
      for (final size in [1, 2, 5, 7, 64, all.length]) {
        final d = FrameDecoder();
        final out = <SpeechFrame>[];
        for (var i = 0; i < all.length; i += size) {
          out.addAll(d.add(all.sublist(i, i + size > all.length ? all.length : i + size)));
        }
        expect(out.length, 4, reason: 'size $size');
        expect(out[0].json, {'type': 'transcript', 'text': 'how much disk is free?'});
        expect(out[1].kind, frameAudio);
        expect(out[1].payload, pcm);
        expect(out[2].payload, isEmpty);
        expect(out[3].json!['type'], 'transcript');
        expect(d.pending, 0);
      }
    });

    test('the header is kind then a little-endian length', () {
      expect(encodeFrame(frameAudio, [1, 2, 3]), [0x41, 3, 0, 0, 0, 1, 2, 3]);
      expect(encodeFrame(frameJson, List.filled(258, 0)).sublist(0, 5), [0x4A, 2, 1, 0, 0]);
    });

    test('all 256 byte values pass unchanged', () {
      final bytes = List<int>.generate(256 * 4, (i) => i % 256);
      expect(FrameDecoder().add(encodeFrame(frameAudio, bytes)).single.payload, bytes);
    });

    test('text that isn\'t the protocol (a login message) is an error that quotes it', () {
      expect(
        () => FrameDecoder().add(utf8.encode('Welcome to my server!\n')),
        throwsA(isA<SpeechProtocolError>().having((e) => e.message, 'message', contains('Welcome to my server'))),
      );
    });

    test('a frame bigger than 16 MiB is refused before it is read', () {
      final h = Uint8List(5)..[0] = frameAudio;
      ByteData.sublistView(h).setUint32(1, maxFrameBytes + 1, Endian.little);
      expect(() => FrameDecoder().add(h), throwsA(isA<SpeechProtocolError>()));
    });
  });

  group('ssh command', () {
    test('targets: alias, user@host, ports, IPv6', () {
      expect(sshDestination('myserver'), ['myserver']);
      expect(sshDestination(' me@box.local '), ['me@box.local']);
      expect(sshDestination('me@box:2222'), ['-p', '2222', 'me@box']);
      expect(sshDestination('box:22'), ['-p', '22', 'box']);
      expect(sshDestination('me@[fd00::1]:2200'), ['-p', '2200', 'me@fd00::1']);
      expect(sshDestination('fd00::1'), ['fd00::1']);
    });

    test('targets that would be options, have spaces, no host or a bad port are refused', () {
      for (final bad in ['', '  ', '-oProxyCommand=x', 'me@host extra', 'me@:22', 'box:0', 'box:70000', 'box:x']) {
        expect(() => sshDestination(bad), throwsFormatException, reason: bad);
      }
    });

    test('no terminal, never a password prompt, keep-alives; host keys left to the user\'s config', () {
      final argv = speechServerArgv('me@box:2222', '  ~/bin/speech-server --stdio ');
      expect(argv.first, 'ssh');
      expect(argv, containsAllInOrder(['-T', '-o', 'BatchMode=yes', '-o', 'ServerAliveInterval=5', '-o', 'ServerAliveCountMax=3']));
      expect(argv.join(' '), isNot(contains('StrictHostKeyChecking')));
      expect(argv.join(' '), isNot(contains('UserKnownHostsFile')));
      expect(argv.sublist(argv.length - 4), ['-p', '2222', 'me@box', '~/bin/speech-server --stdio']);
    });

    test('there is no default command', () {
      expect(() => speechServerArgv('box', ''), throwsFormatException);
      expect(() => speechServerArgv('', 'x'), throwsFormatException);
    });
  });

  group('session', () {
    late ServerProcess server;
    late FakeAudio audio;
    late FakeAgent agent;
    late List<String> log;
    late List<String?> ended;
    late List<SpeechServerLatency> latencies;
    late List<List<String>> argvs;

    SpeechServerVoice make({
      Duration idle = const Duration(minutes: 10),
      Duration grace = const Duration(milliseconds: 1500),
      Duration readyTimeout = const Duration(seconds: 5),
      Duration stillWorkingAfter = const Duration(seconds: 12),
      Future<Object?>? agentReady,
      bool Function()? keepAwake,
    }) =>
        SpeechServerVoice(
          exec: (argv) async {
            argvs.add(argv);
            return _cmd(argv);
          },
          start: (_) async => server,
          audio: audio,
          target: 'me@box',
          command: 'speech-server',
          ask: agent.ask,
          onStatus: (t) => log.add('status: $t'),
          onUser: (t) => log.add('user: $t'),
          onReady: (_) => log.add('ready'),
          onProblem: (t) => log.add('problem: $t'),
          onLatency: latencies.add,
          onEnded: ended.add,
          idleTimeout: idle,
          stopGrace: grace,
          readyTimeout: readyTimeout,
          stillWorkingAfter: stillWorkingAfter,
          agentReady: agentReady,
          keepAwake: keepAwake,
        );

    Future<SpeechServerVoice> ready({Duration idle = const Duration(minutes: 10), bool Function()? keepAwake}) async {
      final v = make(idle: idle, keepAwake: keepAwake);
      final begun = v.begin();
      await _settle();
      server.json({'type': 'status', 'text': 'loading'});
      server.json({'type': 'ready', 'load_s': 4.6});
      expect(await begun, isNull);
      return v;
    }

    setUp(() {
      server = ServerProcess();
      audio = FakeAudio();
      agent = FakeAgent();
      log = [];
      ended = [];
      latencies = [];
      argvs = [];
    });

    test('starts ssh with the target and command, opens the audio, is ready when the server says so', () async {
      final v = make();
      var done = false;
      final begun = v.begin().then((e) {
        done = true;
        return e;
      });
      await _settle();
      expect(argvs.single.sublist(argvs.single.length - 2), ['me@box', 'speech-server']);
      expect(audio.started, 1);
      expect(done, isFalse);
      // The mic isn't sent before ready (the server drops it anyway).
      audio.events.add(Uint8List(1280));
      server.json({'type': 'greeting'});
      server.audio(0, [1, 2, 3, 4]);
      await _settle();
      expect(server.mic, isEmpty);
      expect(audio.played, [
        [1, 2, 3, 4]
      ]);
      server.json({'type': 'ready', 'load_s': 4.6});
      expect(await begun, isNull);
      expect(v.ready, isTrue);
      audio.events.add(Uint8List.fromList(List.filled(1280, 7)));
      await _settle();
      expect(server.mic.single, List.filled(1280, 7));
      expect(v.sentAudioBytes, 1280);
    });

    test('a transcript goes to the agent; its words stream to the server and the turn ends with a flush', () async {
      await ready();
      server.json({'type': 'transcript', 'text': 'how much disk is free?', 'end_ms': 105});
      await _settle();
      expect(log, contains('user: how much disk is free?'));
      expect(agent.asked, ['how much disk is free?']);
      final t = agent.turns.single;
      t.add(const AgentEvent(AgentEventKind.delta, 'Let me '));
      t.add(const AgentEvent(AgentEventKind.delta, 'check.'));
      t.add(const AgentEvent(AgentEventKind.text, 'Let me check.')); // the runner's joined copy: not sent again
      t.add(const AgentEvent(AgentEventKind.tool, 'Bash: df -h'));
      t.add(const AgentEvent(AgentEventKind.delta, 'You have 24 GB free.'));
      await _settle();
      // The reply's first audio (a new utterance id): latency is measured.
      server.json({'type': 'say_start', 'id': 1, 'text': 'Let me check.'});
      server.audio(1, [9, 9]);
      t.add(const AgentEvent(AgentEventKind.done, 'You have 24 GB free.'));
      await t.close();
      await _settle();
      final sent = [for (final m in server.messages) if (m['type'] == 'delta' || m['type'] == 'flush') m];
      expect(sent, [
        {'type': 'delta', 'text': 'Let me '},
        {'type': 'delta', 'text': 'check.'},
        {'type': 'flush'},
        {'type': 'delta', 'text': 'You have 24 GB free.'},
        {'type': 'flush'},
      ]);
      expect(audio.played.last, [9, 9]);
      expect(latencies.single.endMs, 105);
      expect(latencies.single.audioMs, greaterThanOrEqualTo(latencies.single.agentMs));
    });

    test('latency is measured when the answer\'s audio comes after the agent is done', () async {
      await ready();
      server.json({'type': 'transcript', 'text': 'hi', 'end_ms': 90});
      await _settle();
      agent.turns.single.add(const AgentEvent(AgentEventKind.delta, 'Hello.'));
      agent.turns.single.add(const AgentEvent(AgentEventKind.done, ''));
      await agent.turns.single.close();
      await _settle();
      expect(latencies, isEmpty);
      server.audio(1, [1, 2]);
      await _settle();
      expect(latencies.single.endMs, 90);
      server.audio(1, [3, 4]);
      await _settle();
      expect(latencies, hasLength(1)); // once per answer
    });

    test('barge: playback stops at once, the rest of that utterance and of the answer is dropped', () async {
      await ready();
      server.json({'type': 'transcript', 'text': 'tell me a long story'});
      await _settle();
      final t = agent.turns.single;
      t.add(const AgentEvent(AgentEventKind.delta, 'Once upon a time. '));
      await _settle();
      server.json({'type': 'say_start', 'id': 1, 'text': 'Once upon a time.'});
      server.audio(1, [1, 1]);
      server.json({'type': 'say_start', 'id': 2, 'text': 'There was'});
      await _settle();
      server.json({'type': 'barge'});
      server.audio(1, [2, 2]); // still in the pipe: dropped
      server.audio(2, [3, 3]); // started before the barge: dropped
      await _settle();
      expect(audio.flushes, 1);
      expect(audio.played, [
        [1, 1]
      ]);
      t.add(const AgentEvent(AgentEventKind.delta, 'a dragon.'));
      t.add(const AgentEvent(AgentEventKind.done, ''));
      await t.close();
      await _settle();
      expect(server.messages.where((m) => m['type'] == 'delta').map((m) => m['text']), ['Once upon a time. ']);
      expect(server.types, isNot(contains('flush')));
      // The next answer is heard again.
      server.json({'type': 'transcript', 'text': 'stop that, what time is it?'});
      await _settle();
      agent.turns.last.add(const AgentEvent(AgentEventKind.delta, 'Noon.'));
      await _settle();
      server.audio(3, [4, 4]);
      await _settle();
      expect(audio.played.last, [4, 4]);
      expect(server.messages.last, {'type': 'delta', 'text': 'Noon.'});
    });

    test('a barge during the greeting drops the greeting', () async {
      final v = make();
      final begun = v.begin();
      await _settle();
      server.json({'type': 'barge'});
      server.audio(0, [5, 5]);
      server.json({'type': 'ready'});
      expect(await begun, isNull);
      await _settle();
      expect(audio.played, isEmpty);
    });

    test('what is said while the agent works waits, then goes in one turn', () async {
      await ready();
      server.json({'type': 'transcript', 'text': 'open the camera'});
      await _settle();
      server.json({'type': 'transcript', 'text': 'and take a photo'});
      server.json({'type': 'transcript', 'text': 'with the flash'});
      await _settle();
      expect(agent.asked, ['open the camera']);
      agent.turns[0].add(const AgentEvent(AgentEventKind.done, 'Done.'));
      await agent.turns[0].close();
      await _settle();
      expect(agent.asked, ['open the camera', 'and take a photo\nwith the flash']);
    });

    test('phone ask while the agent works: the question is said, the next thing heard answers it', () async {
      final v = await ready();
      server.json({'type': 'transcript', 'text': 'send mom the photo'});
      await _settle();
      // The agent's turn runs `phone ask` and waits on it.
      final answer = v.askUser('Which photo, the beach or the dinner?');
      await _settle();
      expect(server.messages.last, {'type': 'say', 'text': 'Which photo, the beach or the dinner?'});
      expect(v.askUser('a second question at once'), completion(isNull));
      server.json({'type': 'transcript', 'text': 'the beach one'});
      expect(await answer, 'the beach one');
      // The answer went to the question, not to the agent as a new turn.
      expect(agent.asked, ['send mom the photo']);
      // After it, speech is a turn again.
      agent.turns[0].add(const AgentEvent(AgentEventKind.done, 'Sent.'));
      await agent.turns[0].close();
      server.json({'type': 'transcript', 'text': 'thanks'});
      await _settle();
      expect(agent.asked, ['send mom the photo', 'thanks']);
    });

    test('phone ask: no answer when the voice ends first', () async {
      final v = await ready();
      final answer = v.askUser('Which one?');
      await _settle();
      await v.stop();
      expect(await answer, isNull);
    });

    test('an agent that doesn\'t stream: each thing it says is spoken whole', () async {
      await ready();
      server.json({'type': 'transcript', 'text': 'hi'});
      await _settle();
      final t = agent.turns.single;
      t.add(const AgentEvent(AgentEventKind.text, 'Hello.'));
      t.add(const AgentEvent(AgentEventKind.tool, 'Bash: date'));
      t.add(const AgentEvent(AgentEventKind.text, 'It is noon.'));
      t.add(const AgentEvent(AgentEventKind.done, 'It is noon.'));
      await t.close();
      await _settle();
      expect([for (final m in server.messages) if (m['type'] == 'delta' || m['type'] == 'flush') m], [
        {'type': 'delta', 'text': 'Hello.'},
        {'type': 'flush'},
        {'type': 'delta', 'text': 'It is noon.'},
        {'type': 'flush'},
      ]);
    });

    test('only a final answer (a user\'s own agent): it is spoken; an error is said', () async {
      await ready();
      server.json({'type': 'transcript', 'text': 'hi'});
      await _settle();
      agent.turns[0].add(const AgentEvent(AgentEventKind.done, 'Hello there.'));
      await agent.turns[0].close();
      await _settle();
      server.json({'type': 'transcript', 'text': 'again'});
      await _settle();
      agent.turns[1].add(const AgentEvent(AgentEventKind.error, 'claude failed: rate limited'));
      await agent.turns[1].close();
      await _settle();
      final m = server.messages.where((m) => m['type'] != 'playback').toList();
      expect(m, containsAllInOrder([
        {'type': 'delta', 'text': 'Hello there.'},
        {'type': 'flush'},
        {'type': 'say', 'text': 'Sorry, claude failed: rate limited'},
      ]));
    });

    test('the speaker\'s state goes to the server', () async {
      await ready();
      audio.events.add(true);
      audio.events.add(true);
      audio.events.add(false);
      await _settle();
      expect([for (final m in server.messages) if (m['type'] == 'playback') m['active']], [true, false]);
    });

    test('"stop" cuts the speech without asking the agent; "goodbye" ends the session', () async {
      final v = await ready();
      server.json({'type': 'transcript', 'text': 'Stop.'});
      await _settle();
      expect(server.types, contains('cut'));
      expect(audio.flushes, 1);
      expect(agent.asked, isEmpty);
      server.json({'type': 'transcript', 'text': 'Goodbye!'});
      await _settle(20);
      expect(server.types.last, 'bye');
      expect(server.inputClosed, isTrue);
      expect(v.ended, isTrue);
      expect(ended, [null]);
    });

    test('stop: bye, input closed, no signal when ssh ends by itself', () async {
      final v = await ready();
      await v.stop();
      expect(server.types.last, 'bye');
      expect(server.inputClosed, isTrue);
      expect(server.killed, isEmpty);
      expect(audio.stopped, 1);
      expect(ended, [null]);
    });

    test('stop: the server complaining as it winds down is not shown as a problem', () async {
      server = ServerProcess(exitOnClose: false);
      final v = make();
      final begun = v.begin();
      await _settle();
      server.json({'type': 'ready'});
      await begun;
      final stopping = v.stop();
      await _settle();
      server.json({'type': 'error', 'message': 'engine problem'});
      server.exit(0);
      await stopping;
      expect(log.where((l) => l.startsWith('problem')), isEmpty);
      expect(ended, [null]);
    });

    test('stop: ssh that lingers is killed, all within 2 s', () async {
      server = ServerProcess(exitOnClose: false);
      final v = make(grace: const Duration(milliseconds: 300));
      final begun = v.begin();
      await _settle();
      server.json({'type': 'ready'});
      await begun;
      final sw = Stopwatch()..start();
      await v.stop();
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      expect(server.killed, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
      expect(server.exited, isTrue);
    });

    test('ssh fails to connect: the reason from its stderr, and it\'s over', () async {
      final v = make();
      final begun = v.begin();
      await _settle();
      server.err('ssh: connect to host box port 22: Connection timed out');
      server.exit(255);
      final error = await begun;
      expect(error, 'the voice server did not start: ssh: connect to host box port 22: Connection timed out');
      expect(audio.stopped, 1);
      expect(ended, isEmpty); // begin() says why instead
      expect(v.ended, isTrue);
    });

    test('an unknown host key is not accepted: ssh says so and that is shown', () async {
      final begun = make().begin();
      await _settle();
      server.err('Host key verification failed.');
      server.exit(255);
      expect(await begun, contains('Host key verification failed.'));
    });

    test('the server\'s own error before ready is the reason', () async {
      final begun = make().begin();
      await _settle();
      server.json({'type': 'error', 'message': 'already serving another call'});
      server.exit(1);
      expect(await begun, 'the voice server did not start: already serving another call');
    });

    test('no such command on the server (exit 127)', () async {
      final begun = make().begin();
      await _settle();
      server.exit(127);
      expect(await begun, contains('has no speech-server in its PATH: give its full path'));
    });

    test('a login message on the server\'s output: refused, quoting it', () async {
      final begun = make().begin();
      await _settle();
      server.raw(utf8.encode('Last login: Mon from somewhere\n'));
      final error = await begun;
      expect(error, contains('sent text instead of the voice protocol'));
      expect(error, contains('Last login'));
      expect(server.types, contains('bye'));
    });

    test('no ready in time: given up, ssh ended', () async {
      final v = make(readyTimeout: const Duration(milliseconds: 100));
      expect(await v.begin(), contains('did not start in'));
      expect(server.inputClosed, isTrue);
    });

    test('the mic doesn\'t open: ssh is ended', () async {
      audio.opens = false;
      expect(await make().begin(), contains('microphone'));
      expect(server.inputClosed, isTrue);
    });

    test('ssh drops after ready: the session ends with the reason', () async {
      await ready();
      server.err('Timeout, server box not responding.');
      server.exit(255);
      await _settle(20);
      expect(ended, ['Timeout, server box not responding.']);
      expect(audio.stopped, 1);
    });

    test('idle: nothing said for the timeout ends the session (not while the agent works)', () async {
      final v = await ready(idle: const Duration(milliseconds: 200));
      server.json({'type': 'transcript', 'text': 'do a long task'});
      await _settle(400);
      expect(v.ended, isFalse); // the agent is still working
      agent.turns.single.add(const AgentEvent(AgentEventKind.done, ''));
      await agent.turns.single.close();
      await _settle(500);
      expect(v.ended, isTrue);
      expect(server.types.last, 'bye');
      expect(log.last, contains('voice off'));
    });

    test('Opus: offered first thing when the phone can play it; its frames go to the Opus player', () async {
      audio.opus = true;
      final v = make();
      final begun = v.begin();
      await _settle();
      expect(server.messages.first, {
        'type': 'hello',
        'audio': ['opus']
      });
      final id = ByteData(4)..setUint32(0, 0, Endian.little);
      server.raw(encodeFrame(frameOpus, [...id.buffer.asUint8List(), 3, 0, 9, 8, 7]));
      server.audio(0, [1, 2]); // a server that ignored the offer still plays
      server.json({'type': 'ready', 'load_s': 1});
      expect(await begun, isNull);
      await _settle();
      expect(audio.playedOpus, [
        [3, 0, 9, 8, 7]
      ]);
      expect(audio.played, [
        [1, 2]
      ]);
      await v.stop();
    });

    test('the greeting waits for the agent: hello asks the server to hold it, greet when the agent is up', () async {
      final warm = Completer<Object?>();
      final v = make(agentReady: warm.future);
      final begun = v.begin();
      await _settle();
      expect(server.messages.first, {'type': 'hello', 'greet': 'wait'});
      server.json({'type': 'ready'});
      expect(await begun, isNull);
      await _settle();
      expect(server.types, isNot(contains('greet')));
      warm.complete(null);
      await _settle();
      expect(server.types.where((t) => t == 'greet'), hasLength(1));
      await v.stop();
    });

    test('no Opus on the phone: no hello, PCM as before', () async {
      await ready();
      expect(server.types, isNot(contains('hello')));
    });

    test('a step before any words: a short "one sec" is said once; after words, nothing extra', () async {
      await ready();
      server.json({'type': 'transcript', 'text': 'check the weather'});
      await _settle();
      final t = agent.turns.single;
      t.add(const AgentEvent(AgentEventKind.tool, 'WebSearch: weather'));
      t.add(const AgentEvent(AgentEventKind.tool, 'WebFetch: forecast'));
      await _settle();
      final says = [for (final m in server.messages) if (m['type'] == 'say') m['text']];
      expect(says, hasLength(1));
      expect(SpeechServerVoice.acks, contains(says.single));
      t.add(const AgentEvent(AgentEventKind.delta, 'Sunny, thirty degrees.'));
      t.add(const AgentEvent(AgentEventKind.done, ''));
      await t.close();
      await _settle();
      server.json({'type': 'transcript', 'text': 'and tomorrow?'});
      await _settle();
      final t2 = agent.turns.last;
      t2.add(const AgentEvent(AgentEventKind.delta, 'Let me look. '));
      t2.add(const AgentEvent(AgentEventKind.tool, 'WebSearch: tomorrow'));
      t2.add(const AgentEvent(AgentEventKind.done, ''));
      await t2.close();
      await _settle();
      expect([for (final m in server.messages) if (m['type'] == 'say') m], hasLength(1), reason: 'it spoke first itself');
    });

    test('a long silent step: "still on it", not while audio plays, and not after the turn', () async {
      final v = make(stillWorkingAfter: const Duration(milliseconds: 1500));
      final begun = v.begin();
      await _settle();
      server.json({'type': 'ready'});
      await begun;
      server.json({'type': 'transcript', 'text': 'do something slow'});
      await _settle();
      final t = agent.turns.single;
      t.add(const AgentEvent(AgentEventKind.delta, 'Okay, working on it. '));
      await _settle(2600);
      final says = [for (final m in server.messages) if (m['type'] == 'say') m['text']];
      expect(says, hasLength(1));
      expect(SpeechServerVoice.stillWorking, contains(says.single));
      t.add(const AgentEvent(AgentEventKind.done, ''));
      await t.close();
      await _settle(2600);
      expect([for (final m in server.messages) if (m['type'] == 'say') m], hasLength(1));
      await v.stop();
    });

    test('a background helper at work keeps the voice on; its report is said after the turn under way', () async {
      var helping = true;
      final v = await ready(idle: const Duration(milliseconds: 200), keepAwake: () => helping);
      await _settle(400);
      expect(v.ended, isFalse); // nothing said, but a helper is still working
      server.json({'type': 'transcript', 'text': 'and the weather?'});
      await _settle();
      v.announce('You have two important emails.');
      await _settle();
      expect(server.messages.where((m) => m['type'] == 'say'), isEmpty, reason: 'waits for the turn');
      agent.turns.single.add(const AgentEvent(AgentEventKind.delta, 'Sunny.'));
      agent.turns.single.add(const AgentEvent(AgentEventKind.done, ''));
      await agent.turns.single.close();
      await _settle();
      expect(server.messages.where((m) => m['type'] == 'say').single['text'], 'You have two important emails.');
      helping = false;
      await _settle(500);
      expect(v.ended, isTrue);
    });

    test('typed lines are answered aloud like speech', () async {
      final v = await ready();
      v.typed('what is the weather');
      await _settle();
      expect(agent.asked, ['what is the weather']);
    });

    test('stream framing: J and A frames split mid-header and mid-payload, and two whole frames in one chunk', () async {
      final v = make();
      final begun = v.begin();
      await _settle();
      final readyFrame = encodeJsonFrame({'type': 'ready'});
      server.raw(readyFrame.sublist(0, 1)); // the kind alone
      server.raw(readyFrame.sublist(1, 4)); // part of the length
      await _settle();
      expect(v.ready, isFalse, reason: 'half a header is not a frame');
      server.raw(readyFrame.sublist(4));
      expect(await begun, isNull);
      // A J frame split inside its payload.
      final transcript = encodeJsonFrame({'type': 'transcript', 'text': 'hello'});
      server.raw(transcript.sublist(0, 9));
      await _settle();
      expect(agent.asked, isEmpty);
      server.raw(transcript.sublist(9));
      // An A frame split inside its header, then inside its payload.
      final pcm = List<int>.generate(600, (i) => (i * 7) & 0xff);
      final audioFrame = encodeFrame(frameAudio, [1, 0, 0, 0, ...pcm]);
      server.raw(audioFrame.sublist(0, 3));
      server.raw(audioFrame.sublist(3, 200));
      await _settle();
      expect(agent.asked, ['hello']);
      expect(audio.played, isEmpty, reason: 'only part of the audio has come');
      server.raw(audioFrame.sublist(200));
      await _settle();
      expect(audio.played, [pcm]);
      agent.turns.single.add(const AgentEvent(AgentEventKind.done, 'Hi.'));
      await agent.turns.single.close();
      await _settle();
      // Two whole frames, J then A, in one chunk.
      server.raw([
        ...encodeJsonFrame({'type': 'transcript', 'text': 'and again'}),
        ...encodeFrame(frameAudio, [2, 0, 0, 0, 5, 6]),
      ]);
      await _settle();
      expect(agent.asked, ['hello', 'and again']);
      expect(audio.played.last, [5, 6]);
      expect(audio.played, hasLength(2));
      await v.stop();
    });

    test('garbage on stdout after ready ends the session with the reason and stops ssh', () async {
      final v = await ready();
      server.raw([0, 1, 2, 3, 4, 5]);
      await _settle(20);
      expect(ended, hasLength(1));
      expect(ended.single, contains('sent text instead of the voice protocol'));
      expect(server.types.last, 'bye');
      expect(server.inputClosed, isTrue);
      expect(audio.stopped, 1);
      expect(v.ended, isTrue);
      // Nothing after the garbage is read: a valid frame later changes nothing.
      server.json({'type': 'transcript', 'text': 'too late'});
      await _settle();
      expect(agent.asked, isEmpty);
    });

    test('Opus and an agent to wait for: one hello with both, greet once when the agent is up (also on error), never after stop', () async {
      audio.opus = true;
      final warm = Completer<Object?>();
      final v = make(agentReady: warm.future);
      final begun = v.begin();
      await _settle();
      expect(server.messages.first, {
        'type': 'hello',
        'audio': ['opus'],
        'greet': 'wait',
      });
      expect(server.types.where((t) => t == 'hello'), hasLength(1));
      server.json({'type': 'ready'});
      expect(await begun, isNull);
      await _settle();
      expect(server.types, isNot(contains('greet')), reason: 'the agent is not up yet');
      warm.complete(null);
      await _settle();
      expect(server.types.where((t) => t == 'greet'), hasLength(1));
      await v.stop();
      expect(server.types.where((t) => t == 'greet'), hasLength(1));

      // The agent failed to start: the greeting still comes, once.
      server = ServerProcess();
      final failed = Completer<Object?>();
      final v2 = make(agentReady: failed.future);
      final begun2 = v2.begin();
      await _settle();
      expect(server.messages.first, {
        'type': 'hello',
        'audio': ['opus'],
        'greet': 'wait',
      });
      server.json({'type': 'ready'});
      expect(await begun2, isNull);
      failed.completeError(StateError('agent failed'));
      await _settle();
      expect(server.types.where((t) => t == 'greet'), hasLength(1));
      await v2.stop();

      // Stopped before the agent was up: no greet at all.
      server = ServerProcess();
      final slow = Completer<Object?>();
      final v3 = make(agentReady: slow.future);
      final begun3 = v3.begin();
      await _settle();
      server.json({'type': 'ready'});
      expect(await begun3, isNull);
      await v3.stop();
      slow.complete(null);
      await _settle();
      expect(server.types, isNot(contains('greet')));
      expect(server.types.last, 'bye');
    });

    test('Opus barge: O frames at or below the drop mark are not played, a later id is; say_start raises the mark', () async {
      audio.opus = true;
      final v = await ready();
      void opus(int id, List<int> bytes) {
        final idBytes = ByteData(4)..setUint32(0, id, Endian.little);
        server.raw(encodeFrame(frameOpus, [...idBytes.buffer.asUint8List(), ...bytes]));
      }

      // No audio of 7 has come yet: only say_start makes 7 the mark.
      server.json({'type': 'say_start', 'id': 7});
      server.json({'type': 'barge'});
      opus(6, [9, 9]); // below the mark
      opus(7, [1, 2]); // at the mark
      await _settle();
      expect(audio.flushes, 1);
      expect(audio.playedOpus, isEmpty);
      server.json({'type': 'say_start', 'id': 8});
      opus(8, [3, 4]);
      await _settle();
      expect(audio.playedOpus, [
        [3, 4]
      ]);
      expect(audio.played, isEmpty, reason: 'Opus goes to the Opus player only');
      await v.stop();
    });

    test('mute: one mute message, ssh stays up, the mic is sent as silence of the same length; unmute brings the mic back', () async {
      final v = await ready();
      final real = Uint8List.fromList(List.generate(1280, (i) => i % 251 + 1));
      audio.events.add(real);
      await _settle();
      expect(server.mic.last, real, reason: 'unmuted: the real mic');
      v.mute(true);
      v.mute(true); // already muted: nothing more
      expect(v.muted, isTrue);
      audio.events.add(real);
      await _settle();
      expect(server.messages.where((m) => m['type'] == 'mute'), [
        {'type': 'mute', 'on': true},
      ]);
      expect(server.mic.last, hasLength(1280));
      expect(server.mic.last.every((b) => b == 0), isTrue, reason: 'nothing the user says leaves the phone');
      expect(v.sentAudioBytes, 2560);
      // The call stays: input open, no bye, nothing killed, not ended.
      expect(server.inputClosed, isFalse);
      expect(server.types, isNot(contains('bye')));
      expect(server.killed, isEmpty);
      expect(server.exited, isFalse);
      expect(v.ended, isFalse);
      expect(ended, isEmpty);
      v.mute(false);
      audio.events.add(Uint8List.fromList([5, 6, 7, 8]));
      await _settle();
      expect(server.messages.where((m) => m['type'] == 'mute'), [
        {'type': 'mute', 'on': true},
        {'type': 'mute', 'on': false},
      ]);
      expect(server.mic.last, [5, 6, 7, 8]);
      await v.stop();
      final n = server.frames.length;
      v.mute(true);
      // Ignored after stop (the closed input would drop a message anyway, so
      // the state is what shows it).
      expect(v.muted, isFalse);
      v.mute(false);
      expect(server.frames, hasLength(n), reason: 'after stop, mute sends nothing');
    });

    test('muted: a transcript or barge of speech from before the mute is dropped; unmuted, heard again', () async {
      final v = await ready();
      server.json({'type': 'transcript', 'text': 'tell me a story'});
      await _settle();
      final t = agent.turns.single;
      t.add(const AgentEvent(AgentEventKind.delta, 'Once upon a time. '));
      await _settle();
      server.json({'type': 'say_start', 'id': 1});
      server.audio(1, [1, 1]);
      await _settle();
      v.mute(true);
      server.json({'type': 'barge'});
      server.json({'type': 'transcript', 'text': 'delete the branch'});
      server.json({'type': 'transcript', 'text': 'goodbye'});
      server.audio(1, [2, 2]);
      await _settle();
      expect(audio.flushes, 0, reason: 'the answer keeps playing');
      expect(audio.played.last, [2, 2]);
      expect(agent.asked, ['tell me a story'], reason: 'nothing heard while muted reaches the agent');
      expect(v.ended, isFalse, reason: 'a bye heard while muted does not end');
      t.add(const AgentEvent(AgentEventKind.done, ''));
      await t.close();
      v.mute(false);
      server.json({'type': 'transcript', 'text': 'what time is it?'});
      await _settle();
      expect(agent.asked.last, 'what time is it?');
      await v.stop();
    });

    test('stop while muted: bye, input closed, onEnded(null), the audio stopped', () async {
      final v = await ready();
      v.mute(true);
      await v.stop();
      expect(server.types.last, 'bye');
      expect(server.inputClosed, isTrue);
      expect(server.killed, isEmpty);
      expect(audio.stopped, 1);
      expect(ended, [null]);
      expect(v.ended, isTrue);
    });
  });
}
