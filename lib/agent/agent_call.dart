import 'dart:async';

import '../core/agent_platform.dart';
import 'agent_cli.dart';
import 'agent_runner.dart';
import 'speech_server.dart';

/// A call from an agent (`phone talk`): the phone rings like for a real call,
/// and once it is answered what the agent writes is spoken and what the user
/// says goes back to it as text. The phone's side (ringing, the call screen,
/// the agent's command) is Kotlin's AgentCall; here are its ears and voice:
/// the user's voice server when it can be reached, else the phone's own.
class AgentCalls {
  AgentCalls({
    required this.platform,
    required this.audio,
    required this.exec,
    required this.server,
    required this.phoneSpeech,
    required this.phoneListen,
    required this.voiceOff,
    required this.log,
    this.start = startArchProcess,
    this.onChanged,
    this.readyTimeout = const Duration(seconds: 25),
    this.fillerAfter = const Duration(seconds: 5),
    this.agentGoneAfter = const Duration(minutes: 3),
  }) {
    platform.setAgentCallHandler(_event);
  }

  final AgentCallPlatform platform;
  final SpeechAudioPlatform? audio;
  final ArchExec exec;
  final ProcessStarter start;

  /// The voice server from the settings, or null when none is set up.
  final ({String target, String command})? Function() server;

  /// The phone's own voice: says a text, hears one thing said.
  final Future<bool> Function(String text) phoneSpeech;
  final Future<({bool ok, String text})> Function() phoneListen;

  /// Ends voice mode: the call has the mic, and the server takes one at a time.
  final Future<void> Function() voiceOff;

  /// The call for the history, once it is over: who, and what was said.
  final void Function(String from, List<String> lines) log;
  final void Function()? onChanged;

  /// How long the server may take, once answered, before the phone's own
  /// voice takes the call.
  final Duration readyTimeout;

  /// The user spoke and the agent is silent this long: a short word, once.
  final Duration fillerAfter;

  /// ... and this long: it isn't coming back.
  final Duration agentGoneAfter;

  _Call? _call;

  /// On the phone with an agent (not merely ringing).
  bool get talking => _call?.answered.isCompleted ?? false;

  Future<void> _event(Map<Object?, Object?> e) async {
    final text = '${e['text'] ?? ''}'.trim();
    final call = _call;
    switch (e['event']) {
      case 'ringing':
        _close();
        final next = _call = _Call('${e['from'] ?? 'agent'}');
        unawaited(_connect(next));
      case 'answered':
        if (call == null || call.answered.isCompleted) return;
        await voiceOff();
        if (!identical(_call, call)) return;
        call.answered.complete(true);
        onChanged?.call();
      case 'say':
        if (call == null || text.isEmpty) return;
        call.lines.add('${call.from}: $text');
        call.waiting?.cancel();
        call.say(text);
      case 'end':
        if (call == null) return;
        if (text.isNotEmpty) {
          call.lines.add('${call.from}: $text');
          call.waiting?.cancel();
          call.say(text);
          await call.spoken();
        }
        if (!identical(_call, call)) return;
        _close();
        await platform.agentCallEvent('ended');
      case 'mute':
        call?.voice?.mute(e['on'] == true);
      case 'stopped':
        _close();
    }
  }

  void dispose() {
    platform.setAgentCallHandler(null);
    _close();
  }

  void _close() {
    final call = _call;
    if (call == null) return;
    _call = null;
    call.over = true;
    call.waiting?.cancel();
    if (!call.answered.isCompleted) call.answered.complete(false);
    unawaited(call.voice?.stop());
    if (call.lines.isNotEmpty) log(call.from, call.lines);
    onChanged?.call();
  }

  /// The user is speaking: the agent's next line waits for it. Told when it
  /// ends only after the text of it, which follows at once.
  void _speaking(_Call call, bool on) {
    if (call.hearing == on) return;
    call.hearing = on;
    Timer.run(() {
      if (!identical(_call, call) || !talking || call.told == call.hearing) return;
      call.told = call.hearing;
      unawaited(platform.agentCallEvent('speaking', call.hearing ? 'on' : 'off'));
    });
  }

  void _heard(_Call call, String text) {
    if (!identical(_call, call)) return;
    call.lines.add('You: $text');
    unawaited(platform.agentCallEvent('heard', text));
    call.waiting?.cancel();
    call.waiting = Timer(fillerAfter, () {
      call.say('One moment.', filler: true);
      call.waiting = Timer(agentGoneAfter, () async {
        call.say('The agent stopped answering. I\'ll hang up.');
        await call.spoken();
        if (!identical(_call, call)) return;
        _close();
        await platform.agentCallEvent('ended', 'the agent stopped answering');
      });
    });
  }

