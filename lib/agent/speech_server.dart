import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';

import '../core/agent_platform.dart' show SpeechAudioPlatform;
import 'agent_cli.dart';
import 'agent_runner.dart';

/// Custom voice server over SSH: a speech server of the user's own does the
/// hearing and the speaking (voice activity, end of turn, speech to text, a TTS
/// voice), the phone's own agent is the brain. The phone runs
/// `ssh -T <target> <command>` inside Arch, with the user's own ssh config, keys
/// and known hosts, and speaks a framed protocol on its input and output
/// (docs/voice-server-protocol.md):
///
///   1 byte kind + uint32 LE length + payload; kind `J` is UTF-8 JSON, `A` audio, `O` Opus.
///   phone -> server A: 16 kHz s16 mono mic.  J: hello, delta, flush, say, cut, playback, mute, bye
///   server -> phone A: uint32 LE utterance id + 24 kHz s16 mono.  J: status, greeting, ready,
///                speech, barge, transcript, say_start, say_end, idle, error
///                O: uint32 LE utterance id + Opus packets (uint16 LE length + packet each),
///                only after the phone's hello offered it: far less data on a slow link.
///
/// The session lasts as long as ssh: the server is expected to free everything when
/// its input closes. Nothing here knows any server: it is off until the user sets
/// a target and a command.

/// Frame kinds.
const frameJson = 0x4A; // 'J'
const frameAudio = 0x41; // 'A'
const frameOpus = 0x4F; // 'O'

/// The largest frame accepted (the server's greeting is a few seconds of audio in one).
const maxFrameBytes = 16 << 20;

/// One frame of the protocol.
class SpeechFrame {
  const SpeechFrame(this.kind, this.payload);
  final int kind;
  final Uint8List payload;

  /// The JSON message of a `J` frame (null when it isn't an object).
  Map<String, Object?>? get json {
    try {
      final v = jsonDecode(utf8.decode(payload));
      return v is Map ? v.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }
}

/// A frame as bytes.
Uint8List encodeFrame(int kind, List<int> payload) {
  final out = Uint8List(5 + payload.length);
  out[0] = kind;
  ByteData.sublistView(out).setUint32(1, payload.length, Endian.little);
  out.setRange(5, out.length, payload);
  return out;
}

Uint8List encodeJsonFrame(Map<String, Object?> message) => encodeFrame(frameJson, utf8.encode(jsonEncode(message)));

/// Not the protocol: the server printed something else (a login message from its
/// shell's startup files, say) or the stream broke.
class SpeechProtocolError implements Exception {
  const SpeechProtocolError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Frames out of a byte stream that arrives in pieces of any size.
class FrameDecoder {
  Uint8List _buf = Uint8List(0);
  int _start = 0;
  int _end = 0;

  /// Bytes waiting for the rest of their frame.
  int get pending => _end - _start;

  /// The frames [chunk] completes. Throws [SpeechProtocolError] on bytes that
  /// can't be the protocol; nothing after that can be trusted.
  List<SpeechFrame> add(List<int> chunk) {
    _append(chunk);
    final out = <SpeechFrame>[];
    while (_end - _start >= 5) {
      final kind = _buf[_start];
      if (kind != frameJson && kind != frameAudio && kind != frameOpus) {
        final peek = latin1.decode(_buf.sublist(_start, math.min(_end, _start + 60)), allowInvalid: true);
        throw SpeechProtocolError('the server sent text instead of the voice protocol: '
            '"${peek.replaceAll(RegExp(r'[^\x20-\x7e]'), ' ').trim()}"');
      }
      final n = ByteData.sublistView(_buf, _start + 1, _start + 5).getUint32(0, Endian.little);
      if (n > maxFrameBytes) throw SpeechProtocolError('the server sent a frame of $n bytes');
      if (_end - _start - 5 < n) break;
      out.add(SpeechFrame(kind, Uint8List.fromList(Uint8List.sublistView(_buf, _start + 5, _start + 5 + n))));
      _start += 5 + n;
    }
    if (_start == _end) _start = _end = 0;
    return out;
  }

