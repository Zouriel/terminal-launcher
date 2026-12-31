import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../agent/agent_activity.dart';
import '../agent/agent_call.dart';
import '../agent/agent_cli.dart';
import '../agent/agent_inbox.dart';
import '../agent/agent_runner.dart';
import '../agent/hand_off.dart';
import '../agent/named_task.dart';
import '../agent/task_replay.dart';
import '../agent/process_kill.dart';
import '../agent/agy_live.dart';
import '../agent/over_ending.dart';
import '../agent/speech_server.dart';
import '../agent/voice_api.dart';
import '../agent/api/api_agent.dart';
import '../agent/api/api_context.dart';
import '../agent/api/api_vision.dart';
import '../core/agent_platform.dart';
import '../core/contracts.dart';
import '../core/home_history.dart' show stampLogLine;
import '../core/home_notices.dart';

/// What voice mode is doing, for the mic button and the rail's voice line.
/// [connecting]: started, not yet hearing (agy booting, ssh and the server).
/// Voice mode's state. [hearing]: the user is speaking now (a listen heard
/// speech begin); it shows only while listening.
enum VoicePhase { off, connecting, listening, hearing, thinking, speaking }

/// The home bar's agent: anything typed that isn't a known command goes to a
/// coding agent (Claude Code, Codex or agy) running in the phone's Arch Linux,
/// in one conversation that each prompt continues. Also voice mode: with agy,
/// Antigravity's own live voice on that same conversation ([AgyLive]); with
/// the others (or an API with the user's key), listen, run a known command or
/// ask, and say the answer.
class HomeAgent extends ChangeNotifier {
  HomeAgent({
    required this.platform,
    required this.shell,
    required this.log,
    required this.openTab,
    required this.submit,
    ProcessStarter? start,
    this.apiSessionFactory,
    this.tasksDirOverride,
    this.inboxWindow = const Duration(seconds: 10),
    this.notices,
    this.handOff = const HandOffLimits(),
  }) : _start = start ?? startArchProcess;

  final PlatformServices? platform;
  final ShellApi shell;

  /// Optional explicit host directory for `~/tasks` in tests.
  final String? tasksDirOverride;

  /// Inbox messages this close together go to the agent in one turn.
  final Duration inboxWindow;

  /// The home strip's notices: an inbox message and a scheduled run's result
  /// post one each, linked to their history entry.
  final HomeNotices? notices;

  /// When a typed or spoken request becomes a helper's work.
  final HandOffLimits handOff;

  /// Adds lines to the home log.
  final void Function(List<LogLine> lines) log;

  /// Opens a terminal tab and types [command] into it.
  final Future<void> Function(String command) openTab;

  /// Runs a line as if typed in the home bar (voice mode); returns what to say.
  final Future<String?> Function(String line) submit;
  final ApiAgentSession Function({
    required ApiAgentConfig config,
    required ApiShell shell,
    required String system,
    ApiImageReader? imageReader,
  })?
  apiSessionFactory;

  final ProcessStarter _start;

  AgentPlatform? get _ap =>
      platform is AgentPlatform ? platform as AgentPlatform : null;

  /// Small, deliberately bounded userland bridge for Settings-owned agent
  /// artifacts (currently feedback notes).  It uses the same process runner
  /// and output cap as an agent tool call.
  Future<String> userlandText(String command) async {
    final ap = _ap;
    if (ap == null || _root == null) return 'error: Linux is not installed';
    return _shell(ap, command, limit: const Duration(seconds: 20));
  }

  /// Absolute Android-visible rootfs path, for sharing a feedback attachment.
  String? get userlandRoot => _root;
  CameraTaskPlatform? get _cameraPlatform =>
      platform is CameraTaskPlatform ? platform as CameraTaskPlatform : null;
  TaskAutomationPlatform? get _taskPlatform =>
      platform is TaskAutomationPlatform
      ? platform as TaskAutomationPlatform
      : null;

  String? _root;
  String? _dataDir;

  /// The conversation the home bar is on, and the user's own one (saved, and
  /// resumed after a restart). They differ while a helper has the latter.
  _Conversation? _talk;
  _Conversation? _main;

  /// Requests that took long and go on in the background, and those done that
  /// the user hasn't been told about yet.
  final List<_Helper> _helpers = [];
  final List<_Helper> _finished = [];
  Timer? _reportTimer;

  /// The last few requests and answers, for a conversation that takes over.
  final List<String> _recent = [];

  AgentRunner? get _runner => _talk?.runner;
  ApiAgentSession? get _apiSession => _talk?.api;
  String get _apiSessionSignature => _talk?.apiSignature ?? '';
  Map<String, String> _sessions = {};
  Map<String, String> _keys = {};
  int _installTriedAt = 0;
  bool _installing = false;
  bool _warned = false;
  bool _disposed = false;

  VoicePhase _phase = VoicePhase.off;
  VoicePhase get voicePhase =>
      _hearing && !_muted && _phase == VoicePhase.listening
      ? VoicePhase.hearing
      : _phase;

  /// The user is speaking (from the listen's own speech events: the voice
  /// server's `speech`, the phone's recognizer, agy's mic level).
  bool _hearing = false;

  /// Speech began (true) or ended (false) in what the voice mode listens to.
  void userSpeech(bool on) {
    if (!voiceOn || _disposed) on = false;
    if (on == _hearing) return;
    _hearing = on;
    _notify();
  }

  /// Background helpers the agent has under way (they report back later).
  int get helpers =>
      _helpers.length +
      {
        ?_talk,
        ?_main,
        for (final h in _helpers) h.talk,
      }.fold(0, (n, t) => n + t.runner.background);
  bool get voiceOn => _phase != VoicePhase.off;

  bool _muted = false;

  /// Counts mutes, so a listen that spanned a mute (even one undone before it
  /// returned) drops what it heard.
  int _muteEpoch = 0;

  /// Voice is on but the mic is muted: the session stays (agy keeps its call,
  /// the voice server its agent); nothing the user says reaches it.
  bool get voiceMuted => voiceOn && _muted;

  /// Mic tap while voice is on: mute or unmute. Ending is [setVoice] false.
  Future<void> setMuted(bool on) async {
    if (!voiceOn || on == _muted) return;
    _muted = on;
    if (on) _muteEpoch++;
    _notify();
    if (_live != null) {
      await _ap?.agyAudioMute(on);
    } else if (_server != null) {
      _server!.mute(on);
    }
    // Android speech: the listen under way can't be cancelled (speechStop only
    // stops text-to-speech, which would cut the answer being read: mute is
    // not end). It runs out on its own; [_muteEpoch] drops what it heard and
    // the loop waits while muted.
  }

  VoiceApi? _voiceApi;
  String _voiceApiFor = '';

  /// agy's live voice call, while voice mode is on with agy.
  AgyLive? _live;

  /// A live call the agent turned off (`phone voice off`): its audio is
  /// already the phone's again; agy itself ends once its turn is done.
  AgyLive? _liveEnding;
  Timer? _liveEndingCap;

  /// "..., over": the turn for such a request ends voice (see [OverEnding]).
  final _over = OverEnding();
  Completer<String?>? _livePhoneAsk;
  String? _livePhoneAskQuestion;

  /// The custom voice server (SSH), while it is on.
  SpeechServerVoice? _server;
  SpeechAudioPlatform? get _speechAudio =>
      platform is SpeechAudioPlatform ? platform as SpeechAudioPlatform : null;

  Set<Process> get _activeTools => _talk?.tools ?? const {};

  void _killTools(Set<Process> tools) {
    for (final p in tools.toList()) {
      unawaited(killProcessTree(p));
    }
  }

  /// Stops the running agent turn (CLI process, API request, and any running
  /// bash tool process group) WITHOUT ending voice mode. Sets the activity
  /// to "stopped" so the blob and over-app pill reflect it immediately.
  void stopTurn() {
    final wasWorking = busy || activity.value.state.working;
    _runner?.stop();
    _apiSession?.stop();
    _killTools(_activeTools);
    if (wasWorking && !_disposed) {
      activity.value = const AgentActivity(
        ActivityState.done,
        title: 'stopped',
      );
      _notify();
    }
  }

  /// Tests: a turn is running (no runner needed).
  @visibleForTesting
  bool debugBusy = false;

  /// Tests: runs a prompt in place of a real agent.
  @visibleForTesting
  Future<String?> Function(String text)? debugPrompt;

  bool get busy =>
      debugBusy ||
      (_runner?.busy ?? false) ||
      (_apiSession?.busy ?? false) ||
      _activeTools.isNotEmpty;

  /// What the agent is doing now, for the blob over the rail.
  final ValueNotifier<AgentActivity> activity = ValueNotifier(
    AgentActivity.idle,
  );

  /// The blob was tapped away (a sticky state), or a new prompt starts.
  void clearActivity() => activity.value = AgentActivity.idle;

  AgentCli get cli => AgentCli.byName(
    shell.settings.agentBackend,
    model: shell.settings.agentModel,
    custom: shell.settings.customAgents,
  );

  /// The screen is off: nothing starts the kept-running agent until it's back.
  bool _screenOff = false;

  /// Screen off: the kept-running agent (agy) stops.
  void sleep() {
    _screenOff = true;
    // The voice server goes on with the screen off: its agent stays warm.
    if (_server == null) _runner?.sleep();
  }

  /// The user is back on the phone (unlocked, or the launcher in front again).
  Future<void> screenOn() async {
    _screenOff = false;
    await wake();
  }

  /// Screen on (and at start): the kept-running agent starts again on the same
  /// conversation, so the first message doesn't wait for it to start.
  Future<void> wake() async {
    final runner = _runner;
    final st = status;
    if (runner == null || st == null || _disposed || voiceOn || _screenOff) {
      return;
    }
    if (busy) {
      // Back while it answers: it keeps running after the answer.
      runner.cancelSleep();
      return;
    }
    if (_api) {
      runner.sleep(); // no CLI kept running for the API agent
      return;
    }
    final c = cli;
    if (c.liveArgv() != null && (!st.of(c).installed || !st.of(c).loggedIn)) {
      return;
    }
    // agy starts (or keeps) running; another agent ends it.
    await runner.wake(c);
  }

  /// What's installed and logged in; null until Linux is installed.
  AgentStatus? get status => _root == null ? null : AgentStatus(_root!);

  /// The saved API key for a voice provider, or empty.
  String keyFor(String provider) => _keys[provider] ?? '';

  @override
  void dispose() {
    _disposed = true;
    _taskPlatform?.setTaskRecordingListener(null);
    _taskPlatform?.setScheduledTaskRunner(null);
    activity.dispose();
    unawaited(_settingsSub?.cancel());
    _visionTimer?.cancel();
    if (_reportedActive) unawaited(_trigger?.voiceActive(false));
    _voiceControl?.setPhoneVoiceHandler(null);
    _inboxPlatform?.setInboxHandler(null);
    _inbox?.dispose();
    _calls?.dispose();
    _liveEndingCap?.cancel();
    _reportTimer?.cancel();
    for (final t in {?_talk, ?_main, for (final h in _helpers) h.talk}) {
      t.runner.stop();
      t.api?.stop();
      _killTools(t.tools);
      t.runner.sleep();
    }
    if (voiceOn) unawaited(_ap?.speechStop());
    if (_live != null) {
      _live!.kill();
      unawaited(_ap?.agyAudio(false));
    }
    _setPhoneVoiceState(false, live: false);
    if (_server != null) {
      // The server ends with ssh.
      unawaited(_server!.stop());
      _server = null;
    }
    super.dispose();
  }

  void _setPhoneVoiceState(bool active, {required bool live}) {
    final ap = _ap;
    if (ap is PhoneAskVoicePlatform) {
      final voicePlatform = ap as PhoneAskVoicePlatform;
      unawaited(voicePlatform.setPhoneVoiceState(active: active, live: live));
      voicePlatform.setLivePhoneAskHandler(
        active && live ? _answerLivePhoneAsk : null,
      );
    }
  }

  Future<String?> _answerLivePhoneAsk(Map<Object?, Object?> ask) async {
    final vs = _server;
    if (vs != null) {
      // The custom voice server: it says the question; the next thing heard answers.
      final q = ask['spoken']?.toString().trim();
      if (q == null || q.isEmpty || !vs.ready) return null;
      log([LogLine('  \u203a asked aloud: $q', LineKind.command)]);
      final answer = await vs.askUser(q);
      return answer;
    }
    final live = _live;
    final question = ask['spoken']?.toString().trim();
    if (live == null ||
        !live.live ||
        question == null ||
        question.isEmpty ||
        _livePhoneAsk != null) {
      return null;
    }
    final wait = Completer<String?>();
    _livePhoneAsk = wait;
    _livePhoneAskQuestion = 'Question from the agent: $question';
    await live.send(_livePhoneAskQuestion!);
    return wait.future
        .timeout(const Duration(minutes: 10), onTimeout: () => null)
        .whenComplete(() {
          if (identical(_livePhoneAsk, wait)) {
            _livePhoneAsk = null;
            _livePhoneAskQuestion = null;
          }
        });
  }