  /// Gets the ears and the voice ready while it rings.
  Future<void> _connect(_Call call) async {
    final audio = this.audio;
    final target = server();
    var problem = target == null || audio == null
        ? 'no voice server set up'
        : null;
    if (problem == null) {
      late final SpeechServerVoice vs;
      vs = SpeechServerVoice(
        exec: exec,
        start: start,
        audio: audio!,
        target: target!.target,
        command: target.command,
        // The answers come with 'say', whenever the agent has them.
        ask: (_) => const Stream<AgentEvent>.empty(),
        // Never done: the server holds its own greeting, the agent speaks first.
        agentReady: Completer<Object?>().future,
        answered: call.answered.future,
        readyTimeout: readyTimeout,
        onUser: (t) => _heard(call, t),
        onPhase: (p) {
          call.phase(p);
          _speaking(call, p == SpeechServerPhase.hearing);
        },
        onEnded: (failure) {
          if (!identical(_call, call)) return;
          if (failure == null) {
            // The user said bye.
            _close();
            unawaited(platform.agentCallEvent('hungUp'));
          } else {
            unawaited(_usePhone(call, failure));
          }
        },
      );
      call.voice = vs;
      problem = await vs.begin();
      if (problem == null) {
        if (call.over) return;
        call.connected();
        await platform.agentCallEvent('up');
        return;
      }
    }
    await _usePhone(call, problem);
  }

  /// The phone's own voice takes the call (from the start, or midway).
  Future<void> _usePhone(_Call call, String why) async {
    call.voice = null;
    if (!await call.answered.future || call.over) return;
    call.usePhone(phoneSpeech);
    await platform.agentCallEvent('up', 'the phone\'s own voice ($why)');
    while (!call.over) {
      await call.spoken();
      if (call.over) return;
      final heard = await phoneListen();
      if (call.over) return;
      if (heard.ok && heard.text.trim().isNotEmpty) {
        final said = heard.text.trim();
        _heard(call, said);
        if (_bye.hasMatch(said)) {
          _close();
          await platform.agentCallEvent('hungUp');
          return;
        }
        // The agent's turn: its answer isn't heard as the user's.
        await call.nextSay();
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  static final _bye = RegExp(
    r'^(goodbye|bye|bye bye|hang up)\W*$',
    caseSensitive: false,
  );
}

class _Call {
  _Call(this.from);
  final String from;
  final lines = <String>[];

  /// True once picked up, false when it never was.
  final answered = Completer<bool>();
  SpeechServerVoice? voice;
  bool over = false;
  Timer? waiting;
  bool hearing = false;
  bool told = false;

  final _early = <String>[];
  bool _up = false;
  Future<bool> Function(String text)? _phone;
  Future<void> _speaking = Future.value();
  Completer<void>? _next;
  bool _playing = false;
  bool _started = false;

  void phase(SpeechServerPhase p) {
    _playing = p == SpeechServerPhase.speaking;
    if (_playing) _started = true;
  }

  void connected() {
    _up = true;
    _flush();
  }

  void usePhone(Future<bool> Function(String text) speak) {
    _phone = speak;
    _up = true;
    _flush();
  }

  void _flush() {
    final waiting = _early.toList();
    _early.clear();
    for (final t in waiting) {
      say(t);
    }
  }

  void say(String text, {bool filler = false}) {
    if (over) return;
    if (!_up) {
      _early.add(text);
      return;
    }
    if (!filler) {
      _next?.complete();
      _next = null;
    }
    final phone = _phone;
    if (phone != null) {
      _speaking = _speaking.then((_) async {
        if (!over) await phone(text);
      });
    } else {
      _started = false;
      voice?.announce(text);
    }
  }

  /// Until the agent says something (or the call is over).
  Future<void> nextSay() async {
    final next = _next ??= Completer<void>();
    while (!over && !next.isCompleted) {
      await Future.any([
        next.future,
        Future<void>.delayed(const Duration(milliseconds: 300)),
      ]);
    }
  }

  /// Until what was said last has been heard.
  Future<void> spoken() async {
    if (_phone != null) return _speaking;
    final clock = Stopwatch()..start();
    while (!over) {
      final done = _started && !_playing;
      if (done || clock.elapsed > Duration(seconds: _started ? 60 : 8)) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}