  void _append(List<int> chunk) {
    if (chunk.isEmpty) return;
    if (_buf.length - _end < chunk.length) {
      final live = _end - _start;
      final grown = Uint8List(math.max(_buf.length, (live + chunk.length) * 2));
      grown.setRange(0, live, _buf, _start);
      _buf = grown;
      _start = 0;
      _end = live;
    }
    _buf.setRange(_end, _end + chunk.length, chunk);
    _end += chunk.length;
  }
}

/// The settings' SSH target as ssh arguments: an ssh config alias, `host`,
/// `user@host`, either with `:port`, or `[v6 address]:port`. Throws
/// [FormatException] with what to fix.
List<String> sshDestination(String target) {
  final t = target.trim();
  if (t.isEmpty) throw const FormatException('set the voice server\'s SSH target first (settings > agent)');
  if (t.startsWith('-') || RegExp(r'[\s\x00-\x1f]').hasMatch(t)) {
    throw FormatException('the SSH target "$t" is not a host (alias, user@host or user@host:port)');
  }
  final bracket = RegExp(r'^([^@\[\]]+@)?\[([0-9A-Fa-f:.%]+)\](?::(\d+))?$').firstMatch(t);
  if (bracket != null) {
    return [..._port(bracket.group(3), t), '${bracket.group(1) ?? ''}${bracket.group(2)}'];
  }
  final colons = ':'.allMatches(t).length;
  if (colons == 1) {
    final i = t.lastIndexOf(':');
    final host = t.substring(0, i);
    if (host.isEmpty || host.endsWith('@')) throw FormatException('the SSH target "$t" has no host');
    return [..._port(t.substring(i + 1), t), host];
  }
  // No port, or a bare IPv6 address.
  return [t];
}

List<String> _port(String? p, String target) {
  if (p == null) return const [];
  final n = int.tryParse(p);
  if (n == null || n < 1 || n > 65535) throw FormatException('the SSH target "$target" has a bad port');
  return ['-p', '$n'];
}

/// The command run in Arch: no terminal (binary data both ways), never asks
/// for a password (it would wait unseen), notices a dead link in ~15 s. Host
/// keys are checked as the user's ssh config says: an unknown host fails.
List<String> speechServerArgv(String target, String command) {
  final remote = command.trim();
  if (remote.isEmpty) throw const FormatException('set the command to run on the voice server first (settings > agent)');
  return [
    'ssh',
    '-T',
    '-o', 'BatchMode=yes',
    '-o', 'ServerAliveInterval=5',
    '-o', 'ServerAliveCountMax=3',
    '-o', 'ConnectTimeout=10',
    '-o', 'LogLevel=ERROR',
    ...sshDestination(target),
    remote,
  ];
}

/// How quick one answer was, for the log.
class SpeechServerLatency {
  const SpeechServerLatency({required this.endMs, required this.agentMs, required this.audioMs});

  /// The server: end of the user's turn to its transcript (voice activity, end of turn, speech to text).
  final int? endMs;

  /// The transcript's arrival to the agent's first words.
  final int agentMs;

  /// The transcript's arrival to the first audio of the reply.
  final int audioMs;