  void _acceptLivePhoneAsk(String text) {
    final wait = _livePhoneAsk;
    if (wait == null || wait.isCompleted || text == _livePhoneAskQuestion) {
      return;
    }
    wait.complete(text);
  }

  void _notify() {
    if (_disposed) return;
    _reportActive();
    notifyListeners();
  }

  PhoneVoiceControlPlatform? get _voiceControl =>
      platform is PhoneVoiceControlPlatform
      ? platform as PhoneVoiceControlPlatform
      : null;

  /// `phone voice off|status` from the agent (the phone bridge). "off" ends
  /// voice the way the user's own "voice off" does, for every voice mode:
  /// what is being said aloud stops, and the reply of the turn under way is
  /// shown but not spoken. With agy's live voice the call's mic and speaker
  /// are freed at once and agy ends after its turn (the agent that asked is
  /// agy itself: a `phone call` may come next in the same turn).
  Future<String> agentVoice(String action) async {
    if (action == 'status') return voiceOn ? 'on' : 'off';
    if (action != 'off') return 'error: usage: phone voice off|status';
    if (!voiceOn || _disposed) return 'voice is off';
    log([const LogLine('voice off (asked by the agent)')]);
    final live = _live;
    if (live != null) {
      _endLiveAfterTurn(live);
    } else {
      await setVoice(false);
    }
    return 'voice off';
  }

  void _endLiveAfterTurn(AgyLive live) {
    _over.reset();
    _liveEnding = live;
    _setPhoneVoiceState(false, live: false);
    _hearing = false;
    _phase = VoicePhase.off;
    _notify();
    // The phone's mic and speaker are free now (a phone call can have them).
    unawaited(_ap?.agyAudio(false));
    // Not in the call yet, or listening: no turn of agy's to wait for.
    final working =
        live.live &&
        (live.state == LiveState.thinking || live.state == LiveState.speaking);
    if (!working) {
      unawaited(live.stop());
      return;
    }
    // Else when agy is listening again (its turn done), or after a while.
    _liveEndingCap?.cancel();
    _liveEndingCap = Timer(const Duration(minutes: 3), () {
      if (identical(_live, live)) unawaited(live.stop());
    });
  }

  /// A voice turn is done: voice goes off when it was an "over" request and
  /// nothing new was heard meanwhile. True when it went off.
  bool _overEnded() {
    if (!_over.endTurn() || !voiceOn || _disposed) return false;
    log([const LogLine('voice off ("over")')]);
    return true;
  }

  // ------------------------------------------------------------------ inbox

  /// Calls from agents (`phone talk`).
  AgentCalls? _calls;

  AgentInbox? _inbox;
  AgentInboxPlatform? get _inboxPlatform =>
      platform is AgentInboxPlatform ? platform as AgentInboxPlatform : null;

  /// A turn for messages other agents left (`phone inbox`), on the home
  /// conversation like a scheduled task's. How it ends is all the same here:
  /// the phone side settles what it left open.
  Future<void> _inboxTurn(List<InboxMessage> messages) async {
    for (final m in messages) {
      final line = LogLine(inboxLogLine(m), LineKind.command);
      final at = stampLogLine(line);
      notices?.add(
        HomeNotice(
          id: 'inbox-${m.id}-${at.microsecondsSinceEpoch}',
          kind: HomeNoticeKind.inbox,
          title: '${m.from}: ${m.summary}',
          body: [
            m.summary,
            if (m.need case final need?) 'asks: $need',
          ].join('\n'),
          createdAt: at,
          historyAt: at,
        ),
      );
      log([
        line,
        if (m.need case final need?)
          LogLine(
            'asks: $need${m.options.isEmpty ? '' : ' (${m.options.join(', ')})'}',
          ),
      ]);
    }
    final turn = await _runTaskTurn(inboxTurnText(messages, voiceOn: voiceOn));
    if (!turn.ok && !_disposed) {
      log([
        LogLine(
          'the launcher passes it on itself'
          '${messages.any((m) => m.need != null) ? ' and asks you' : ''}',
        ),
      ]);
    }
  }

  VoiceTriggerPlatform? get _trigger => platform is VoiceTriggerPlatform
      ? platform as VoiceTriggerPlatform
      : null;
  bool _reportedActive = false;
  bool? _triggerOn;
  StreamSubscription<void>? _settingsSub;

  /// Tells the platform when voice mode turns on or off (it keeps the mic
  /// with the screen locked, and the voice button then turns it off).
  void _reportActive() {
    if (voiceOn == _reportedActive) return;
    _reportedActive = voiceOn;
    unawaited(_trigger?.voiceActive(voiceOn));
  }

  /// The voice button setting, as the platform should offer it.
  void _syncTrigger() {
    final on = shell.settings.voiceTrigger;
    if (on == _triggerOn) return;
    _triggerOn = on;
    unawaited(_trigger?.setVoiceTrigger(on));
  }

  /// The voice button was pressed (a headset, or the side button through the
  /// digital assistant): voice mode on, or off when it is on.
  Future<void> voiceTrigger() async {
    if (_disposed) return;
    if (shell.settings.voiceTrigger) await setVoice(!voiceOn);
    // The platform kept the mic ready for it (a foreground service): it ends
    // again if voice didn't come on (not set up, no mic, or turned off).
    _reportedActive = voiceOn;
    unawaited(_trigger?.voiceActive(voiceOn));
  }

  // ------------------------------------------------------------------ start

  /// Loads saved conversations and keys, finds Linux, installs missing
  /// agents in the background and warns when none is logged in.
  Future<void> init() async {
    final p = platform;
    if (p == null) return;
    _syncTrigger();
    _settingsSub ??= shell.changes.listen((_) {
      _syncTrigger();
      _visionSoon();
    });
    _taskPlatform?.setTaskRecordingListener(
      (payload) => unawaited(finishTaskRecording(payload)),
    );
    _taskPlatform?.setScheduledTaskRunner(executeScheduledTask);
    _voiceControl?.setPhoneVoiceHandler(agentVoice);
    if (platform case final AgentCallPlatform cp when _ap != null) {
      final ap = _ap!;
      _calls ??= AgentCalls(
        platform: cp,
        audio: _speechAudio,
        exec: ap.userlandExec,
        start: _start,
        server: () {
          final s = shell.settings;
          return s.speechServerTarget.isEmpty || s.speechServerCommand.isEmpty
              ? null
              : (target: s.speechServerTarget, command: s.speechServerCommand);
        },
        phoneSpeech: (text) async => (await ap.speech(['say', text])).ok,
        phoneListen: () => platform is VoiceListenPlatform
            ? (platform as VoiceListenPlatform).voiceListen(15)
            : ap.speech(const ['listen', '15']),
        voiceOff: () => setVoice(false),
        log: (from, lines) {
          final line = LogLine('call: $from', LineKind.command);
          stampLogLine(line);
          log([line, for (final l in lines) LogLine(l)]);
          _notify();
        },
        onChanged: _notify,
      );
    }
    if (_inboxPlatform case final ip?) {
      final inbox = _inbox ??= AgentInbox(
        platform: ip,
        busy: () => busy,
        run: _inboxTurn,
        window: inboxWindow,
      );
      ip.setInboxHandler(() => unawaited(inbox.fetch()));
      unawaited(inbox.fetch()); // left from before a restart
    }
    try {
      _dataDir = await p.privateDir();
      final raw = await File('$_dataDir/agent.json').readAsString();
      final j = jsonDecode(raw);
      if (j is Map) {
        final s = j['sessions'];
        if (s is Map) {
          _sessions = {
            for (final e in s.entries)
              if (e.value is String) '${e.key}': e.value as String,
          };
        }
        final k = j['keys'];
        if (k is Map) {
          _keys = {
            for (final e in k.entries)
              if (e.value is String) '${e.key}': e.value as String,
          };
        }
        if (j['installTriedAt'] is int) {
          _installTriedAt = j['installTriedAt'] as int;
        }
      }
    } catch (_) {}
    await refresh();
    if (!_disposed) _inbox?.start();
  }

  Future<void> _saving = Future.value();

