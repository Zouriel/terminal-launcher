import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../agent/agent_cli.dart';
import '../agent/agent_runner.dart';
import '../agent/agy_live.dart';
import '../agent/speech_server.dart';
import '../agent/voice_api.dart';
import '../core/agent_platform.dart';
import '../core/contracts.dart';

/// What voice mode is doing, for the mic button.
enum VoicePhase { off, listening, thinking, speaking }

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
  }) : _start = start ?? startArchProcess;

  final PlatformServices? platform;
  final ShellApi shell;

  /// Adds lines to the home log.
  final void Function(List<LogLine> lines) log;

  /// Opens a terminal tab and types [command] into it.
  final Future<void> Function(String command) openTab;

  /// Runs a line as if typed in the home bar (voice mode); returns what to say.
  final Future<String?> Function(String line) submit;

  final ProcessStarter _start;

  AgentPlatform? get _ap =>
      platform is AgentPlatform ? platform as AgentPlatform : null;
  AgentQuestionPlatform? get _questionPlatform =>
      platform is AgentQuestionPlatform
      ? platform as AgentQuestionPlatform
      : null;

  @visibleForTesting
  static bool looksLikeUserQuestion(String reply) =>
      reply.trim().split('\n').any((line) => line.trimRight().endsWith('?'));

  String? _root;
  String? _dataDir;
  AgentRunner? _runner;
  Map<String, String> _sessions = {};
  Map<String, String> _keys = {};
  int _installTriedAt = 0;
  bool _installing = false;
  bool _warned = false;
  bool _disposed = false;

  VoicePhase _phase = VoicePhase.off;
  VoicePhase get voicePhase => _phase;
  bool get voiceOn => _phase != VoicePhase.off;
  VoiceApi? _voiceApi;
  String _voiceApiFor = '';

  /// agy's live voice call, while voice mode is on with agy.
  AgyLive? _live;
  Completer<String?>? _livePhoneAsk;
  String? _livePhoneAskQuestion;

  /// The custom voice server (SSH), while it is on.
  SpeechServerVoice? _server;
  SpeechAudioPlatform? get _speechAudio => platform is SpeechAudioPlatform ? platform as SpeechAudioPlatform : null;

  bool get busy => _runner?.busy ?? false;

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
    if (runner == null || st == null || _disposed || voiceOn || _screenOff)
      return;
    if (busy) {
      // Back while it answers: it keeps running after the answer.
      runner.cancelSleep();
      return;
    }
    final c = cli;
    if (c.liveArgv() != null && (!st.of(c).installed || !st.of(c).loggedIn))
      return;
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
    unawaited(_settingsSub?.cancel());
    if (_reportedActive) unawaited(_trigger?.voiceActive(false));
    _runner?.stop();
    _runner?.sleep();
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
        _livePhoneAsk != null)
      return null;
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
    if (wait == null || wait.isCompleted || text == _livePhoneAskQuestion)
      return;
    wait.complete(text);
  }

  void _notify() {
    if (_disposed) return;
    _reportActive();
    notifyListeners();
  }

  VoiceTriggerPlatform? get _trigger => platform is VoiceTriggerPlatform ? platform as VoiceTriggerPlatform : null;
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
    _settingsSub ??= shell.changes.listen((_) => _syncTrigger());
    try {
      _dataDir = await p.privateDir();
      final raw = await File('$_dataDir/agent.json').readAsString();
      final j = jsonDecode(raw);
      if (j is Map) {
        final s = j['sessions'];
        if (s is Map)
          _sessions = {
            for (final e in s.entries)
              if (e.value is String) '${e.key}': e.value as String,
          };
        final k = j['keys'];
        if (k is Map)
          _keys = {
            for (final e in k.entries)
              if (e.value is String) '${e.key}': e.value as String,
          };
        if (j['installTriedAt'] is int)
          _installTriedAt = j['installTriedAt'] as int;
      }
    } catch (_) {}
    await refresh();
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
      _runner = AgentRunner(
        exec: ap.userlandExec,
        start: _start,
        sessions: _sessions,
        onSessionsChanged: (s) {
          _sessions = s;
          unawaited(_save());
        },
      );
      _notify();
    }
    final st = status!;
    if (!st.allInstalled) {
      unawaited(_installInBackground());
    } else {
      _warnIfLoggedOut();
    }
    unawaited(() async {
      // Started in the background with the screen off (a restart): wait for it.
      try {
        if (!await ap.screenInteractive()) _screenOff = true;
      } catch (_) {}
      await wake();
    }());
  }

  void _warnIfLoggedOut() {
    final st = status;
    if (_warned || st == null || st.ready().isNotEmpty) return;
    _warned = true;
    log([
      const LogLine(
        'not logged in to claude, codex, agy or grok: the home bar runs known commands only. log in: agent login',
        LineKind.error,
      ),
    ]);
  }

  /// `tl-agents install` without a tab, at most every six hours.
  Future<void> _installInBackground({bool force = false}) async {
    final ap = _ap;
    if (ap == null || _installing) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force &&
        now - _installTriedAt < const Duration(hours: 6).inMilliseconds) {
      _warnIfLoggedOut();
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
    _warnIfLoggedOut();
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
        return _prompt(r.text, fallback: fallback, voice: voice);
      case AgentRequestKind.status:
        _showStatus();
        unawaited(wake());
      case AgentRequestKind.login:
        await _login(r.text);
      case AgentRequestKind.reset:
        if (_live != null || _server != null) await setVoice(false);
        _runner?.reset(cli.name);
        _voiceApi = null;
        log([LogLine('new conversation with ${cli.name}')]);
        unawaited(wake());
      case AgentRequestKind.open:
        if (!_needLinux()) return null;
        if (cli.custom) {
          log([LogLine('${cli.name} is your own command; it has no screen to open', LineKind.error)]);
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
        if (busy) {
          _runner?.stop();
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
        LogLine('${c.name.padRight(7)}your command${c.name == cli.name ? '  (in use)' : ''}'),
      LogLine(
        'voice: ${_voiceSource() ?? 'not available (log in to ${cli.name}, or add an API key in settings > agent)'}',
      ),
      if (st.ready().isEmpty)
        const LogLine(
          'log in: agent login [claude|codex|agy|grok]   switch: agent use <name>',
        ),
    ]);
  }

  Future<void> _login(String name) async {
    if (!_needLinux()) return;
    if (shell.settings.customAgent(name) != null) {
      log([LogLine('$name is your own command: nothing to log in to', LineKind.error)]);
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

  Future<String?> _prompt(
    String text, {
    required List<LogLine> fallback,
    required bool voice,
  }) async {
    final st = status;
    if (_ap == null) {
      log(fallback);
      return null;
    }
    if (st == null) {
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
    final state = st.of(c);
    if (!state.installed || !state.loggedIn) {
      final others = st.ready();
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
    final vs = _server;
    if (vs != null && !voice) {
      // The voice server is on: typed lines are answered aloud too, in turn.
      vs.typed(text);
      return null;
    }
    final live = _live;
    if (live != null && c.name == 'agy' && !voice) {
      // Voice is on: typed lines go into the call, on the same conversation.
      await live.send(text);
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
    final prompt = voice ? '$_voicePromptNote $text' : text;
    _notify();
    var answer = await _turn(c, prompt);
    // A conversation the agent no longer has (reinstalled, cleaned up):
    // start a new one once.
    if (answer.error != null &&
        _sessions[c.name] != null &&
        RegExp(
          r'no conversation|not found|unknown session|no session',
          caseSensitive: false,
        ).hasMatch(answer.error!)) {
      _runner?.reset(c.name);
      answer = await _turn(c, prompt);
    }
    _notify();
    if (answer.error != null) return voice ? 'Sorry, ${answer.error}' : null;
    if (!voice && looksLikeUserQuestion(answer.text)) {
      unawaited(_askHiddenQuestion(answer.text));
    }
    return answer.text;
  }

  Future<void> _askHiddenQuestion(String question) async {
    final platform = _questionPlatform;
    if (platform == null || _disposed || voiceOn) return;
    String? foreground;
    try {
      foreground = await platform.foregroundPackage();
    } catch (_) {
      return;
    }
    // Unknown is deliberately safe: the normal home bar remains the only UI.
    if (foreground == null || foreground == 'com.zouriel.terminal_launcher') {
      return;
    }
    String? response;
    try {
      response = await platform.askAgentQuestion(question);
    } catch (_) {
      return;
    }
    if (_disposed || voiceOn || response == null || response.trim().isEmpty) {
      return;
    }
    final text = response.trim();
    log([LogLine(text, LineKind.command)]);
    _notify();
    // This is exactly the next turn of the existing saved conversation.
    await _prompt(text, fallback: const [], voice: false);
  }

  Future<({String text, String? error})> _turn(
    AgentCli c,
    String prompt,
  ) async {
    final runner = _runner;
    if (runner == null) return (text: '', error: 'Linux is not ready');
    var last = '';
    String? error;
    await for (final e in runner.run(c, prompt)) {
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
          log([LogLine('${c.name}: ${e.text}', LineKind.error)]);
        case AgentEventKind.session || AgentEventKind.delta:
          break;
      }
      _notify();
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
      if (s.speechServerTarget.isEmpty || s.speechServerCommand.isEmpty) return null;
      final state = st.of(cli);
      return state.installed && state.loggedIn ? '${voiceProviderTitles['server']}, ${cli.name} answers' : null;
    }
    if (provider != 'agent') {
      return keyFor(provider).isEmpty ? null : voiceProviderTitles[provider];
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
                  : shell.settings.speechServerTarget.isEmpty || shell.settings.speechServerCommand.isEmpty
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
      if (voice['voice'] is String && (voice['voice'] as String).isNotEmpty)
        return;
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
        if (!heard && s == LiveState.listening) {
          // agy takes a few seconds to start: say so, with a beep, when it really hears.
          heard = true;
          unawaited(ap.voiceReadyTone());
        }
        _phase = switch (s) {
          LiveState.listening => VoicePhase.listening,
          LiveState.speaking => VoicePhase.speaking,
          LiveState.thinking || LiveState.starting => VoicePhase.thinking,
        };
        _notify();
      },
      onEntry: (e) {
        switch (e.kind) {
          case LiveEntryKind.user:
            _acceptLivePhoneAsk(e.text);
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
        _setPhoneVoiceState(false, live: false);
        _phase = VoicePhase.off;
        _notify();
        unawaited(ap.agyAudio(false));
        unawaited(wake());
        if (failure != null) log([LogLine('voice: $failure', LineKind.error)]);
      },
    );
    _live = live;
    _setPhoneVoiceState(true, live: true);
    _phase = VoicePhase.thinking;
    _notify();
    final error = await live.begin();
    if (error != null && identical(_live, live)) {
      _live = null;
      _setPhoneVoiceState(false, live: false);
      _phase = VoicePhase.off;
      _notify();
      unawaited(ap.agyAudio(false));
      log([LogLine('voice: $error', LineKind.error)]);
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
      log([const LogLine('the agent is still answering. wait, or agent stop, then turn voice on', LineKind.error)]);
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
        debugPrint('voice server: ready${load == null ? '' : ' in ${load.toStringAsFixed(1)} s'}');
        _phase = VoicePhase.listening;
        // `phone ask` while it runs: the server speaks the question, the answer is heard.
        _setPhoneVoiceState(true, live: true);
        _notify();
      },
      onUser: (t) {
        if (!identical(_server, vs)) return;
        log([LogLine('\u{1F399} $t', LineKind.command)]);
        _notify();
      },
      onPhase: (p) {
        if (!identical(_server, vs) || !vs.ready) return;
        _phase = switch (p) {
          SpeechServerPhase.listening => VoicePhase.listening,
          SpeechServerPhase.thinking => VoicePhase.thinking,
          SpeechServerPhase.speaking => VoicePhase.speaking,
        };
        _notify();
      },
      onLatency: (l) {
        debugPrint('voice server: $l');
      },
      onProblem: (t) => log([LogLine('voice server: $t', LineKind.error)]),
      onEnded: (failure) {
        if (identical(_server, vs)) _serverEnded(vs, failure);
      },
      // The agent starts warming up while ssh connects and the server loads;
      // the server greets once it's up.
      agentReady: runner.wake(c),
    );
    _server = vs;
    _phase = VoicePhase.thinking;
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
    final prompt = '$_voicePromptNote $said';
    for (var attempt = 0; attempt < 2; attempt++) {
      var last = '';
      String? error;
      final events = <AgentEvent>[];
      await for (final e in runner.run(c, prompt, deltas: true)) {
        switch (e.kind) {
          case AgentEventKind.text:
            last = e.text;
            log([for (final l in e.text.split('\n')) LogLine(l)]);
          case AgentEventKind.tool:
            break;
          case AgentEventKind.done:
            if (e.text.isNotEmpty && e.text != last) log([for (final l in e.text.split('\n')) LogLine(l)]);
          case AgentEventKind.error:
            error = e.text;
          case AgentEventKind.session || AgentEventKind.delta:
            break;
        }
        _notify();
        // A conversation the agent no longer has is started afresh once, before anything is said.
        if (e.kind == AgentEventKind.error && attempt == 0 && events.isEmpty && _noConversation(c, e.text)) {
          break;
        }
        events.add(e);
        yield e;
      }
      if (error != null && attempt == 0 && events.isEmpty && _noConversation(c, error)) {
        runner.reset(c.name);
        continue;
      }
      if (error != null) log([LogLine('${c.name}: $error', LineKind.error)]);
      return;
    }
  }

  bool _noConversation(AgentCli c, String error) =>
      _sessions[c.name] != null &&
      RegExp(r'no conversation|not found|unknown session|no session|no saved copy', caseSensitive: false).hasMatch(error);

  /// Told to the agent with each thing said in voice mode.
  static const _voicePromptNote = '[Voice mode: the user said this aloud and your reply will be read aloud. '
      'Answer in one to three short spoken sentences, no markdown. '
      'If the request needs work that takes more than a moment (commands, searches, files), say one short line '
      'like "Sure, give me a sec." once, at the very start, then do the work, then give the result in a sentence '
      'or two. Never say it again later in the same request, after a question, or for a quick answer. '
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
        _phase = VoicePhase.listening;
        _notify();
        final heard = await ap.speech(const ['listen', '15']);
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
        final said = heard.text.trim();
        if (_stopWords.hasMatch(said)) {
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
        String? answer;
        try {
          answer = await submit(said);
        } catch (e) {
          answer = 'Sorry, that failed.';
        }
        if (!voiceOn || _disposed) return;
        final speakable = _speakable(answer ?? '');
        if (speakable.isNotEmpty) {
          _phase = VoicePhase.speaking;
          _notify();
          final r = await ap.speech(['say', speakable]);
          if (!r.ok && voiceOn)
            log([LogLine('voice: ${r.text}', LineKind.error)]);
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
              shell: (command) => _shell(ap, command),
              imageReader: (path) => _readVoiceImage(ap, path),
              system: voiceSystemPrompt(skill),
            )
            ..onTool = (command) => debugPrint('voice shell: ${oneLine(command, 100)}');
      _voiceApiFor = '$provider/$model';
    }
    try {
      final answer = await _voiceApi!.ask(text);
      if (answer.isNotEmpty)
        log([for (final l in answer.split('\n')) LogLine(l)]);
      return answer;
    } on VoiceApiError catch (e) {
      log([LogLine('$provider: ${e.message}', LineKind.error)]);
      return 'Sorry, $provider failed.';
    } catch (e) {
      log([LogLine('$provider: $e', LineKind.error)]);
      return 'Sorry, $provider failed.';
    }
  }

  /// The API model's tool: a bash command in Arch, output capped.
  Future<String> _shell(AgentPlatform ap, String command) async {
    if (_root == null) return 'error: Linux is not installed';
    try {
      final c = await ap.userlandExec(['bash', '-lc', command]);
      if (c == null) return 'error: Linux is not installed';
      final process = await _start(c);
      unawaited(process.stdin.close().catchError((_) {}));
      final out = StringBuffer();
      final done = StreamGroup2.merge(process.stdout, process.stderr).forEach((
        l,
      ) {
        if (out.length < 8000) out.writeln(l);
      });
      final code = await process.exitCode.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      await done.timeout(const Duration(seconds: 2), onTimeout: () {});
      final text = out.toString();
      return '${text.length > 4000 ? '${text.substring(0, 4000)}\n[output cut]' : text}'
          '${code == 0 ? '' : '\n[exit code $code]'}';
    } catch (e) {
      return 'error: $e';
    }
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