  @override
  String toString() => '${endMs == null ? '' : 'heard ${endMs}ms after you stopped, '}'
      'first words ${agentMs}ms, voice ${audioMs}ms';
}

/// What a phone conversation over SSH is doing, for the mic button.
/// [hearing]: the server's voice detector hears the user (`speech`) and
/// nothing has come of it yet (a transcript, `ignored` or `idle`).
enum SpeechServerPhase { listening, hearing, thinking, speaking }

/// One voice session with the speech server. [begin] starts it (ssh, the mic and the
/// speaker); each transcript goes to [ask] (the phone's agent) and its words
/// stream back to the server to be spoken. Utterances that come while the agent is
/// working wait, and go in one turn together.
class SpeechServerVoice {
  SpeechServerVoice({
    required this.exec,
    required this.audio,
    required this.target,
    required this.ask,
    required this.command,
    this.start = startArchProcess,
    this.onStatus,
    this.onReady,
    this.onUser,
    this.onPhase,
    this.onLatency,
    this.onProblem,
    this.onEnded,
    this.idleTimeout = const Duration(minutes: 10),
    this.keepAwake,
    this.readyTimeout = const Duration(seconds: 90),
    this.stopGrace = const Duration(milliseconds: 1500),
    this.stillWorkingAfter = const Duration(seconds: 15),
    this.agentReady,
    this.answered,
  });

  /// Done when the agent behind the voice is up. A server that greets is asked
  /// to hold its greeting until then (`hello` with `"greet":"wait"`, then
  /// `greet`), so "hi" means it can really answer.
  final Future<Object?>? agentReady;

  /// For a call that still rings: the server is connected meanwhile, but the
  /// phone's mic and speaker open only once this gives true (picked up).
  /// False: it never was, and the session ends.
  final Future<bool>? answered;

  /// While the agent works on something long in silence, a short "still on it"
  /// this often (so the user knows it's working). Zero turns it off.
  final Duration stillWorkingAfter;

  /// What's said when the agent starts a step (a search, a command) before
  /// saying anything itself.
  static const acks = ['One sec.', 'Let me check.', 'On it.', 'Give me a moment.'];
  static const stillWorking = ['Still on it.', 'Still working on it.', 'Almost there.'];
  var _ackIndex = 0;
  var _stillIndex = 0;

  final ArchExec exec;
  final SpeechAudioPlatform audio;
  final String target;

  /// What runs on the server (its speech server, on the protocol).
  final String command;
  final ProcessStarter start;

  /// One turn of the agent for what was said; its events as they come
  /// (with deltas), ending with done or error.
  final Stream<AgentEvent> Function(String said) ask;

  final void Function(String text)? onStatus;
  final void Function(double? loadSeconds)? onReady;
  final void Function(String text)? onUser;
  final void Function(SpeechServerPhase phase)? onPhase;
  final void Function(SpeechServerLatency latency)? onLatency;

  /// Something went wrong on the server that doesn't end the call.
  final void Function(String message)? onProblem;

  /// The session is over: null when it was stopped, else why it ended.
  final void Function(String? failure)? onEnded;

  /// No speech and no answer for this long ends the session (lets the server free what it holds).
  final Duration idleTimeout;

  /// True while work goes on elsewhere (the agent's background helpers): the
  /// voice doesn't end for quiet then, so their report can be heard.
  final bool Function()? keepAwake;
  final Duration readyTimeout;

  /// How long [stop] waits for ssh to end by itself before killing it.
  final Duration stopGrace;

  final _clock = Stopwatch()..start();
  Process? _process;
  final _decoder = FrameDecoder();
  final _ready = Completer<String?>();
  bool _isReady = false;
  bool _stopping = false;
  bool _ended = false;
  Future<void>? _stopped;
  final _stderr = <String>[];
  Future<void>? _stderrDone;
  String? _lastError;
  String? _failure;
  bool _broken = false;
  bool _killed = false;

  /// ssh had to be killed when stopped (it didn't end by itself within [stopGrace]).
  bool get killed => _killed;
  StreamSubscription<Object>? _audioSub;
  Timer? _idle;
  Duration _lastActivity = Duration.zero;
  bool _playing = false;

  // Speaking: audio of utterances up to [_dropUpTo] is no longer wanted (barge, cut).
  int _dropUpTo = -1;
  int _lastSayId = 0;
  int _maxAudioId = -1;

  // Turns.
  final _queue = <String>[];

  /// A question the agent put to the user (`phone ask`) while its turn runs:
  /// the next thing heard answers it.
  Completer<String?>? _asking;
  bool _turning = false;
  _Turn? _turn;