  /// Saves one after another, each whole (a temp file renamed over the old),
  /// so a quick second save can't leave a half-written file.
  Future<void> _save() => _saving = _saving.then((_) async {
    final dir = _dataDir;
    if (dir == null) return;
    try {
      // Private app storage; the keys never go into exported settings.
      final tmp = File('$dir/agent.json.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'sessions': _sessions,
          'keys': _keys,
          'installTriedAt': _installTriedAt,
        }),
      );
      await tmp.rename('$dir/agent.json');
    } catch (_) {}
  });

  /// Done once everything changed so far is on disk.
  @visibleForTesting
  Future<void> get saved => _saving;

  /// Looks for Linux again (after it was installed in a tab) and acts on it.
  Future<void> refresh() async {
    final p = platform;
    final ap = _ap;
    if (p == null || ap == null) return;
    if (_root == null) {
      try {
        if (!await p.bootstrapInstalled()) return;
        _root = (await ap.userlandExec(const ['true']))?.workingDirectory;
      } catch (_) {}
      if (_root == null) return;
      _talk = _main = _conversation(ap, _sessions);
      unawaited(syncVision());
      unawaited(_migrateFallbackTasksToRootfs());
      _notify();
    }
    final st = status!;
    if (!st.allInstalled) {
      unawaited(_installInBackground());
    } else {
      unawaited(_warnIfLoggedOut());
    }
    unawaited(() async {
      // Started in the background with the screen off (a restart): wait for it.
      try {
        if (!await ap.screenInteractive()) _screenOff = true;
      } catch (_) {}
      await wake();
    }());
  }

  /// Warns once, in red, when the home agent picked in the settings can't
  /// answer: a CLI agent that is installed but not logged in, or (agent: api)
  /// an active API profile that is missing or has no usable key. Other CLI
  /// agents' logins don't matter: an API agent with a working profile, or a
  /// logged-in CLI agent, gets no warning.
  Future<void> _warnIfLoggedOut() async {
    if (_warned) return;
    final problem = await _credentialProblem();
    if (problem == null || _warned || _disposed) return;
    _warned = true;
    log([LogLine(problem, LineKind.error)]);
  }

  /// Why the selected home agent has no usable credentials, or null.
  @visibleForTesting
  Future<String?> credentialProblem() => _credentialProblem();

  Future<String?> _credentialProblem() async {
    if (_api) {
      if (platform is! ApiKeyStore) return null;
      return (await _activeApiConfig()).problem;
    }
    final st = status;
    if (st == null) return null;
    final c = cli;
    final state = st.of(c);
    // Not installed yet: the background install reports that.
    if (!state.installed || state.loggedIn) return null;
    final others = st.ready();
    return 'not logged in to ${c.name}: the home bar runs known commands only. log in: agent login'
        '${others.isEmpty ? '' : '  (logged in: ${others.join(', ')}; switch: agent use ${others.first})'}';
  }

  /// `tl-agents install` without a tab, at most every six hours.
  Future<void> _installInBackground({bool force = false}) async {
    final ap = _ap;
    if (ap == null || _installing) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force &&
        now - _installTriedAt < const Duration(hours: 6).inMilliseconds) {
      unawaited(_warnIfLoggedOut());
      return;
    }
    _installing = true;
    _installTriedAt = now;
    unawaited(_save());
    final missing = [
      for (final c in AgentCli.all)
        if (c.installedByDefault && !status!.of(c).installed) c.name,
    ];
    log([
      LogLine(
        'installing ${missing.join(', ')} in Linux (in the background)...',
      ),
    ]);
    var ok = false;
    final output = <String>[];
    try {
      final command = await ap.userlandExec([
        'tl-agents',
        'install',
        ...missing,
      ]);
      if (command != null) {
        final process = await _start(command);
        unawaited(process.stdin.close().catchError((_) {}));
        final lines = StreamGroup2.merge(process.stdout, process.stderr);
        await for (final l in lines) {
          if (l.trim().isNotEmpty) output.add(l.trim());
        }
        ok = await process.exitCode.timeout(const Duration(minutes: 1)) == 0;
      }
    } catch (e) {
      output.add('$e');
    }
    _installing = false;
    final st = status!;
    final now2 = [
      for (final c in AgentCli.all)
        if (st.of(c).installed) c.name,
    ];
    log([
      if (ok)
        LogLine('installed in Linux: ${now2.join(', ')}')
      else
        LogLine(
          'could not install ${[for (final m in missing)
            if (!now2.contains(m)) m].join(', ')}'
          '${output.isEmpty ? '' : ': ${oneLine(output.last, 140)}'}. retry: agent install',
          LineKind.error,
        ),
    ]);
    _notify();
    unawaited(_warnIfLoggedOut());
  }

  // ------------------------------------------------------------------ requests

  /// Carries out what a command asked for. [fallback] is what the shell would
  /// have printed for an unknown command (shown when no agent can answer).
  /// Returns the answer to say in voice mode.
  Future<String?> handle(
    AgentRequest r, {
    List<LogLine> fallback = const [],
    bool voice = false,
  }) async {
    switch (r.kind) {
      case AgentRequestKind.prompt:
        if (debugPrompt case final prompt?) return prompt(r.text);
        return _prompt(r.text, fallback: fallback, voice: voice);
      case AgentRequestKind.status:
        _showStatus();
        unawaited(wake());
      case AgentRequestKind.login:
        await _login(r.text);
      case AgentRequestKind.reset:
        if (_live != null || _server != null) await setVoice(false);
        // Also while a helper has the old one: this is the user's from now on.
        _main = _talk;
        _recent.clear();
        _talk?.news.clear();
        _runner?.reset(cli.name);
        _apiSession?.reset();
        _talk?.apiSignature = '';
        _talk?.apiPromptSignature = '';
        _voiceApi = null;
        log([LogLine('new conversation with ${cli.name}')]);
        unawaited(wake());
      case AgentRequestKind.open:
        if (!_needLinux()) return null;
        if (cli.custom) {
          log([
            LogLine(
              '${cli.name} is your own command; it has no screen to open',
              LineKind.error,
            ),
          ]);
          return null;
        }
        if (!status!.of(cli).installed) {
          log([
            LogLine(
              '${cli.name} is not installed in Linux. run: agent install',
              LineKind.error,
            ),
          ]);
          return null;
        }
        await openTab(cli.openCommand(_sessions[cli.name]));
      case AgentRequestKind.install:
        if (!_needLinux()) return null;
        await openTab('tl-agents install');
      case AgentRequestKind.stop:
        if (voiceOn) await setVoice(false);
        if (busy || activity.value.state.working) {
          stopTurn();
        } else if (_helpers.isNotEmpty) {
          log([
            LogLine(
              'stopped: ${[for (final h in _helpers) h.task].join('; ')}',
            ),
          ]);
          stopHelpers();
        } else {
          log([const LogLine('nothing is running')]);
        }
      case AgentRequestKind.voice:
        if (r.text == 'speaker' || r.text.startsWith('speaker ')) {
          await _speaker(r.text.substring('speaker'.length).trim());
          return null;
        }
        await setVoice(
          r.text == 'on' ? true : (r.text == 'off' ? false : !voiceOn),
        );
    }
    return null;
  }

  bool _needLinux() {
    if (_root != null) return true;
    log([
      const LogLine(
        'the agent runs in Linux, which is not installed yet: open a terminal tab (+) once',
        LineKind.error,
      ),
    ]);
    unawaited(refresh());
    return false;
  }

  void _showStatus() {
    final st = status;
    if (st == null) {
      _needLinux();
      return;
    }
    log([
      for (final c in AgentCli.all)
        LogLine(
          '${c.name.padRight(7)}${st.of(c).installed ? 'installed' : 'not installed'}'
          '${st.of(c).installed ? (st.of(c).loggedIn ? ', logged in' : ', not logged in') : ''}'
          '${c.name == cli.name ? '  (in use)' : ''}',
        ),
      for (final c in shell.settings.customAgents)
        LogLine(
          '${c.name.padRight(7)}your command${c.name == cli.name ? '  (in use)' : ''}',
        ),
      LogLine(
        'voice: ${_voiceSource() ?? 'not available (log in to ${cli.name}, or add an API key in settings > agent)'}',
      ),
      for (final h in _helpers)
        LogLine('helper at work (${h.age}): ${h.task}   agent stop ends it'),
      if (st.ready().isEmpty)
        const LogLine(
          'log in: agent login [claude|codex|agy|grok]   switch: agent use <name>',
        ),
    ]);
  }

  Future<void> _login(String name) async {
    if (!_needLinux()) return;
    if (shell.settings.customAgent(name) != null) {
      log([
        LogLine(
          '$name is your own command: nothing to log in to',
          LineKind.error,
        ),
      ]);
      return;
    }
    final c = AgentCli.byName(name);
    final installed = status!.of(c).installed;
    await openTab(
      installed
          ? c.loginCommand
          : 'tl-agents install ${c.name} && ${c.loginCommand}',
    );
  }

  /// Whether the camera button can be shown (the platform has the camera).
  bool get canTakePhoto => _cameraPlatform != null;

  /// The image task: opens the full-screen camera and sends the captioned
  /// photo to the agent ([sendPhoto], or [send]); [voice] from the voice pill.
  Future<String?> takePhoto({
    bool voice = false,
    Future<String?> Function(CameraShot shot)? send,
  }) async {
    final camera = _cameraPlatform;
    if (camera == null) return null;
    CameraShot? shot;
    try {
      shot = await camera.takePhotoTask();
    } catch (e) {
      log([LogLine('camera: $e', LineKind.error)]);
      return null;
    }
    if (shot == null || _disposed) return null;
    return send != null ? send(shot) : sendPhoto(shot, voice: voice);
  }

  /// "Choose from gallery" by the camera button: Android's photo picker. The
  /// picked photo, copied into ~/images and not captioned yet, or null when
  /// closed or it failed (said in the log). The caption step comes after, in
  /// the UI, which then sends it with [sendPhoto] like a camera photo.
  Future<CameraShot?> pickGalleryPhoto() async {
    final camera = _cameraPlatform;
    if (camera == null) return null;
    try {
      final shot = await camera.pickGalleryPhoto();
      return shot == null || _disposed ? null : shot;
    } catch (e) {
      log([LogLine('gallery: $e', LineKind.error)]);
      return null;
    }
  }

  /// A photo for the agent, its caption the user's instruction. The home bar's
  /// agent gets it as a typed line would go: the API agent with the image
  /// attached, a terminal agent (Claude and the others) with its path and
  /// told to look at it. From the voice pill ([voice], while voice is on) the
  /// voice agent gets it and its answer is said.
  Future<String?> sendPhoto(CameraShot shot, {bool voice = false}) async {
    log([
      LogLine(
        shot.caption.isEmpty ? 'photo ${shot.path}' : 'photo: ${shot.caption}',
        LineKind.command,
      ),
    ]);
    // Attached only where it reaches the API agent itself (not a voice
    // server or a live call, which take typed lines as text).
    final linux = shot.path.startsWith('/') && _server == null && _live == null;
    if (!voice || !voiceOn) {
      return _prompt(
        photoPrompt(shot, attached: _api && linux),
        fallback: const [],
        voice: false,
        images: _api && linux ? [shot.path] : const [],
      );
    }
    final vs = _server;
    if (vs != null) {
      vs.typed(photoPrompt(shot, attached: false));
      return null;
    }
    final live = _live;
    if (live != null) {
      await live.send(_cliPrompt(photoPrompt(shot, attached: false)));
      return null;
    }
    // The voice loop's agent: drop anything heard meanwhile, answer, say it.
    _muteEpoch++;
    _phase = VoicePhase.thinking;
    _notify();
    final provider = shell.settings.voiceProvider;
    final api = _api && linux && (provider == 'agent' || provider == 'server');
    final answer = provider == 'agent' || provider == 'server'
        ? await _prompt(
            photoPrompt(shot, attached: api),
            fallback: const [],
            voice: true,
            images: api ? [shot.path] : const [],
          )
        : await _askApi(provider, photoPrompt(shot, attached: false));
    final ap = _ap;
    final speakable = _speakable(answer ?? '');
    if (ap != null && voiceOn && !_disposed && speakable.isNotEmpty) {
      _muteEpoch++;
      _phase = VoicePhase.speaking;
      _notify();
      await ap.speech(['say', speakable]);
      _muteEpoch++;
    }
    if (voiceOn && !_disposed) {
      _phase = VoicePhase.listening;
      _notify();
    }
    return answer;
  }

  /// What the agent is told with a photo: the caption as the instruction (or
  /// a plain "look at it"), then where the photo is. [attached]: the model gets
  /// the image itself with the message (the API agent); otherwise it is told
  /// to open the file.
  @visibleForTesting
  static String photoPrompt(CameraShot shot, {required bool attached}) {
    final ask = shot.caption.trim().isEmpty
        ? shot.fromGallery
              ? 'Look at this photo from my phone gallery and help me with what is in it.'
              : 'Look at this photo I just took with my phone camera and help me with what is in it.'
        : shot.caption.trim();
    if (shot.fromGallery) {
      return attached
          ? '$ask\n\n[Photo from the phone gallery, attached above; it is saved at ${shot.path}]'
          : '$ask\n\n[I picked a photo from the phone gallery: ${shot.path}. '
                'View that image file (with your image viewing tool) before answering.]';
    }
    return attached
        ? '$ask\n\n[Photo from the phone camera, attached above; it is saved at ${shot.path}]'
        : '$ask\n\n[I took a photo with the phone camera: ${shot.path}. '
              'View that image file (with your image viewing tool) before answering.]';
  }

  Future<String?> _prompt(
    String text, {
    required List<LogLine> fallback,
    required bool voice,
    List<String> images = const [],
  }) async {
    final st = status;
    if (_ap == null) {
      log(fallback);
      return null;
    }
    if (_api) {
      final problem = await _ensureApiSession();
      if (problem != null) {
        log([...fallback, LogLine(problem, LineKind.error)]);
        return voice ? 'The API agent is not set up yet.' : null;
      }
    }
    if (st == null && !_api) {
      log([
        ...fallback,
        const LogLine(
          '(the agent needs Linux: open a terminal tab (+) once)',
          LineKind.error,
        ),
      ]);
      unawaited(refresh());
      return null;
    }
    final c = cli;
    final state = _api ? null : st!.of(c);
    if (state != null && (!state.installed || !state.loggedIn)) {
      final others = st!.ready();
      log([
        ...fallback,
        LogLine(
          !state.installed
              ? '${c.name} is not installed in Linux: only known commands work. run: agent install'
              : 'not logged in to ${c.name}: only known commands work. log in: agent login'
                    '${others.isEmpty ? '' : '  (logged in: ${others.join(', ')}; switch: agent use ${others.first})'}',
          LineKind.error,
        ),
      ]);
      if (!state.installed) unawaited(_installInBackground());
      return null;
    }
    final resolvedPrompt = await _expandNamedTaskInput(text);
    // Typed while voice is on: something new, so an "over" turn keeps voice on.
    if (!voice && voiceOn) _over.heard();
    final vs = _server;
    if (vs != null && !voice) {
      // The voice server is on: typed lines are answered aloud too, in turn.
      vs.typed(resolvedPrompt);
      return null;
    }
    final live = _live;
    if (live != null && c.name == 'agy' && !voice && !_api) {
      // Voice is on: typed lines go into the call, on the same conversation.
      await live.send(_cliPrompt(resolvedPrompt));
      return null;
    }
    if (busy) {
      log([
        const LogLine(
          'the agent is still answering. agent stop ends it',
          LineKind.error,
        ),
      ]);
      return null;
    }
    final prompt = voice ? '$_voicePromptNote $resolvedPrompt' : resolvedPrompt;
    _notify();
    final answer = await _turn(c, prompt, images: images, said: text);
    _notify();
    if (answer.error != null) return voice ? 'Sorry, ${answer.error}' : null;
    return answer.text;
  }

  // ------------------------------------------------------------ tapon vision

  Timer? _visionTimer;

  /// What was last written to (or removed from) the vision file; null: not
  /// yet this run.
  String? _visionWritten;

  /// Settings changed: write the vision file a moment later (several
  /// changes in a row are written once).
  void _visionSoon() {
    _visionTimer?.cancel();
    _visionTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(syncVision());
    });
  }

  /// Writes the active API profile's endpoint, model and key to
  /// `~/.config/terminal-launcher/vision.json` (mode 600), where `tapon`
  /// finds the model it asks where to tap; removes it when no profile can
  /// run. Whatever the agent backend is: any agent in Linux may use tapon.
  /// Never logs the key.
  Future<void> syncVision() async {
    final root = _root;
    if (root == null || _disposed) return;
    final profile = shell.settings.activeApiProfile;
    var key = '';
    if (profile != null && platform is ApiKeyStore) {
      try {
        key =
            (await (platform as ApiKeyStore).getApiKey(profile.keyName))
                ?.trim() ??
            '';
      } catch (_) {}
    }
    final json = apiVisionJson(profile, key) ?? '';
    if (json == _visionWritten) return;
    final file = File('$root/root/$apiVisionFile');
    try {
      if (json.isEmpty) {
        if (await file.exists()) await file.delete();
      } else {
        await file.parent.create(recursive: true);
        // Made private before the key goes in, then moved into place.
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString('');
        await _chmod600(tmp.path);
        await tmp.writeAsString('$json\n', flush: true);
        await tmp.rename(file.path);
      }
      _visionWritten = json;
    } catch (_) {
      // Linux not ready or storage full: tried again on the next change.
    }
  }

  static Future<void> _chmod600(String path) async {
    try {
      await Process.run('chmod', ['600', path]);
    } catch (_) {}
  }

  /// The home chat is the direct-API agent (settings, agent: api).
  bool get _api => shell.settings.agentBackend == 'api';

  /// The active API profile's config with its saved key, or (config null)
  /// what is missing, as the user should read it (never containing the key).
  Future<({ApiAgentConfig? config, String? problem})> _activeApiConfig() async {
    // Only the active profile: its own address, key, model and options.
    final profile = shell.settings.activeApiProfile;
    if (profile == null) {
      return (
        config: null,
        problem: 'API agent: no API profile yet. Add one: long press the home screen, agent',
      );
    }
    final keys = platform is ApiKeyStore ? platform as ApiKeyStore : null;
    String? key;
    try {
      key = (await keys?.getApiKey(profile.keyName))?.trim();
    } catch (_) {
      key = null;
    }
    final config = apiConfigForProfile(profile, key ?? '');
    if (config.problem.isNotEmpty) {
      return (
        config: null,
        problem:
            'API agent (${profile.name}): ${config.problem}. Add it: long press the home screen, agent',
      );
    }
    return (config: config, problem: null);
  }

  /// Makes [_apiSession] match the settings and the saved key; null when it
  /// can run, else what the user should do (never containing the key).
  Future<String?> _ensureApiSession() async {
    final ap = _ap;
    final keys = platform is ApiKeyStore ? platform as ApiKeyStore : null;
    if (ap == null || keys == null) {
      return 'the API agent is not available here';
    }
    if (_root == null) {
      unawaited(refresh());
      return '(the API agent needs Linux: open a terminal tab (+) once)';
    }
    final s = shell.settings;
    unawaited(syncVision());
    final (:config, :problem) = await _activeApiConfig();
    if (config == null) return problem;
    final signature =
        '${config.provider}|${config.effectiveModel}|${config.effectiveBaseUrl}|'
        '${config.effort}|${config.fast}|${config.thinking}|'
        '${config.apiKey.hashCode}';
    // The system prompt is built from the files in Linux (rules, the phone
    // skill, ~/AGENTS.md, ~/memory/about-me.md, ~/phone-lessons): built again
    // when one of them changes (path, mtime, size) or the setting does.
    final files = ApiPromptFiles(_root!);
    final ask = s.askBeforeActing;
    final promptSignature = '$ask|${files.signature()}';
    if (_apiSession == null || _apiSessionSignature != signature) {
      if (_apiSession?.busy ?? false) {
        return null; // keep the running one until it ends
      }
      _apiSession?.stop();
      final talk = _talk!;
      final tools = talk.tools;
      talk.api = apiSessionFactory != null
          ? apiSessionFactory!(
              config: config,
              shell: (command) => _shell(
                ap,
                command,
                limit: const Duration(minutes: 10),
                tools: tools,
              ),
              system: files.systemPrompt(askBeforeActing: ask),
              imageReader: (path) => _readVoiceImage(ap, path),
            )
          : ApiAgentSession(
              config: config,
              shell: (command) => _shell(
                ap,
                command,
                limit: const Duration(minutes: 10),
                tools: tools,
              ),
              imageReader: (path) => _readVoiceImage(ap, path),
              system: files.systemPrompt(askBeforeActing: ask),
              onStop: () => _killTools(tools),
            );
      talk.apiSignature = signature;
      talk.apiPromptSignature = promptSignature;
    } else if (_talk!.apiPromptSignature != promptSignature &&
        !_apiSession!.busy) {
      // Same config, changed files: the conversation is kept, with the new prompt.
      _apiSession!.system = files.systemPrompt(askBeforeActing: ask);
      _talk!.apiPromptSignature = promptSignature;
    }
    return null;
  }

  /// The events of one turn, from the CLI runner or the API session.
  Stream<AgentEvent> _agentRun(
    AgentRunner runner,
    AgentCli c,
    String prompt, {
    bool deltas = false,
    List<String> images = const [],
    String? said,
  }) {
    final api = _apiSession;
    final full = _withNews(prompt);
    // With [said] (a request of the user's) the pieces are always asked for:
    // they tell an answer being given from work going on.
    final pieces = deltas || said != null;
    final turn = _api && api != null
        ? api.run(full, deltas: pieces, images: images)
        // The CLI agents read rules.md themselves; the stricter approval mode
        // rides along with each message while the setting is on.
        : said == null
        ? runner.run(c, _cliPrompt(full))
        : _runOrRestart(runner, c, _cliPrompt(full));
    if (said == null) return turn;
    return handOffWhenLong(
      turn,
      deltas: deltas,
      limits: handOff,
      may: () => !_disposed && _helpers.length < _maxHelpers,
      onHandOff: (result) => _becomeHelper(said, result),
    );
  }

  /// A turn that starts a new conversation when the agent no longer has the
  /// saved one, also when that takes so long that it is a helper's by then.
  Stream<AgentEvent> _runOrRestart(
    AgentRunner runner,
    AgentCli c,
    String prompt,
  ) async* {
    var began = false;
    await for (final e in runner.run(c, prompt, deltas: true)) {
      if (!began &&
          e.kind == AgentEventKind.error &&
          _noConversation(runner, c, e.text)) {
        break;
      }
      began = true;
      yield e;
    }
    if (began) return;
    runner.reset(c.name);
    yield* runner.run(c, prompt, deltas: true);
  }

  // ---------------------------------------------------------------- helpers

  /// More at once would only slow the phone down: the next stays a turn.
  static const _maxHelpers = 4;
  static const handedOver =
      'This one takes a while, so a helper is on it. I\'ll tell you when it\'s done.';

  /// The activity's title then: a short note, not an answer to open.
  static const handedOverTitle = 'handed to a helper';

  _Conversation _conversation(AgentPlatform ap, Map<String, String> sessions) {
    late final _Conversation talk;
    talk = _Conversation(
      AgentRunner(
        exec: ap.userlandExec,
        start: _start,
        sessions: sessions,
        onSessionsChanged: (s) {
          if (!identical(talk, _main)) return;
          _sessions = s;
          unawaited(_save());
        },
      ),
    );
    talk.runner.later.listen((e) => _onLater(talk, e));
    talk.runner.onBackgroundChanged = _notify;
    return talk;
  }

  /// The running turn for [said] goes on as a helper, conversation and all;
  /// the home bar goes on in another one that knows what was said last.
  String _becomeHelper(String said, Future<HelperResult> result) {
    final helper = _Helper(_talk!, oneLine(said, 120));
    _helpers.add(helper);
    _remember(said, '(handed to a helper)', by: helper.talk);
    final next = _talk = _conversation(_ap!, const {});
    next.news.add(
      'This is the user\'s home chat, continued while a helper works on a longer request. '
      'Answer new requests yourself.'
      '${_recent.isEmpty ? '' : '\nSaid last:\n${_recent.join('\n')}'}',
    );
    unawaited(result.then((r) => _helperDone(helper, r)));
    // Voice is on: warm it up, so the next thing said isn't kept waiting.
    if (_server != null) unawaited(next.runner.wake(cli.streaming()));
    _notify();
    return handedOver;
  }

  /// What was said, for the conversations that weren't there ([by] was).
  void _remember(String said, String answer, {_Conversation? by}) {
    final line = 'User: ${oneLine(said, 400)}\nYou: ${oneLine(answer, 600)}';
    _recent.add(line);
    if (_recent.length > 6) _recent.removeAt(0);
    final main = _main;
    if (main != null && !identical(main, by ?? _talk)) main.addNews(line);
  }

  /// [prompt] with what this conversation missed, and who is at work.
  String _withNews(String prompt) {
    final talk = _talk;
    final notes = [
      ...?talk?.news,
      if (_helpers.isNotEmpty)
        'Helpers at work now; never redo their job, and leave the phone\'s screen alone if one is using it: '
            '${[for (final h in _helpers) '"${h.task}" (${h.age})'].join('; ')}. '
            'They report by themselves; the user can end them with: agent stop.',
    ];
    talk?.news.clear();
    return notes.isEmpty
        ? prompt
        : '[From the launcher:\n${notes.join('\n')}]\n\n$prompt';
  }

  void _helperDone(_Helper helper, HelperResult result) {
    _helpers.remove(helper);
    if (_disposed) return;
    if (result.error != 'stopped') {
      helper.result = result;
      _finished.add(helper);
      final news =
          'A helper finished "${helper.task}". ${result.error == null ? 'Its answer' : 'It failed (${result.error}). It last said'}: '
          '${result.text.length > 3000 ? '${result.text.substring(0, 3000)}...' : result.text}';
      for (final t in {?_talk, ?_main}) {
        if (!identical(t, helper.talk)) t.addNews(news);
      }
    }
    if (_screenOff && _server == null ||
        !identical(helper.talk, _main) && !identical(helper.talk, _talk)) {
      helper.talk.runner.sleep();
    }
    _notify();
    _settleHelpers();
  }

  /// Between turns: tells the user what helpers finished, and goes back to the
  /// user's own conversation once it is free.
  void _settleHelpers() {
    _reportTimer?.cancel();
    _reportTimer = null;
    if (_disposed) return;
    final back =
        !identical(_talk, _main) &&
        !_helpers.any((h) => identical(h.talk, _main));
    if (_finished.isEmpty && !back) return;
    // The conversation gone back to may still be closing its last turn.
    final closing = back && (_main!.runner.busy || (_main!.api?.busy ?? false));
    if (busy || closing || activity.value.state.working) {
      _reportTimer = Timer(const Duration(milliseconds: 300), _settleHelpers);
      return;
    }
    if (back) {
      final side = _talk!;
      _talk = _main;
      side.runner.sleep();
      if (_server != null) {
        unawaited(_runner!.wake(cli.streaming()));
      } else {
        unawaited(wake());
      }
    }
    for (final h in _finished.toList()) {
      _report(h);
    }
    _finished.clear();
    _notify();
  }

  /// A helper's answer, as an entry of its own.
  void _report(_Helper helper) {
    final (:text, :error) = helper.result!;
    final name = _agentName(cli);
    final said = text.trim();
    final line = LogLine('helper: ${helper.task}', LineKind.command);
    stampLogLine(line);
    log([
      line,
      if (said.isNotEmpty)
        for (final l in said.split('\n')) LogLine(l),
      if (error != null) LogLine('$name: $error', LineKind.error),
    ]);
    // Shown as any answer is: on home, over another app, or once back.
    activity.value = AgentActivity(
      ActivityState.thinking,
      title: 'thinking',
      detail: name,
    );
    activity.value =
        activityForEvent(
          error == null
              ? AgentEvent(AgentEventKind.done, said.isEmpty ? 'done' : said)
              : AgentEvent(AgentEventKind.error, error),
          activity.value,
          agent: name,
        ) ??
        const AgentActivity(ActivityState.done, title: 'done');
    final aloud = error != null
        ? 'The helper could not finish: ${helper.task}. ${oneLine(error, 140)}'
        : said.isEmpty
        ? 'The helper is done: ${helper.task}'
        : said;
    if (_server != null) {
      _server!.announce(_speakable(aloud));
    } else if (voiceOn && _live == null) {
      _toSay.add(_speakable(aloud));
    }
  }

  /// Said by the phone's own voice before it listens again.
  final List<String> _toSay = [];

  AgentActivity? _activityFor(AgentEvent e, String name) =>
      e.kind == AgentEventKind.done && e.text == handedOver
      ? const AgentActivity(
          ActivityState.done,
          title: handedOverTitle,
          detail: handedOver,
        )
      : activityForEvent(e, activity.value, agent: name);

  /// Ends the background helpers; nothing of theirs is reported.
  void stopHelpers() {
    for (final h in _helpers.toList()) {
      h.talk.runner.stop();
      h.talk.api?.stop();
      _killTools(h.talk.tools);
    }
  }

  /// [prompt] for a CLI agent: with [askBeforeActingNote] first while the
  /// "Ask before acting" setting is on.
  String _cliPrompt(String prompt) => shell.settings.askBeforeActing
      ? '[$askBeforeActingNote]\n$prompt'
      : prompt;

  /// The name shown in the log and the blob for the chat's agent.
  String _agentName(AgentCli c) => _api ? 'api' : c.name;

  Future<({String text, String? error})> _turn(
    AgentCli c,
    String prompt, {
    List<String> images = const [],
    String? said,
  }) async {
    final runner = _runner;
    if (runner == null) return (text: '', error: 'Linux is not ready');
    final talk = _talk;
    var last = '';
    String? error;
    final name = _agentName(c);
    activity.value = AgentActivity(
      ActivityState.thinking,
      title: 'thinking',
      detail: name,
    );
    await for (final e in _agentRun(
      runner,
      c,
      prompt,
      images: images,
      said: said,
    )) {
      final next = _disposed ? null : _activityFor(e, name);
      if (next != null) activity.value = next;
      switch (e.kind) {
        case AgentEventKind.text:
          last = e.text;
          log([for (final l in e.text.split('\n')) LogLine(l)]);
        case AgentEventKind.tool:
          log([LogLine('  › ${e.text}', LineKind.command)]);
        case AgentEventKind.done:
          if (e.text.isNotEmpty && e.text != last) {
            last = e.text;
            log([for (final l in e.text.split('\n')) LogLine(l)]);
          }
        case AgentEventKind.error:
          error = e.text;
          log([LogLine('$name: ${e.text}', LineKind.error)]);
        case AgentEventKind.session ||
            AgentEventKind.delta ||
            AgentEventKind.background:
          break;
      }
      _notify();
    }
    // Only an explicit phone ask changes activity to needs-you.  Punctuation
    // in an ordinary model reply is not a reliable request for interaction.
    if (!_disposed && activity.value.state.working) {
      // A turn that ended without saying how still ends the blob's work.
      activity.value = AgentActivity(
        ActivityState.done,
        title: 'done',
        detail: oneLine(last, 200),
      );
    }
    if (said != null && error == null && identical(talk, _talk)) {
      _remember(said, last);
    }
    return (text: last, error: error);
  }

  // ------------------------------------------------------------------ voice

  /// Who would answer in voice mode now, or null when nobody can.
  String? _voiceSource() {
    final provider = shell.settings.voiceProvider;
    if (provider == 'server') {
      final st = status;
      final s = shell.settings;
      if (_root == null || _speechAudio == null || st == null) return null;
      if (s.speechServerTarget.isEmpty || s.speechServerCommand.isEmpty) {
        return null;
      }
      final state = st.of(cli);
      return state.installed && state.loggedIn
          ? '${voiceProviderTitles['server']}, ${cli.name} answers'
          : null;
    }
    if (provider != 'agent') {
      return keyFor(provider).isEmpty ? null : voiceProviderTitles[provider];
    }
    if (shell.settings.agentBackend == 'api') {
      return _ap == null ? null : 'API agent';
    }
    final st = status;
    if (st == null) return null;
    final state = st.of(cli);
    return state.installed && state.loggedIn ? cli.title : null;
  }

  bool get voiceAvailable => _voiceSource() != null;

  Future<void> saveKey(String provider, String key) async {
    final k = key.trim();
    if (k.isEmpty) {
      _keys = {..._keys}..remove(provider);
    } else {
      _keys = {..._keys, provider: k};
    }
    _voiceApi = null;
    await _save();
    _notify();
  }

  Future<void> setVoice(bool on) async {
    if (on == voiceOn) return;
    if (on && (_calls?.talking ?? false)) {
      log([const LogLine('voice: you are in a call', LineKind.error)]);
      return;
    }
    _over.reset();
    if (on && _live != null) {
      // A call the agent turned off, still finishing its turn: ended now.
      await _live!.stop();
      if (_live != null) return;
    }
    if (!on && _live != null) {
      // The call ends, then agy; onEnded turns voice off.
      await _live!.stop();
      return;
    }
    if (!on && _server != null) {
      // bye, then ssh ends (and the server with it); onEnded turns voice off.
      final vs = _server!;
      await vs.stop();
      if (identical(_server, vs)) _serverEnded(vs, null);
      return;
    }
    if (!on) {
      _setPhoneVoiceState(false, live: false);
      _phase = VoicePhase.off;
      _notify();
      await _ap?.speechStop();
      return;
    }
    // A second tap while the first is still asking for the mic: one start.
    if (_voiceStarting) return;
    _voiceStarting = true;
    try {
      await _voiceOn();
    } finally {
      _voiceStarting = false;
    }
  }

  var _voiceStarting = false;

  Future<void> _voiceOn() async {
    _muted = false;
    _hearing = false;
    final ap = _ap;
    if (ap == null) {
      log([const LogLine('voice: not available here', LineKind.error)]);
      return;
    }
    if (!voiceAvailable) {
      log([
        LogLine(
          shell.settings.voiceProvider == 'server'
              ? (_root == null
                    ? 'voice: the voice server needs Linux: open a terminal tab (+) once'
                    : shell.settings.speechServerTarget.isEmpty ||
                          shell.settings.speechServerCommand.isEmpty
                    ? 'voice: set up the voice server first: voice server <ssh target> <command> (or long press the home screen, agent)'
                    : 'voice: the voice server needs ${cli.name} logged in (agent login)')
              : shell.settings.voiceProvider == 'agent'
              ? 'voice needs ${cli.name} logged in (agent login), or an API key: long press the home screen, agent'
              : 'voice: add the ${voiceProviderTitles[shell.settings.voiceProvider]} API key first: long press the home screen, agent',
          LineKind.error,
        ),
      ]);
      return;
    }
    final p = platform!;
    var mic = false;
    try {
      mic =
          await p.hasPermission(LauncherPermission.mic) ||
          await p.requestPermission(LauncherPermission.mic);
    } catch (_) {}
    if (!mic) {
      log([
        const LogLine(
          'voice needs the microphone. run: permissions mic',
          LineKind.error,
        ),
      ]);
      return;
    }
    if (_usesAgyLive) {
      await _startLive(ap);
      return;
    }
    if (shell.settings.voiceProvider == 'server') {
      await _startServer(ap);
      return;
    }
    _phase = VoicePhase.listening;
    _setPhoneVoiceState(true, live: false);
    _notify();
    unawaited(_voiceLoop(ap));
  }

  /// The voices agy's live mode speaks with.
  static const agySpeakers = [
    'Arlo',
    'Cleo',
    'Finn',
    'Fola',
    'Gero',
    'Lora',
    'Neno',
    'Olin',
    'Tari',
  ];

  /// The voice agy speaks with when the user hasn't chosen one.
  static const defaultSpeaker = 'Tari';

  /// Gives agy [defaultSpeaker] if its settings name no voice (a choice is kept).
  Future<void> _defaultSpeaker() async {
    try {
      final (settings, voice) = await _agySettings();
      if (voice['voice'] is String && (voice['voice'] as String).isNotEmpty) {
        return;
      }
      await _saveAgySettings(settings, {...voice, 'voice': defaultSpeaker});
    } catch (_) {}
  }

  File get _agySettingsFile =>
      File('$_root/root/.gemini/antigravity-cli/settings.json');

  Future<(Map<String, Object?>, Map<String, Object?>)> _agySettings() async {
    Map<String, Object?> settings = {};
    try {
      final j = jsonDecode(await _agySettingsFile.readAsString());
      if (j is Map) settings = {for (final e in j.entries) '${e.key}': e.value};
    } catch (_) {}
    final voice = settings['voice'] is Map
        ? {
            for (final e in (settings['voice'] as Map).entries)
              '${e.key}': e.value,
          }
        : <String, Object?>{};
    return (settings, voice);
  }

  Future<void> _saveAgySettings(
    Map<String, Object?> settings,
    Map<String, Object?> voice,
  ) async {
    final file = _agySettingsFile;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert({...settings, 'voice': voice}),
    );
    await tmp.rename(file.path);
  }

  /// `voice speaker [name]`: shows or sets the voice agy speaks with. It lives in agy's own
  /// settings (where `/voice speaker` keeps it), so agy anywhere in Linux uses it too.
  Future<void> _speaker(String name) async {
    if (!_needLinux()) return;
    final (settings, voice) = await _agySettings();
    final current = voice['voice'] is String ? voice['voice'] as String : null;
    if (name.isEmpty) {
      log([
        LogLine(
          'agy voice: ${current ?? '$defaultSpeaker (set when voice starts)'}',
        ),
        LogLine('voices: ${agySpeakers.join(' ')}   set: voice speaker <name>'),
      ]);
      return;
    }
    final pick = agySpeakers
        .where((s) => s.toLowerCase() == name.toLowerCase())
        .firstOrNull;
    if (pick == null) {
      log([
        LogLine(
          'voice speaker: no voice called $name. voices: ${agySpeakers.join(' ')}',
          LineKind.error,
        ),
      ]);
      return;
    }
    try {
      await _saveAgySettings(settings, {...voice, 'voice': pick});
    } catch (e) {
      log([LogLine('voice speaker: could not save it: $e', LineKind.error)]);
      return;
    }
    // A call that is on now changes voice as well.
    await _live?.command('/voice speaker $pick');
    log([LogLine('agy voice: $pick')]);
  }

  /// Voice with agy is agy's own live voice, not Android's speech.
  bool get _usesAgyLive =>
      shell.settings.voiceProvider == 'agent' && cli.name == 'agy';

  Future<void> _startLive(AgentPlatform ap) async {
    final root = _root;
    if (root == null) {
      _needLinux();
      return;
    }
    if (busy) {
      log([
        const LogLine(
          'the agent is still answering. wait, or agent stop, then turn voice on',
          LineKind.error,
        ),
      ]);
      return;
    }
    if (!await ap.agyAudio(true)) {
      log([
        const LogLine(
          'voice: could not open the phone\'s mic and speaker for agy',
          LineKind.error,
        ),
      ]);
      return;
    }
    await _defaultSpeaker();
    // One agy at a time: the home chat's kept-running one waits for the call to end.
    _runner?.sleep();
    var heard = false;
    var liveTurn = false;
    late final AgyLive live;
    // Each voice session is a fresh agy conversation (the owner's choice): the
    // home bar's typed conversation is neither resumed nor replaced.
    live = AgyLive(
      exec: (argv) => ap.userlandExec(argv),
      root: root,
      // The agent behind the call is as quick as the home bar's (low effort).
      effort: const AgyCli().effort,
      start: _start,
      onState: (s) {
        if (!identical(_live, live)) return;
        if (identical(_liveEnding, live)) {
          // Turned off by the agent: agy ends once it listens again.
          if (s == LiveState.listening) unawaited(live.stop());
          return;
        }
        if (s != LiveState.listening) {
          liveTurn = true;
        } else if (liveTurn) {
          liveTurn = false;
          // An "over" request: agy says its reply itself, then the call ends.
          if (_overEnded()) {
            unawaited(setVoice(false));
            return;
          }
        }
        if (!heard && s == LiveState.listening) {
          // agy takes a few seconds to start: say so, with a beep, when it really hears.
          heard = true;
          unawaited(ap.voiceReadyTone());
        }
        if (s != LiveState.listening) _hearing = false;
        _phase = switch (s) {
          LiveState.listening => VoicePhase.listening,
          LiveState.speaking => VoicePhase.speaking,
          LiveState.thinking => VoicePhase.thinking,
          LiveState.starting => VoicePhase.connecting,
        };
        _notify();
      },
      onEntry: (e) {
        switch (e.kind) {
          case LiveEntryKind.user:
            _acceptLivePhoneAsk(e.text);
            if (!identical(_liveEnding, live)) {
              // agy hears the audio itself: "over" can't be taken off what it
              // hears, but its turn still ends the call.
              _over.heard();
              _over.beginTurn(over: OverEnding.parse(e.text).over);
            }
            log([LogLine('\u201c${e.text}\u201d', LineKind.command)]);
          case LiveEntryKind.agent:
            log([for (final l in e.text.split('\n')) LogLine(l)]);
          case LiveEntryKind.tool:
            break;
        }
        _notify();
      },
      onEnded: (failure) {
        if (!identical(_live, live)) return;
        _live = null;
        final byAgent = identical(_liveEnding, live);
        if (byAgent) {
          _liveEnding = null;
          _liveEndingCap?.cancel();
        }
        _setPhoneVoiceState(false, live: false);
        _phase = VoicePhase.off;
        _notify();
        unawaited(ap.agyAudio(false));
        unawaited(wake());
        // Turned off by the agent (even while it started): not a failure.
        if (failure != null && !byAgent) {
          log([LogLine('voice: $failure', LineKind.error)]);
        }
      },
    );
    _live = live;
    _setPhoneVoiceState(true, live: true);
    _phase = VoicePhase.connecting;
    _notify();
    final error = await live.begin();
    if (error != null && identical(_live, live)) {
      _live = null;
      final byAgent = identical(_liveEnding, live);
      if (byAgent) {
        _liveEnding = null;
        _liveEndingCap?.cancel();
      }
      _setPhoneVoiceState(false, live: false);
      _phase = VoicePhase.off;
      _notify();
      unawaited(ap.agyAudio(false));
      // Turned off by the agent while it started: not a failure.
      if (!byAgent) log([LogLine('voice: $error', LineKind.error)]);
    }
  }

  /// Custom voice server (SSH): the server hears and speaks, the home chat's agent (kept
  /// running, its words streamed) answers on the home conversation.
  Future<void> _startServer(AgentPlatform ap) async {
    final root = _root;
    final audio = _speechAudio;
    final runner = _runner;
    if (root == null || audio == null || runner == null) {
      _needLinux();
      return;
    }
    if (busy) {
      log([
        const LogLine(
          'the agent is still answering. wait, or agent stop, then turn voice on',
          LineKind.error,
        ),
      ]);
      return;
    }
    final old = _server;
    _server = null;
    if (old != null) await old.stop();
    final settings = shell.settings;
    final c = cli.streaming();
    late final SpeechServerVoice vs;
    vs = SpeechServerVoice(
      exec: (argv) => ap.userlandExec(argv),
      start: _start,
      audio: audio,
      target: settings.speechServerTarget,
      command: settings.speechServerCommand,
      ask: (said) => _serverTurn(c, said),
      onStatus: (t) => debugPrint('voice server: $t'),
      onReady: (load) {
        if (!identical(_server, vs)) return;
        debugPrint(
          'voice server: ready${load == null ? '' : ' in ${load.toStringAsFixed(1)} s'}',
        );
        _phase = VoicePhase.listening;
        // `phone ask` while it runs: the server speaks the question, the answer is heard.
        _setPhoneVoiceState(true, live: true);
        _notify();
      },
      onUser: (t) {
        if (!identical(_server, vs)) return;
        // Something new was said: an "over" turn under way keeps voice on.
        _over.heard();
        log([LogLine('\u{1F399} $t', LineKind.command)]);
        _notify();
      },
      onPhase: (p) {
        if (!identical(_server, vs) || !vs.ready) return;
        _hearing = p == SpeechServerPhase.hearing;
        _phase = switch (p) {
          SpeechServerPhase.listening ||
          SpeechServerPhase.hearing => VoicePhase.listening,
          SpeechServerPhase.thinking => VoicePhase.thinking,
          SpeechServerPhase.speaking => VoicePhase.speaking,
        };
        _notify();
      },
      onLatency: (l) {
        debugPrint('voice server: $l');
      },
      onProblem: (t) => log([LogLine('voice server: $t', LineKind.error)]),
      keepAwake: () => helpers > 0,
      onEnded: (failure) {
        if (identical(_server, vs)) _serverEnded(vs, failure);
      },
      // The agent starts warming up while ssh connects and the server loads;
      // the server greets once it's up.
      agentReady: runner.wake(c),
    );
    _server = vs;
    _phase = VoicePhase.connecting;
    _notify();
    // The agent starts warming up while ssh connects and the server loads.
    final error = await vs.begin();
    if (error != null && identical(_server, vs)) {
      _server = null;
      _phase = VoicePhase.off;
      _notify();
      unawaited(wake());
      if (error != 'stopped') log([LogLine('voice: $error', LineKind.error)]);
    }
  }

  void _serverEnded(SpeechServerVoice vs, String? failure) {
    _server = null;
    _setPhoneVoiceState(false, live: false);
    _phase = VoicePhase.off;
    _notify();
    // The home chat's own agent again (a kept-running claude ends here).
    unawaited(wake());
    if (failure != null) log([LogLine('voice: $failure', LineKind.error)]);
  }

  /// One turn of the voice server: what was said goes to the agent, its events
  /// (deltas too) are shown in the home log as they pass to the server.
  Stream<AgentEvent> _serverTurn(AgentCli c, String said) async* {
    final runner = _runner;
    if (runner == null) {
      yield const AgentEvent(AgentEventKind.error, 'Linux is not ready');
      return;
    }
    // "..., over" on the last thing said: taken off, nothing of this turn is
    // spoken, and voice ends after it (unless something new is said first).
    final vs = _server;
    final lines = said.split('\n');
    final ending = OverEnding.parse(lines.last);
    if (ending.over) {
      lines.removeLast();
      if (ending.text.isNotEmpty) lines.add(ending.text);
      said = lines.join('\n').trim();
      vs?.silenceTurn();
      if (said.isEmpty) {
        // Only "over": voice off now.
        _over.beginTurn(over: true);
        if (_overEnded() && identical(_server, vs)) unawaited(setVoice(false));
        return;
      }
    }
    _over.beginTurn(over: ending.over);
    try {
      yield* _serverAgentTurn(c, runner, said);
    } finally {
      if (_overEnded() && vs != null && identical(_server, vs)) {
        unawaited(setVoice(false));
      }
    }
  }

  Stream<AgentEvent> _serverAgentTurn(
    AgentCli c,
    AgentRunner runner,
    String said,
  ) async* {
    final prompt = '$_voicePromptNote $said';
    if (_api) {
      final problem = await _ensureApiSession();
      if (problem != null) {
        yield AgentEvent(AgentEventKind.error, problem);
        return;
      }
    }
    final name = _agentName(c);
    final talk = _talk;
    activity.value = AgentActivity(
      ActivityState.thinking,
      title: 'thinking',
      detail: name,
    );
    try {
      var last = '';
      String? error;
      await for (final e in _agentRun(
        runner,
        c,
        prompt,
        deltas: true,
        said: said,
      )) {
        // Tools show on the rail line and the blob, as for a typed prompt.
        final next = _disposed ? null : _activityFor(e, name);
        if (next != null) activity.value = next;
        switch (e.kind) {
          case AgentEventKind.text:
            last = e.text;
            log([for (final l in e.text.split('\n')) LogLine(l)]);
          case AgentEventKind.tool:
            break;
          case AgentEventKind.done:
            if (e.text.isNotEmpty && e.text != last) {
              log([for (final l in e.text.split('\n')) LogLine(l)]);
            }
            if (e.text.isNotEmpty) last = e.text;
          case AgentEventKind.error:
            error = e.text;
          case AgentEventKind.session ||
              AgentEventKind.delta ||
              AgentEventKind.background:
            break;
        }
        _notify();
        yield e;
      }
      if (error != null) {
        log([LogLine('$name: $error', LineKind.error)]);
      } else if (identical(talk, _talk)) {
        _remember(said, last);
      }
    } finally {
      if (!_disposed && activity.value.state.working) {
        activity.value = const AgentActivity(ActivityState.done, title: 'done');
      }
    }
  }

  static bool _noConversation(AgentRunner runner, AgentCli c, String error) =>
      runner.sessions[c.name] != null &&
      RegExp(
        r'no conversation|not found|unknown session|no session|no saved copy',
        caseSensitive: false,
      ).hasMatch(error);

  /// What the kept-running agent says by itself between turns (a background
  /// helper reported back): shown in the home chat, and spoken while the voice is on.
  void _onLater(_Conversation talk, AgentEvent e) {
    final laterText = talk.later;
    switch (e.kind) {
      case AgentEventKind.delta:
        laterText.write(e.text);
      case AgentEventKind.text:
        if (laterText.isEmpty) laterText.write(e.text);
      case AgentEventKind.done || AgentEventKind.error:
        final t = laterText.toString().trim();
        laterText.clear();
        if (t.isEmpty) return;
        log([for (final l in t.split('\n')) LogLine(l)]);
        _server?.announce(_speakable(t));
        _notify();
      case AgentEventKind.tool ||
          AgentEventKind.session ||
          AgentEventKind.background:
        break;
    }
  }

  /// Told to the agent with each thing said in voice mode.
  static const _voicePromptNote =
      '[Voice mode: the user said this aloud and your reply will be read aloud. '
      'Answer in one to three short spoken sentences, no markdown. '
      'Stay free to talk: while you work, the user cannot talk to you. So when a request needs any tool or work '
      '(commands, searches, files, the phone, another computer) and you can start a background helper (a background '
      'subagent or task), always give the whole job to one, with everything it needs to know, then say one short '
      'line like "I\'ve handed that to a helper, I\'ll update you when it\'s done. Anything else?" and end your turn. '
      'Answer chat and what you already know directly. When a helper reports back, give the result in a sentence '
      'or two. Stop a helper when the user asks. '
      'Otherwise, if the request needs work that takes more than a moment (commands, searches, files), say one short line '
      'like "Sure, give me a sec." once, at the very start, then do the work, then give the result in a sentence '
      'or two. Never say it again later in the same request, after a question, or for a quick answer. '
      'Work that takes more than a few seconds goes on in the background by itself: finish it and end with the result, '
      'without saying that you are still working. '
      'If you need something from the user, ask and stop: do nothing more until they answer. '
      'Do not run `phone say` yourself.]';

  static final _stopWords = RegExp(
    r'^(stop|stop listening|cancel|that.?s all|goodbye|bye|never ?mind|voice off|thank you,? that.?s all)\W*$',
    caseSensitive: false,
  );

  Future<void> _voiceLoop(AgentPlatform ap) async {
    var misses = 0;
    try {
      while (voiceOn && !_disposed) {
        if (_muted) {
          // Muted: don't listen; check again shortly.
          await Future<void>.delayed(const Duration(milliseconds: 300));
          continue;
        }
        while (_toSay.isNotEmpty) {
          _phase = VoicePhase.speaking;
          _notify();
          await ap.speech(['say', _toSay.removeAt(0)]);
          if (!voiceOn || _disposed) return;
        }
        _phase = VoicePhase.listening;
        _hearing = false;
        _notify();
        final epoch = _muteEpoch;
        // The app's own listen reports when speech begins and ends (events
        // voiceSpeech:start / :end, see [userSpeech]); the library's doesn't.
        final listener = platform is VoiceListenPlatform
            ? platform as VoiceListenPlatform
            : null;
        final heard = listener != null
            ? await listener.voiceListen(15)
            : await ap.speech(const ['listen', '15']);
        _hearing = false;
        // Muted while it listened: drop what it heard.
        if (_muted || epoch != _muteEpoch) continue;
        if (!voiceOn || _disposed) return;
        if (!heard.ok || heard.text.trim().isEmpty) {
          // Silence ends voice mode after two quiet turns; other errors at once.
          final quiet = RegExp(
            r'no speech|nothing|timeout|didn.t hear|didn.t catch|not match|busy|speech recognition stopped',
            caseSensitive: false,
          ).hasMatch(heard.text);
          misses++;
          if (quiet && misses < 2) continue;
          log([
            LogLine(
              quiet ? 'voice off (nothing heard)' : 'voice: ${heard.text}',
              quiet ? LineKind.output : LineKind.error,
            ),
          ]);
          _phase = VoicePhase.off;
          _notify();
          return;
        }
        misses = 0;
        final ending = OverEnding.parse(heard.text);
        final said = ending.over ? ending.text : heard.text.trim();
        if (_stopWords.hasMatch(said) || (ending.over && said.isEmpty)) {
          log([
            LogLine('“$said”', LineKind.command),
            const LogLine('voice off'),
          ]);
          _phase = VoicePhase.off;
          _notify();
          return;
        }
        _phase = VoicePhase.thinking;
        _notify();
        _over.heard();
        _over.beginTurn(over: ending.over);
        String? answer;
        try {
          answer = await submit(said);
        } catch (e) {
          answer = 'Sorry, that failed.';
        }
        if (!voiceOn || _disposed) return;
        if (_overEnded()) {
          // "..., over": the reply is in the chat; nothing more is said.
          _phase = VoicePhase.off;
          _notify();
          return;
        }
        final speakable = _speakable(answer ?? '');
        if (speakable.isNotEmpty) {
          _phase = VoicePhase.speaking;
          _notify();
          final r = await ap.speech(['say', speakable]);
          if (!r.ok && voiceOn) {
            log([LogLine('voice: ${r.text}', LineKind.error)]);
          }
        }
      }
    } finally {
      _setPhoneVoiceState(false, live: false);
    }
  }

  /// A voice-mode line that isn't a known command: the agent, or the API.
  Future<String?> voicePrompt(
    String text, {
    required List<LogLine> fallback,
  }) async {
    final provider = shell.settings.voiceProvider;
    if (provider == 'agent' || provider == 'server') {
      return _prompt(text, fallback: fallback, voice: true);
    }
    return _askApi(provider, text);
  }

  Future<String?> _askApi(String provider, String text) async {
    final key = keyFor(provider);
    final ap = _ap;
    if (key.isEmpty || ap == null) return 'There is no API key for $provider.';
    final model = shell.settings.voiceModel;
    if (_voiceApi == null || _voiceApiFor != '$provider/$model') {
      var skill = '';
      try {
        if (_root != null) {
          skill = await File(
            '$_root/usr/share/terminal-launcher/skills/phone/SKILL.md',
          ).readAsString();
        }
      } catch (_) {}
      _voiceApi =
          VoiceApi.create(
              provider,
              key: key,
              model: model,
              // Voice tools do not have the API agent's spill-to-history
              // protocol. Keep their model payload deliberately small while
              // the coding API path below receives the complete tool result.
              shell: (command) => _voiceShell(ap, command),
              imageReader: (path) => _readVoiceImage(ap, path),
              system: voiceSystemPrompt(skill),
            )
            ..onTool = (command) =>
                debugPrint('voice shell: ${oneLine(command, 100)}');
      _voiceApiFor = '$provider/$model';
    }
    try {
      final answer = await _voiceApi!.ask(text);
      if (answer.isNotEmpty) {
        log([for (final l in answer.split('\n')) LogLine(l)]);
      }
      return answer;
    } on VoiceApiError catch (e) {
      log([LogLine('$provider: ${e.message}', LineKind.error)]);
      return 'Sorry, $provider failed.';
    } catch (e) {
      log([LogLine('$provider: $e', LineKind.error)]);
      return 'Sorry, $provider failed.';
    }
  }

  /// The API model's tool: a bash command in Arch.
  ///
  /// The API agent owns the 12 KB model limit and its spill-to-history policy,
  /// so this bridge must return the complete output (up to a safety cap).
  /// Runs [command] in Linux and returns what it printed and its exit code
  /// when non-zero. Killed after [limit] (the API agent asks for up to 10
  /// minutes; its own timeout answers the model earlier).
  Future<String> _shell(
    AgentPlatform ap,
    String command, {
    Duration limit = const Duration(seconds: 90),
    Set<Process>? tools,
  }) async {
    if (_root == null) return 'error: Linux is not installed';
    final running = tools ?? _talk?.tools ?? <Process>{};
    Process? active;
    try {
      final c = await ap.userlandExec(['bash', '-lc', command]);
      if (c == null) return 'error: Linux is not installed';
      final process = await _start(c);
      active = process;
      running.add(process);
      unawaited(process.stdin.close().catchError((_) {}));
      // Keep all normal output.  Above this guard, preserve both ends; the
      // process must not be able to grow the launcher's memory without bound.
      const cap = 4 * 1024 * 1024;
      const half = cap ~/ 2;
      var head = StringBuffer();
      String? tail;
      var total = 0;
      var hasOutput = false;
      final done = StreamGroup2.merge(process.stdout, process.stderr).forEach((
        l,
      ) {
        final part = '${hasOutput ? '\n' : ''}$l';
        hasOutput = true;
        total += part.length;
        if (tail == null) {
          head.write(part);
          if (head.length > cap) {
            final all = head.toString();
            head = StringBuffer(all.substring(0, half));
            tail = all.substring(half);
          }
        } else {
          tail = '$tail$part';
        }
        final currentTail = tail;
        if (currentTail != null && currentTail.length > half) {
          tail = currentTail.substring(currentTail.length - half);
        }
      });
      final code = await process.exitCode.timeout(
        limit,
        onTimeout: () {
          unawaited(killProcessTree(process));
          return -1;
        },
      );
      await done.timeout(const Duration(seconds: 2), onTimeout: () {});
      final finalTail = tail;
      final text = finalTail == null
          ? head.toString()
          : '${head.toString()}\n... [${total - head.length - finalTail.length} characters cut by the 4 MB shell safety cap; first and last 2 MB kept]\n$finalTail';
      return '$text'
          '${code == 0 ? '' : '\n[exit code $code${code == -1 ? ': killed after ${limit.inSeconds} s' : ''}]'}';
    } catch (e) {
      return 'error: $e';
    } finally {
      if (active != null) running.remove(active);
    }
  }

  Future<String> _voiceShell(AgentPlatform ap, String command) async =>
      _headAndTailForVoice(await _shell(ap, command));

  static String _headAndTailForVoice(String output) {
    const keep = 12000;
    if (output.length <= keep) return output;
    const side = (keep - 100) ~/ 2;
    final omitted = output.length - side * 2;
    return '${output.substring(0, side)}\n... [$omitted characters omitted for voice]\n${output.substring(output.length - side)}';
  }

  /// Image bytes must not go through [_shell], whose text cap is intentional.
  /// The file path is an Arch path, so no Android/proot path translation occurs.
  Future<Uint8List?> _readVoiceImage(AgentPlatform ap, String path) async {
    if (_root == null || path.isEmpty) return null;
    final quoted = "'${path.replaceAll("'", r"'\''")}'";
    try {
      final c = await ap.userlandExec(['bash', '-lc', 'base64 -w0 -- $quoted']);
      if (c == null) return null;
      final process = await _start(c);
      unawaited(process.stdin.close().catchError((_) {}));
      final out = BytesBuilder(copy: false);
      await for (final chunk in process.stdout) {
        // Keep this substantially above the 8 MB payload limit: a large image
        // can still be reduced to 1600px by the API layer before it is sent.
        if (out.length + chunk.length > 64 * 1024 * 1024) {
          process.kill(ProcessSignal.sigkill);
          return null;
        }
        out.add(chunk);
      }
      final code = await process.exitCode.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      if (code != 0) return null;
      return base64Decode(
        utf8.decode(out.takeBytes()).replaceAll(RegExp(r'\s'), ''),
      );
    } catch (_) {
      return null;
    }
  }

  /// Read-aloud text: no markdown marks or links, at most ~900 characters.
  static String _speakable(String s) {
    var t = s
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'https?://\S+'), 'a link')
        .replaceAll(RegExp(r'[*_#`>|]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (t.length > 900) t = '${t.substring(0, 900)}...';
    return t;
  }

  // ------------------------------------------------ named & scheduled tasks

  String? _recordingTaskSlug;
  String? _recordingTaskName;
  String? _formattingTaskName;

  bool get isRecordingTask => _recordingTaskSlug != null;
  String? get recordingTaskName => _recordingTaskName;
  String? get formattingTaskName => _formattingTaskName;

  /// Resolves the host directory for `~/tasks` (`<rootfs>/root/tasks` once Arch
  /// Linux is installed, else `<privateDir>/tasks` or [tasksDirOverride]).
  Future<TaskStore> ensureTaskStore() async {
    if (tasksDirOverride != null && tasksDirOverride!.isNotEmpty) {
      return TaskStore(tasksDirOverride!);
    }
    if (_root != null) {
      return TaskStore('$_root/root/tasks');
    }
    if (_dataDir == null && platform != null) {
      try {
        _dataDir = await platform!.privateDir();
      } catch (_) {}
    }
    final base = _dataDir ?? '${Directory.systemTemp.path}/tl_tasks';
    return TaskStore('$base/tasks');
  }

  Future<void> _migrateFallbackTasksToRootfs() async {
    if (_root == null || _dataDir == null || tasksDirOverride != null) return;
    try {
      final fallbackDir = Directory('$_dataDir/tasks');
      if (!await fallbackDir.exists()) return;
      final rootTasks = Directory('$_root/root/tasks');
      await rootTasks.create(recursive: true);
      await for (final entity in fallbackDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.path.substring(entity.path.lastIndexOf('/') + 1);
        final dest = File('${rootTasks.path}/$name');
        if (!await dest.exists()) {
          await entity.copy(dest.path);
        }
      }
    } catch (_) {}
  }

  /// If [text] exactly invokes a saved named task, expands it into its recorded
  /// step-by-step `phone` execution prompt; otherwise returns [text] unchanged.
  Future<String> _expandNamedTaskInput(String text) async {
    final hit = TaskMatcher.resolveInvocation(text, shell.settings.namedTasks);
    if (hit == null) return text;
    final taskFile = await loadNamedTask(hit.task.slug);
    return buildNamedTaskPrompt(task: taskFile);
  }

  Future<NamedTaskFile> loadNamedTask(String slug) async {
    final summary = shell.settings.namedTask(slug);
    final store = await ensureTaskStore();
    final loaded = await store.load(slug, summary: summary);
    if (loaded != null) return loaded;
    return NamedTaskFile(
      slug: slug,
      name: summary?.name ?? slug,
      steps: summary?.preview.isNotEmpty == true
          ? '1. ${summary!.preview}'
          : '1. (No steps saved yet.)',
      rawLogPath: summary?.rawLogPath ?? '',
      updatedAtMs: summary?.updatedAtMs ?? 0,
    );
  }

  /// Begins recording a new named task or relearning an existing one ([existingSlug]).
  /// Returns null when recording started, else why it couldn't start.
  Future<String?> startLearningTask({
    required String name,
    String? existingSlug,
  }) async {
    final trimmed = name.trim();
    final current = shell.settings.namedTasks;
    final takenNames = [
      for (final t in current)
        if (t.slug != existingSlug) t.name,
    ];
    final problem = NamedTaskSummary.nameProblem(trimmed, takenNames);
    if (problem != null) return problem;

    final tp = _taskPlatform;
    if (tp == null) return 'task recording requires an Android device';

    final slug =
        existingSlug ??
        NamedTaskSummary.slugFor(trimmed, [for (final t in current) t.slug]);
    final error = await tp.startTaskRecording(slug: slug, taskName: trimmed);
    if (error != null && error.isNotEmpty) return error;

    _recordingTaskSlug = slug;
    _recordingTaskName = trimmed;
    _notify();
    return null;
  }

  /// Processes the recorded event log on Stop (or cleans up on Cancel).
  Future<NamedTaskFile?> finishTaskRecording(
    Map<String, Object?> payload,
  ) async {
    final cancelled = payload['cancelled'] == true;
    final slug =
        (payload['slug'] as String?)?.trim() ?? _recordingTaskSlug ?? '';
    final taskName =
        (payload['taskName'] as String?)?.trim() ?? _recordingTaskName ?? slug;
    _recordingTaskSlug = null;
    _recordingTaskName = null;

    if (cancelled || slug.isEmpty) {
      _notify();
      return null;
    }

    _formattingTaskName = taskName;
    _notify();
    try {
      final store = await ensureTaskStore();
      final rawJsonl = (payload['jsonl'] as String?) ?? '';
      var events = RecordedTaskEvent.parseJsonl(rawJsonl);
      if (events.isEmpty && payload['events'] is List) {
        events = [
          for (final item in payload['events'] as List)
            RecordedTaskEvent.fromJson(item),
        ].whereType<RecordedTaskEvent>().toList();
      }
      final jsonlToSave = rawJsonl.trim().isNotEmpty
          ? rawJsonl
          : RecordedTaskEvent.encodeJsonl(events);
      final rawLogPath = await store.saveRawLog(slug, jsonlToSave);
      // Keep the original sampled paths outside the prose task. Re-recording
      // starts from a clean directory on Android and invalidates any replay.
      final enrichedEvents = <RecordedTaskEvent>[];
      for (var eventIndex = 0; eventIndex < events.length; eventIndex++) {
        final event = events[eventIndex];
        if ((event.type == 'touch_swipe' ||
                event.type == 'touch_pinch' ||
                event.type == 'touch_long') &&
            event.paths.isNotEmpty) {
          final path = await store.saveGesture(
            slug,
            eventIndex + 1,
            event.paths,
          );
          enrichedEvents.add(event.copyWith(gesturePath: path));
        } else {
          enrichedEvents.add(event);
        }
      }
      events = enrichedEvents;
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      final baseline = TaskEventFormatter.format(
        slug: slug,
        name: taskName,
        events: events,
        rawLogPath: rawLogPath,
        updatedAtMs: nowMs,
      );

      final agentText = await _refineTaskStepsOnce(
        taskName: taskName,
        events: events,
        baseline: baseline,
      );
      final finalTask = TaskEventFormatter.validateOrFallback(
        agentOutput: agentText,
        baseline: baseline,
        events: events,
      );

      await store.save(finalTask);
      await _upsertNamedTaskSummary(finalTask.toSummary(updatedAtMs: nowMs));
      log([LogLine('saved task "${finalTask.name}" (${finalTask.linuxPath})')]);
      return finalTask;
    } finally {
      _formattingTaskName = null;
      _notify();
    }
  }

  /// Runs one isolated non-interactive turn on the configured agent to polish
  /// the step-by-step instructions; returns null when no agent is ready or on
  /// any error/timeout (caller falls back to [baseline]).
  Future<String?> _refineTaskStepsOnce({
    required String taskName,
    required List<RecordedTaskEvent> events,
    required NamedTaskFile baseline,
  }) async {
    if (events.isEmpty || _disposed) return null;
    final ap = _ap;
    if (ap == null) return null;
    final prompt = TaskEventFormatter.buildRefinementPrompt(
      taskName: taskName,
      events: events,
      baseline: baseline,
    );

    if (_api) {
      final keys = platform is ApiKeyStore ? platform as ApiKeyStore : null;
      if (keys == null || _root == null) return null;
      final profile = shell.settings.activeApiProfile;
      if (profile == null) return null;
      String? key;
      try {
        key = (await keys.getApiKey(profile.keyName))?.trim();
      } catch (_) {}
      final config = apiConfigForProfile(
        profile,
        key ?? '',
      ).copyWith(effort: 'low', fast: false);
      if (config.problem.isNotEmpty) return null;
      final session = apiSessionFactory != null
          ? apiSessionFactory!(
              config: config,
              shell: (_) async => 'error: shell disabled during formatting',
              system: 'Output plain-text numbered task steps only.',
              imageReader: (path) => _readVoiceImage(ap, path),
            )
          : ApiAgentSession(
              config: config,
              shell: (_) async => 'error: shell disabled during formatting',
              imageReader: (path) => _readVoiceImage(ap, path),
              system: 'Output plain-text numbered task steps only.',
            );
      return _collectOneShotStream(
        session.run(prompt),
        onTimeout: session.stop,
      );
    }

    final st = status;
    if (st == null) return null;
    final c = cli;
    final state = st.of(c);
    if (!state.installed || !state.loggedIn) return null;
    final oneShotRunner = AgentRunner(
      exec: ap.userlandExec,
      start: _start,
      context: '',
    );
    return _collectOneShotStream(
      oneShotRunner.run(_OneShotCli(c), prompt),
      onTimeout: oneShotRunner.stop,
    );
  }

  Future<String?> _collectOneShotStream(
    Stream<AgentEvent> stream, {
    required void Function() onTimeout,
  }) async {
    final texts = <String>[];
    String? doneText;
    var failed = false;
    try {
      await stream
          .forEach((e) {
            switch (e.kind) {
              case AgentEventKind.text:
                if (e.text.trim().isNotEmpty) texts.add(e.text.trim());
              case AgentEventKind.done:
                if (e.text.trim().isNotEmpty) doneText = e.text.trim();
              case AgentEventKind.error:
                failed = true;
              case AgentEventKind.session ||
                  AgentEventKind.delta ||
                  AgentEventKind.tool ||
                  AgentEventKind.background:
                break;
            }
          })
          .timeout(
            const Duration(minutes: 2),
            onTimeout: () {
              failed = true;
              onTimeout();
            },
          );
    } catch (_) {
      return null;
    }
    if (failed) return null;
    return doneText ?? (texts.isEmpty ? null : texts.last);
  }

  Future<void> saveEditedNamedTask({
    required String slug,
    required String name,
    required String instructions,
  }) async {
    final existing = await loadNamedTask(slug);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final parsed = NamedTaskFile.parseMarkdown(
      instructions,
      slug: slug,
      fallbackName: name.trim().isEmpty ? existing.name : name.trim(),
      fallbackRawLogPath: existing.rawLogPath,
      updatedAtMs: nowMs,
    );
    final updated = NamedTaskFile(
      slug: slug,
      name: name.trim().isEmpty ? parsed.name : name.trim(),
      steps: parsed.steps,
      rawLogPath: parsed.rawLogPath,
      updatedAtMs: nowMs,
    );
    final store = await ensureTaskStore();
    await store.save(updated);
    await _upsertNamedTaskSummary(updated.toSummary(updatedAtMs: nowMs));
  }

  Future<void> deleteNamedTask(String slug) async {
    final store = await ensureTaskStore();
    await store.delete(slug);
    final nextTasks = [
      for (final t in shell.settings.namedTasks)
        if (t.slug != slug) t,
    ];
    final nextSchedules = [
      for (final s in shell.settings.scheduledTasks)
        s.taskSlug == slug ? s.copyWith(enabled: false, nextRunAtMs: null) : s,
    ];
    await shell.updateSettings(
      shell.settings.copyWith(
        namedTasks: nextTasks,
        scheduledTasks: nextSchedules,
      ),
    );
  }

  Future<void> _upsertNamedTaskSummary(NamedTaskSummary summary) async {
    final current = shell.settings.namedTasks;
    final exists = current.any((t) => t.slug == summary.slug);
    final next = exists
        ? [for (final t in current) t.slug == summary.slug ? summary : t]
        : [...current, summary];
    await shell.updateSettings(shell.settings.copyWith(namedTasks: next));
  }

  /// Runs a saved named task through the home agent (from Settings -> Run or
  /// from a scheduled trigger).
  Future<({bool ok, String summary})> runNamedTaskNow(
    NamedTaskSummary summary, {
    bool scheduled = false,
  }) async {
    final taskFile = await loadNamedTask(summary.slug);
    final replay = await _tryTaskReplay(summary.slug);
    if (replay.ok) return replay;
    final prompt =
        '${buildNamedTaskPrompt(task: taskFile, scheduled: scheduled)}\n\n${_replayHandoverPrompt(replay.summary)}';
    if (!scheduled) {
      log([LogLine(summary.name, LineKind.command)]);
    }
    return _runTaskTurn(prompt);
  }

  /// Executes a [ScheduledTask] payload (from Android's exact alarm or
  /// Settings -> "Run now") in the background, starting Linux if needed.
  Future<({bool ok, String summary})> executeScheduledTask(
    Map<String, Object?> rawSchedule,
  ) async {
    if (_disposed) return (ok: false, summary: 'launcher disposed');
    if (_root == null) {
      await refresh();
    }
    final schedule = ScheduledTask.fromJson(rawSchedule);
    if (schedule == null) {
      return (ok: false, summary: 'invalid scheduled task');
    }

    final line = LogLine(
      '[scheduled] ${schedule.displayTitle}',
      LineKind.command,
    );
    final startedAt = stampLogLine(line);
    log([line]);
    final ({bool ok, String summary}) outcome;
    if (schedule.isNamedTask) {
      final taskFile = await loadNamedTask(schedule.taskSlug!);
      final replay = await _tryTaskReplay(schedule.taskSlug!);
      outcome = replay.ok
          ? replay
          : await _runTaskTurn(
              '${buildNamedTaskPrompt(task: taskFile, scheduled: true)}\n\n${_replayHandoverPrompt(replay.summary)}',
              waitIfBusy: true,
            );
    } else {
      final prompt = buildScheduledPrompt(
        title: schedule.displayTitle,
        prompt: schedule.prompt,
      );
      outcome = await _runTaskTurn(prompt, waitIfBusy: true);
    }

    final finishMs = DateTime.now().millisecondsSinceEpoch;
    final updatedList = [
      for (final s in shell.settings.scheduledTasks)
        if (s.id == schedule.id)
          s.copyWith(
            lastRunAtMs: finishMs,
            lastStatus: outcome.ok ? 'done' : 'failed',
            lastResult: outcome.summary,
          )
        else
          s,
    ];
    await shell.updateSettings(
      shell.settings.copyWith(scheduledTasks: updatedList),
    );
    if (!_disposed) {
      notices?.add(
        HomeNotice(
          id: 'scheduled-${schedule.id}-$finishMs',
          kind: HomeNoticeKind.scheduled,
          title: '${schedule.displayTitle}${outcome.ok ? '' : ' (failed)'}',
          body: outcome.summary,
          createdAt: DateTime.fromMillisecondsSinceEpoch(finishMs),
          historyAt: startedAt,
        ),
      );
    }
    return outcome;
  }

  /// Named tasks are cheap when a previous run produced a deterministic replay.
  /// Any non-zero result is deliberately handed to the agent with its step error.
  Future<({bool ok, String summary})> _tryTaskReplay(String slug) async {
    final ap = _ap;
    if (ap == null) return (ok: false, summary: 'agent platform unavailable');
    final store = await ensureTaskStore();
    try {
      final runner = TaskReplayRunner(
        exec: (argv) async {
          final command = await ap.userlandExec(argv);
          if (command == null)
            return const TaskReplayCommandResult(
              127,
              '',
              'Linux is not installed',
            );
          final process = await _start(command);
          unawaited(process.stdin.close().catchError((_) {}));
          final output = await Future.wait([
            utf8.decoder.bind(process.stdout).join(),
            utf8.decoder.bind(process.stderr).join(),
          ]);
          return TaskReplayCommandResult(
            await process.exitCode,
            output[0],
            output[1],
          );
        },
      );
      final replay = await runner.run(store.replayFilePath(slug));
      return (ok: replay.ok, summary: replay.summary);
    } catch (e) {
      return (ok: false, summary: 'replay failed: $e');
    }
  }

  String _replayHandoverPrompt(String replaySummary) =>
      'Deterministic replay stopped: $replaySummary. It took no further replay actions. Inspect the current screen. You may continue only if the needed action is available in the right app/screen and the recorded recipient/target still matches; dynamic content differences do not matter. Otherwise follow the STRICT MODE abort procedure. Do not resume from an assumption. After a successful complete run, rewrite the replay JSON.';

  Future<({bool ok, String summary})> _runTaskTurn(
    String prompt, {
    bool waitIfBusy = false,
  }) async {
    if (_ap == null) {
      const msg = 'agent platform is not available';
      log([const LogLine(msg, LineKind.error)]);
      return (ok: false, summary: msg);
    }
    if (waitIfBusy) {
      // Wait up to 60s if a quick interactive turn is finishing right when an alarm fires.
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      while (busy && !_disposed && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    if (busy) {
      const msg = 'the agent is already busy';
      log([const LogLine(msg, LineKind.error)]);
      return (ok: false, summary: msg);
    }

    if (_api) {
      final problem = await _ensureApiSession();
      if (problem != null) {
        log([LogLine(problem, LineKind.error)]);
        return (ok: false, summary: oneLine(problem, 120));
      }
    } else {
      final st = status;
      if (st == null) {
        const msg = 'Linux is not installed yet: open a terminal tab (+) once';
        log([const LogLine(msg, LineKind.error)]);
        return (ok: false, summary: msg);
      }
      final c = cli;
      final state = st.of(c);
      if (!state.installed || !state.loggedIn) {
        final msg = !state.installed
            ? '${c.name} is not installed in Linux'
            : 'not logged in to ${c.name}';
        log([LogLine(msg, LineKind.error)]);
        return (ok: false, summary: msg);
      }
    }

    final c = cli;
    _notify();
    var answer = await _turn(c, prompt);
    if (answer.error != null &&
        !_api &&
        _noConversation(_runner!, c, answer.error!)) {
      _runner?.reset(c.name);
      answer = await _turn(c, prompt);
    }
    _notify();
    if (answer.error != null) {
      return (ok: false, summary: oneLine(answer.error!, 120));
    }
    final summary = answer.text.trim().isEmpty
        ? 'done'
        : oneLine(answer.text.trim().split('\n').last, 120);
    return (ok: true, summary: summary);
  }
}

/// One conversation with the agent, whichever kind it is.
class _Conversation {
  _Conversation(this.runner);
  final AgentRunner runner;
  ApiAgentSession? api;
  String apiSignature = '';

  /// The files and setting [api]'s system prompt was built from.
  String apiPromptSignature = '';

  /// The API agent's commands under way.
  final Set<Process> tools = {};

  /// What it says by itself between turns, until it is complete.
  final later = StringBuffer();

  /// What happened that it wasn't part of: told with its next prompt.
  final List<String> news = [];
  void addNews(String line) {
    news.add(line);
    if (news.length > 12) news.removeAt(0);
  }
}

/// A request that took long and goes on in the background.
class _Helper {
  _Helper(this.talk, this.task);
  final _Conversation talk;
  final String task;
  final _since = Stopwatch()..start();
  HelperResult? result;

  String get age => _since.elapsed.inMinutes > 0
      ? '${_since.elapsed.inMinutes} min'
      : '${_since.elapsed.inSeconds} s';
}

/// Lines from both of a process's outputs, as they come.
class StreamGroup2 {
  static Stream<String> merge(Stream<List<int>> a, Stream<List<int>> b) {
    final controller = StreamController<String>();
    var open = 2;
    void listen(Stream<List<int>> s) {
      s
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            controller.add,
            onError: (_) {},
            onDone: () {
              if (--open == 0) controller.close();
            },
          );
    }

    listen(a);
    listen(b);
    return controller.stream;
  }
}

/// Wraps an [AgentCli] to force a single isolated non-interactive run (`argv`
/// with no session and `liveArgv() == null`), used when formatting recorded
/// task events into steps on Stop.
class _OneShotCli extends AgentCli {
  const _OneShotCli(this.inner);
  final AgentCli inner;

  @override
  String get name => inner.name;
  @override
  String get title => inner.title;
  @override
  bool get custom => inner.custom;
  @override
  bool get plainOutput => inner.plainOutput;
  @override
  String get model => inner.model;
  @override
  String get defaultModel => inner.defaultModel;
  @override
  AgentCli withModel(String model) => _OneShotCli(inner.withModel(model));
  @override
  List<String> argv(String prompt, {String? session}) => inner.argv(prompt);
  @override
  String? stdinFor(String prompt) => inner.stdinFor(prompt);
  @override
  String get loginCommand => inner.loginCommand;
  @override
  String openCommand(String? session) => inner.openCommand(session);
  @override
  List<String> get binaryPaths => inner.binaryPaths;
  @override
  List<String> get credentialPaths => inner.credentialPaths;
  @override
  List<AgentEvent> parse(String line) => inner.parse(line);
  @override
  List<String>? liveArgv({String? session}) => null;
}