  // The latest answer, until its first audio has come (often after the agent is done).
  _Turn? _timed;
  int? _pendingEndMs;
  Duration? _pendingHeardAt;

  bool get ready => _isReady;
  bool get turning => _turning;
  bool get ended => _ended;

  /// Bytes sent to the server, by kind (for tests and the log).
  int sentAudioBytes = 0;

  /// Starts ssh (and so the server's models), the mic and the speaker. Null
  /// once the server says it's ready, else why it couldn't start (then it's over).
  Future<String?> begin() async {
    final List<String> argv;
    try {
      argv = speechServerArgv(target, command);
    } on FormatException catch (e) {
      return _failStart(e.message);
    }
    AslCommand? c;
    try {
      c = await exec(argv);
    } catch (e) {
      return _failStart('could not start ssh: $e');
    }
    if (c == null) return _failStart('Linux is not installed yet: open a terminal tab (+) once');
    if (_stopping) return _failStart('stopped');
    var opus = false;
    try {
      opus = await audio.speechAudioOpus();
    } catch (_) {}
    final Process p;
    try {
      p = await start(c);
    } catch (e) {
      return _failStart('could not start ssh: $e');
    }
    _process = p;
    unawaited(p.stdin.done.catchError((_) {}));
    // First thing: the phone plays Opus, so a server that can sends its voice
    // compressed (one that can't ignores this and sends PCM).
    final agent = agentReady;
    if (opus || agent != null) {
      _send({
        'type': 'hello',
        if (opus) 'audio': ['opus'],
        if (agent != null) 'greet': 'wait',
      });
    }
    if (agent != null) {
      void greet([Object? _]) {
        if (!_ended && !_stopping) _send({'type': 'greet'});
      }
      unawaited(agent.then(greet, onError: greet));
    }
    p.stdout.listen(_onBytes, onError: (_) {}, cancelOnError: false);
    _stderrDone = p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      if (l.trim().isEmpty) return;
      _stderr.add(l.trim());
      if (_stderr.length > 20) _stderr.removeAt(0);
    }).asFuture<void>().catchError((_) {});
    unawaited(p.exitCode.then(_onExit));
    if (_stopping) {
      await stop();
      return _failStart('stopped');
    }
    if (answered case final picked?) {
      final go = await Future.any<bool>([
        picked,
        // Failed before it was picked up: said now, not after the ringing.
        _ready.future.then<bool>((e) => e == null ? picked : false),
      ]);
      if (!go) {
        final why = _ready.isCompleted ? await _ready.future : null;
        await stop();
        return why ?? 'stopped';
      }
    }
    // The mic and speaker open while ssh connects and the models load.
    var opened = false;
    try {
      opened = await audio.speechAudioStart();
    } catch (_) {}
    if (!opened) {
      await stop();
      return _failStart('could not open the phone\'s microphone and speaker');
    }
    _audioSub = audio.speechAudioEvents.listen(_onAudioEvent, onError: (_) {});
    final error = await _ready.future.timeout(readyTimeout, onTimeout: () => 'the voice server did not start in ${readyTimeout.inSeconds} s');
    if (error != null) {
      await stop(); // quiet: not ready, so the caller shows [error]
      return error;
    }
    return null;
  }

  String _failStart(String why) {
    if (!_ready.isCompleted) _ready.complete(why);
    _end(null, quiet: true);
    return why;
  }

  /// Ends the session: bye, input closed (the server ends with ssh),
  /// ssh killed if it lingers. Done within [stopGrace] plus half a second.
  Future<void> stop() => _stopped ??= _stop();

  Future<void> _stop() async {
    _stopping = true;
    if (!_ready.isCompleted) _ready.complete('stopped');
    final p = _process;
    if (p != null) {
      _send({'type': 'bye'});
      try {
        await p.stdin.close().timeout(const Duration(milliseconds: 300));
      } catch (_) {}
      Future<bool> exitsWithin(Duration d) async {
        try {
          await p.exitCode.timeout(d);
          return true;
        } catch (_) {
          return false;
        }
      }

      if (!await exitsWithin(stopGrace)) {
        _killed = true;
        p.kill(ProcessSignal.sigterm);
        if (!await exitsWithin(const Duration(milliseconds: 400))) p.kill(ProcessSignal.sigkill);
      }
    }
    // Before it was ready, begin() says why instead.
    _end(_failure, quiet: !_isReady);
  }

  void _end(String? failure, {bool quiet = false}) {
    if (_ended) return;
    _ended = true;
    _idle?.cancel();
    final asking = _asking;
    _asking = null;
    if (asking != null && !asking.isCompleted) asking.complete(null);
    unawaited(_audioSub?.cancel());
    _audioSub = null;
    unawaited(audio.speechAudioStop().catchError((_) {}));
    if (!quiet) onEnded?.call(failure);
  }

  Future<void> _onExit(int code) async {
    // Its last words on stderr can come just after the exit: they say why.
    await (_stderrDone ?? Future<void>.value()).timeout(const Duration(milliseconds: 500), onTimeout: () {});
    if (_stopping) return;
    final String why;
    final sshMissing = _stderr.any((l) => RegExp(r'ssh: (command )?not found|exec: ssh').hasMatch(l));
    if (_lastError != null) {
      why = _lastError!;
    } else if (code == 127 && sshMissing) {
      why = 'ssh is not installed in Linux (run: pacman -S openssh)';
    } else if (code == 127) {
      why = command.contains('/')
          ? 'the server has no $command'
          : 'the server has no $command in its PATH: give its full path (voice server <target> <command>)';
    } else if (_stderr.isNotEmpty) {
      why = oneLine(_stderr.last, 200);
    } else {
      why = 'ssh ended (exit code $code)';
    }
    if (!_ready.isCompleted) {
      _ready.complete('the voice server did not start: $why');
      return;
    }
    _stopping = true;
    _end(why);
  }

  // ------------------------------------------------------------------ input

  void _onBytes(List<int> chunk) {
    if (_ended || _broken) return;
    final List<SpeechFrame> frames;
    try {
      frames = _decoder.add(chunk);
    } on SpeechProtocolError catch (e) {
      _broken = true;
      _lastError = e.message;
      unawaited(_fail(e.message));
      return;
    }
    for (final f in frames) {
      if (f.kind == frameAudio || f.kind == frameOpus) {
        _onAudio(f.payload, opus: f.kind == frameOpus);
      } else {
        final m = f.json;
        if (m != null) _onMessage(m);
      }
    }
  }

  /// The stream from the server can't be read: the session ends with [why].
  Future<void> _fail(String why) async {
    if (!_ready.isCompleted) {
      _ready.complete('the voice server did not start: $why');
      return;
    }
    _failure ??= why;
    await stop();
  }

  void _onMessage(Map<String, Object?> m) {
    switch (m['type']) {
      case 'status':
        final t = m['text'];
        if (t is String && t.isNotEmpty) onStatus?.call(t);
      case 'ready':
        if (_isReady) return;
        _isReady = true;
        _touch();
        _idle = Timer.periodic(_idleCheck, (_) => _checkIdle());
        final load = m['load_s'];
        onReady?.call(load is num ? load.toDouble() : null);
        onPhase?.call(SpeechServerPhase.listening);
        if (!_ready.isCompleted) _ready.complete(null);
      case 'speech':
        _touch();
        // While the answer plays it may be its own echo: the server decides
        // (a barge, below, is the user talking over it).
        _userSpeaking = !_muted && !_playing;
        if (_isReady && !_ended) onPhase?.call(_restPhase);
      case 'ignored' || 'idle':
        // Not speech after all (or another voice), or quiet again.
        _userSpeaking = false;
        if (_isReady && !_ended) onPhase?.call(_restPhase);
      // While muted the server only gets silence, so a barge or transcript
      // that comes now is speech from before the mute: dropped (mute means
      // nothing more reaches the agent, and the answer keeps playing).
      case 'barge':
        _touch();
        if (!_muted) {
          _userSpeaking = true;
          _barge();
        }
      case 'transcript':
        _touch();
        final t = m['text'];
        _userSpeaking = false;
        if (_isReady && !_ended) onPhase?.call(_restPhase);
        if (!_muted && t is String && t.trim().isNotEmpty) {
          final end = m['end_ms'];
          _heard(t.trim(), end is num ? end.round() : null);
        }
      case 'say_start':
        final id = m['id'];
        if (id is int && id > _lastSayId) _lastSayId = id;
      case 'error':
        final t = m['message'];
        if (t is String && t.isNotEmpty) {
          _lastError = t;
          // Once the user turned it off, the server winding down is not news.
          if (_isReady && !_stopping) onProblem?.call(t);
        }
    }
  }

  void _onAudio(Uint8List payload, {bool opus = false}) {
    if (payload.length < 4) return;
    final id = ByteData.sublistView(payload, 0, 4).getUint32(0, Endian.little);
    if (id <= _dropUpTo) return;
    if (id > _maxAudioId) _maxAudioId = id;
    final pcm = Uint8List.sublistView(payload, 4);
    if (pcm.isEmpty) return;
    final t = _timed;
    if (t != null && t.audioMs == null && t.firstTextAt != null && id > t.idsBefore) {
      t.audioMs = (_clock.elapsed - t.heardAt).inMilliseconds;
      final agentMs = (t.firstTextAt! - t.heardAt).inMilliseconds;
      onLatency?.call(SpeechServerLatency(endMs: t.endMs, agentMs: agentMs, audioMs: t.audioMs!));
    }
    unawaited((opus ? audio.speechAudioPlayOpus(pcm) : audio.speechAudioPlay(pcm)).catchError((_) {}));
  }

  void _onAudioEvent(Object e) {
    if (_stopping) return;
    if (e is Uint8List) {
      // The mic: the server drops what came before it was ready anyway.
      // Muted: silence of the same length goes instead, so what the user says
      // never leaves the phone and the server's timing stays the same.
      if (_isReady) _sendAudio(_muted ? Uint8List(e.length) : e);
    } else if (e is bool) {
      if (e == _playing) return;
      _playing = e;
      _touch();
      _send({'type': 'playback', 'active': e});
      onPhase?.call(_restPhase);
    }
  }

  /// The user talked over the voice: what's playing stops at once, what's
  /// still coming of it is dropped, and the rest of this answer isn't spoken.
  void _barge() {
    _dropUpTo = math.max(_dropUpTo, math.max(_lastSayId, _maxAudioId));
    if (_dropUpTo < 0) _dropUpTo = 0; // the greeting
    unawaited(audio.speechAudioFlush().catchError((_) {}));
    _turn?.silenced = true;
  }

  /// Nothing more of the turn under way is spoken (its "one sec"s included);
  /// what is playing now goes on. For a request that ends voice ("..., over").
  void silenceTurn() => _turn?.silenced = true;

  /// Stops speaking now (the server drops what it has queued too).
  void cut() {
    _send({'type': 'cut'});
    _barge();
  }

  bool _muted = false;

  /// The phase when nobody is speaking: the answer playing, the agent at work, or listening.
  SpeechServerPhase get _restPhase => _playing
      ? SpeechServerPhase.speaking
      : _turning
          ? SpeechServerPhase.thinking
          : _userSpeaking
              ? SpeechServerPhase.hearing
              : SpeechServerPhase.listening;

  /// The server heard speech begin and nothing has come of it yet.
  bool _userSpeaking = false;

  /// Whether the mic is muted (see [mute]).
  bool get muted => _muted;

  /// Mic muted or not. The ssh call and the agent stay up; the server is told
  /// (`mute`) and the phone sends silence in place of the mic until unmuted.
  void mute(bool on) {
    if (_stopping || on == _muted) return;
    _muted = on;
    if (on) _userSpeaking = false;
    _send({'type': 'mute', 'on': on});
  }

  // ------------------------------------------------------------------ turns

  static final _stopWords = RegExp(r'^(stop|stop talking|cancel|never ?mind|quiet|be quiet|shut up)\W*$', caseSensitive: false);
  static final _byeWords = RegExp(
    r'^(goodbye|bye|bye bye|voice off|stop listening|that.?s all|thank you,? that.?s all)\W*$',
    caseSensitive: false,
  );

  void _heard(String text, int? endMs) {
    onUser?.call(text);
    if (_byeWords.hasMatch(text)) {
      unawaited(stop());
      return;
    }
    final asking = _asking;
    if (asking != null && !asking.isCompleted) {
      // The answer to the agent's question, not a new turn (that turn is waiting on it).
      _asking = null;
      _touch();
      asking.complete(text);
      return;
    }
    if (_stopWords.hasMatch(text)) {
      cut();
      return;
    }
    _pendingEndMs = endMs;
    _pendingHeardAt = _clock.elapsed;
    _enqueue(text);
  }

  /// Asks the user [question] aloud while the agent's turn waits for the answer
  /// (`phone ask` in voice mode): the next thing heard is the answer. Null when
  /// the voice ends first, another question is open, or nothing is said in [timeout].
  Future<String?> askUser(String question, {Duration timeout = const Duration(minutes: 10)}) async {
    final q = question.trim();
    if (_ended || q.isEmpty || _asking != null) return null;
    final c = Completer<String?>();
    _asking = c;
    _touch();
    _send({'type': 'say', 'text': q});
    try {
      return await c.future.timeout(timeout, onTimeout: () => null);
    } finally {
      if (identical(_asking, c)) _asking = null;
    }
  }

  /// A line typed in the home bar while the voice is on: answered aloud, like speech.
  void typed(String text) {
    if (_ended || text.trim().isEmpty) return;
    _pendingEndMs = null;
    _pendingHeardAt = _clock.elapsed;
    _enqueue(text.trim());
  }

  void _enqueue(String text) {
    _queue.add(text);
    unawaited(_drain());
  }

  final _announcements = <String>[];

  /// Something the agent says by itself (a background helper finished): spoken
  /// as soon as the turn under way, if any, is over.
  void announce(String text) {
    final t = text.trim();
    if (_ended || t.isEmpty) return;
    _announcements.add(t);
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_turning) return;
    _turning = true;
    try {
      while ((_queue.isNotEmpty || _announcements.isNotEmpty) && !_ended) {
        if (_announcements.isNotEmpty) {
          _send({'type': 'say', 'text': _announcements.removeAt(0)});
          _touch();
          continue;
        }
        final said = _queue.join('\n');
        _queue.clear();
        final turn = _Turn(
          heardAt: _pendingHeardAt ?? _clock.elapsed,
          endMs: _pendingEndMs,
          idsBefore: math.max(_lastSayId, _maxAudioId),
        );
        _turn = turn;
        _timed = turn;
        if (!_playing) onPhase?.call(SpeechServerPhase.thinking);
        try {
          await _runTurn(turn, said);
        } finally {
          _turn = null;
        }
      }
    } finally {
      _turning = false;
      _touch();
      if (!_ended && !_playing) onPhase?.call(_restPhase);
    }
  }

  Future<void> _runTurn(_Turn turn, String said) async {
    var sawDelta = false;
    var spokeAny = false;
    var unflushed = false;
    // Feedback: the last time anything was said or played for this turn.
    var lastHeard = _clock.elapsed;
    var acked = false;
    void feedback(String text) {
      if (turn.silenced || _ended) return;
      _send({'type': 'say', 'text': text});
      lastHeard = _clock.elapsed;
    }

    final still = stillWorkingAfter <= Duration.zero
        ? null
        : Timer.periodic(const Duration(seconds: 1), (_) {
            if (_playing) lastHeard = _clock.elapsed;
            if (_clock.elapsed - lastHeard >= stillWorkingAfter) {
              if (spokeAny || acked) {
                feedback(stillWorking[_stillIndex++ % stillWorking.length]);
              } else {
                acked = true;
                feedback(acks[_ackIndex++ % acks.length]);
              }
            }
          });
    void speak(String t) {
      if (t.isEmpty || turn.silenced || _ended) return;
      turn.firstTextAt ??= _clock.elapsed;
      _send({'type': 'delta', 'text': t});
      if (t.trim().isNotEmpty) {
        spokeAny = true;
        lastHeard = _clock.elapsed;
      }
      unflushed = true;
    }

    void flush() {
      if (!unflushed || turn.silenced || _ended) return;
      _send({'type': 'flush'});
      unflushed = false;
    }

    // Even after the session ends, the turn is read to the end: the agent's
    // kept-running process must not be left halfway through an answer.
    try {
      await for (final e in ask(said)) {
        if (!_ended) _touch();
        switch (e.kind) {
          case AgentEventKind.delta:
            sawDelta = true;
            speak(e.text);
          case AgentEventKind.text:
            // Agents that don't stream: each thing it says, whole.
            if (!sawDelta) {
              speak(e.text);
              flush();
            }
          case AgentEventKind.tool:
            // What it said before a step is spoken now, not after the step;
            // if it said nothing yet, a short "one sec" so the user isn't left in silence.
            flush();
            if (!spokeAny && !acked) {
              acked = true;
              feedback(acks[_ackIndex++ % acks.length]);
            }
          case AgentEventKind.done:
            if (!spokeAny && e.text.trim().isNotEmpty) speak(e.text.trim());
            flush();
          case AgentEventKind.error:
            flush();
            if (!turn.silenced && !_ended && e.text != 'stopped') {
              turn.firstTextAt ??= _clock.elapsed;
              _send({'type': 'say', 'text': 'Sorry, ${oneLine(e.text, 140)}'});
            }
          case AgentEventKind.session || AgentEventKind.background:
            break;
        }
      }
    } finally {
      still?.cancel();
    }
    flush();
  }

  // ------------------------------------------------------------------ idle

  Duration get _idleCheck {
    final q = idleTimeout ~/ 4;
    return q < const Duration(seconds: 15) ? q : const Duration(seconds: 15);
  }

  void _touch() => _lastActivity = _clock.elapsed;

  void _checkIdle() {
    if (_ended || _stopping || _turning || _playing) return;
    if (keepAwake?.call() ?? false) {
      _touch();
      return;
    }
    if (_clock.elapsed - _lastActivity < idleTimeout) return;
    onStatus?.call('nothing said for ${_minutes(idleTimeout)}: voice off');
    unawaited(stop());
  }

  static String _minutes(Duration d) => d.inMinutes >= 1 ? '${d.inMinutes} min' : '${d.inSeconds} s';

  // ------------------------------------------------------------------ output

  void _send(Map<String, Object?> m) => _write(encodeJsonFrame(m));

  void _sendAudio(Uint8List pcm) {
    sentAudioBytes += pcm.length;
    _write(encodeFrame(frameAudio, pcm));
  }

  void _write(Uint8List bytes) {
    final p = _process;
    if (p == null) return;
    try {
      // No flush: add() hands the bytes to the pipe at once, and an add while
      // a flush is under way would throw.
      p.stdin.add(bytes);
    } catch (_) {
      // Closed: the exit says why.
    }
  }
}

class _Turn {
  _Turn({required this.heardAt, required this.endMs, required this.idsBefore});
  final Duration heardAt;
  final int? endMs;

  /// Utterances before this answer: its audio has higher ids.
  final int idsBefore;
  Duration? firstTextAt;
  int? audioMs;

  /// The user talked over it: the rest isn't spoken.
  bool silenced = false;
}
