import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asl_flutter/asl_flutter.dart';
import 'agent_cli.dart' show oneLine;
import 'agent_runner.dart';

/// What the live call is doing, from agy's status line ("● Live 00:04 · listening").
enum LiveState { starting, listening, thinking, speaking }

enum LiveEntryKind { user, agent, tool }

/// One step of the conversation, read from agy's transcript.
class LiveEntry {
  const LiveEntry(this.kind, this.text);
  final LiveEntryKind kind;
  final String text;
  @override
  String toString() => '$kind: $text';
}

/// Antigravity's own voice mode on the home bar's agy conversation.
///
/// `/voice live` is a call with Google's live voice model, which talks with you and hands
/// work to the agent; it only exists in agy's terminal app, so that app runs hidden in a
/// pseudo-terminal (`script`) on the same conversation the home bar's `agy -p` turns
/// continue (`--conversation <id>`). Its microphone and speaker are the phone's, through the
/// app's mic server (ANTIGRAVITY_MIC, see AgyAudioServer.kt). What happens in the
/// conversation is read from agy's transcript and shown in the home log; lines typed in the
/// home bar meanwhile are typed into the call.
class AgyLive {
  AgyLive({
    required this.exec,
    required this.root,
    this.agyHome,
    this.session,
    this.effort,
    this.start = startArchProcess,
    this.onState,
    this.onEntry,
    this.onSession,
    this.onEnded,
    this.keyDelay = const Duration(milliseconds: 400),
    this.poll = const Duration(milliseconds: 200),
    this.readyTimeout = const Duration(seconds: 20),
    this.retryDelay = const Duration(seconds: 1),
    this.liveTimeout = const Duration(seconds: 25),
  });

  /// How to start a program in Arch (tl-exec), as for the agent's turns.
  final Future<AslCommand?> Function(List<String> argv) exec;

  /// Arch's root folder on the phone (to read agy's transcript directly).
  final String root;

  /// The home folder agy runs in; Arch's /root unless given (tests on a computer).
  final String? agyHome;

  /// The conversation to continue; null starts a new one.
  String? session;
  final String? effort;
  final ProcessStarter start;
  final void Function(LiveState state)? onState;
  final void Function(LiveEntry entry)? onEntry;

  /// A new conversation's id, once agy has made it.
  final void Function(String id)? onSession;

  /// The call is over: null when stopped, else why it failed.
  final void Function(String? failure)? onEnded;

  final Duration keyDelay;
  final Duration poll;
  final Duration readyTimeout;
  final Duration retryDelay;
  final Duration liveTimeout;

  static const micAddress = '127.0.0.1:4713';
  static const rows = 45;
  static const cols = 140;

  /// Terminal queries agy's app sends at start, and the answers a terminal gives.
  static const _queries = <(String, String)>[
    ('\x1b[6n', '\x1b[1;1R'),
    ('\x1b[c', '\x1b[?62;22c'),
    ('\x1b[?u', '\x1b[?0u'),
    ('\x1b]10;?\x1b\\', '\x1b]10;rgb:dddd/dddd/dddd\x1b\\'),
    ('\x1b]11;?\x1b\\', '\x1b]11;rgb:1111/1111/1111\x1b\\'),
    ('\x1b]10;?\x07', '\x1b]10;rgb:dddd/dddd/dddd\x07'),
    ('\x1b]11;?\x07', '\x1b]11;rgb:1111/1111/1111\x07'),
  ];

  static final _ansi = RegExp(r'\x1b(\[[0-9;?<>=]*[A-Za-z]|\][^\x07\x1b]*(\x07|\x1b\\)|[()][A-Z0-9]|[=>78])');
  static final _failurePattern = RegExp(
    r"(Live mode isn.t available[^\n]*|Live mode needs[^\n]*|did not accept playback[^\n]*|"
    r"Couldn.t start a conversation for live mode[^\n]*|Only one live[^\n]*|not available with a Gemini API key[^\n]*|"
    r"[Cc]onversation [^\n]{0,60}not found[^\n]*|Usage limit reached[^\n]*)",
  );
  static final _safeId = RegExp(r'^[A-Za-z0-9_-]+$');

  /// agy's status line once it is signed in and has its model, spaces removed:
  /// the model and its effort ("Gemini 4 Neon · high"), drawn as
  /// "auto · Gemini 4 Neon · high" or "Gemini 4 Neon (High) ~ Gemini 4 Neon · high".
  /// The "Gemini 4 Carbon now available" banner, or a resumed conversation's
  /// text, is not enough: a call asked for before sign-in is refused.
  static final ready = RegExp(r'[^\s·]{3,60}·(low|medium|high|xhigh|max)(?![a-z])');

  /// What agy says when a call is asked for too early; asked again a few times.
  static final _notYet = RegExp(r"Live mode isn.t available in this session");
  static const maxTries = 4;

  /// The command run in Arch.
  static List<String> argv({String? session, String? effort}) {
    final agy = [
      'agy',
      '--dangerously-skip-permissions',
      if (effort != null && _safeId.hasMatch(effort)) ...['--effort', effort],
      if (session != null && _safeId.hasMatch(session)) ...['--conversation', session],
    ].join(' ');
    return [
      'script',
      '-qfec',
      'stty rows $rows cols $cols 2>/dev/null; exec env ANTIGRAVITY_MIC=$micAddress $agy',
      '/dev/null',
    ];
  }

  Process? _process;
  final _screen = StringBuffer();
  String _qtail = '';
  int _stage = 0; // 0 starting, 1 typed /voice live, 2 live, 3 stopping
  int _tries = 0;
  int _screenMark = 0; // where the screen stood when /voice live was last typed
  LiveState _state = LiveState.starting;
  String? _failure;
  bool _ended = false;
  Timer? _ticker;
  DateTime _startedAt = DateTime.now();
  DateTime _stageAt = DateTime.now();
  Set<String> _before = const {};
  String? _transcript;
  int _offset = 0;
  List<int> _partial = [];
  final _typed = <String>[];
  Future<void> _keys = Future.value();
  final _exited = Completer<int>();

  LiveState get state => _state;
  bool get live => _stage == 2;
  bool get running => _process != null && !_ended;

  String get _brain => '${agyHome ?? '$root/root'}/.gemini/antigravity-cli/brain';
  String _transcriptOf(String id) => '$_brain/$id/.system_generated/logs/transcript.jsonl';

  /// Starts agy and the call. Returns null, or why it couldn't start.
  Future<String?> begin() async {
    _startedAt = DateTime.now();
    _before = _conversations();
    final id = session;
    if (id != null) {
      // Everything already in the conversation is already in the home log.
      try {
        _offset = File(_transcriptOf(id)).lengthSync();
        _transcript = _transcriptOf(id);
      } catch (_) {}
    }
    AslCommand? command;
    try {
      command = await exec(argv(session: session, effort: effort));
    } catch (e) {
      return 'could not start agy: $e';
    }
    if (command == null) return 'Linux is not installed yet: open a terminal tab (+) once';
    Process p;
    try {
      p = await start(command);
    } catch (e) {
      return 'could not start agy: $e';
    }
    _process = p;
    _stageAt = DateTime.now();
    // Writing to agy after it quit fails here, not in the UI.
    unawaited(p.stdin.done.catchError((_) {}));
    p.stdout.listen(_output, onError: (_) {}, cancelOnError: false);
    p.stderr.listen((_) {}, onError: (_) {});
    unawaited(p.exitCode.then((code) {
      if (!_exited.isCompleted) _exited.complete(code);
      _mirror();
      _end(_stage == 3 ? _failure : (_failure ?? (_stage == 2 ? 'the voice call ended' : 'agy stopped (exit code $code)')));
    }));
    _ticker = Timer.periodic(poll, (_) => _tick());
    return null;
  }

  void _output(List<int> data) {
    final text = latin1.decode(data);
    // Answer the terminal queries that arrived (a query may be split across reads).
    final scan = _qtail + text;
    final old = _qtail.length;
    for (final (q, a) in _queries) {
      var from = 0;
      while (true) {
        final at = scan.indexOf(q, from);
        if (at < 0) break;
        if (at + q.length > old) _write(a);
        from = at + q.length;
      }
    }
    _qtail = scan.length > 32 ? scan.substring(scan.length - 32) : scan;
    _screen.write(utf8.decode(data, allowMalformed: true));
    if (_screen.length > 40000) {
      final s = _screen.toString();
      _screen
        ..clear()
        ..write(s.substring(s.length - 20000));
    }
  }

  /// Recent screen text without escape codes or spaces.
  String _flat([int last = 8000]) {
    final s = _screen.toString();
    final tail = s.length > last ? s.substring(s.length - last) : s;
    return tail.replaceAll(_ansi, '').replaceAll(RegExp(r'\s+'), '');
  }

  /// Screen text written after [mark] (a length of the screen buffer), readable.
  String _readableSince(int mark) {
    final s = _screen.toString();
    final from = mark <= s.length ? mark : 0;
    return s.substring(from).replaceAll(RegExp(r'\x1b\[[0-9;]*H'), '\n').replaceAll(_ansi, '');
  }

  /// Recent screen text, readable (for error messages).
  String _readable([int last = 4000]) {
    final s = _screen.toString();
    final tail = s.length > last ? s.substring(s.length - last) : s;
    return tail.replaceAll(RegExp(r'\x1b\[[0-9;]*H'), '\n').replaceAll(_ansi, '');
  }

  void _write(String s) {
    try {
      _process?.stdin.add(latin1.encode(s));
    } catch (_) {}
  }

  /// Types a line, then Enter after a pause (a fast burst is taken as a paste and not sent).
  Future<void> _type(String text, {bool paste = false}) => _keys = _keys.then((_) async {
        if (_process == null) return;
        _write('\x15');
        if (paste) {
          try {
            _process!.stdin.add(utf8.encode('\x1b[200~$text\x1b[201~'));
          } catch (_) {}
        } else {
          _write(text);
        }
        await Future<void>.delayed(keyDelay);
        _write('\r');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });

  void _tick() {
    if (_ended) return;
    final now = DateTime.now();
    final flat = _flat();
    if (_stage == 1 && _tries < maxTries && _notYet.hasMatch(_readableSince(_screenMark))) {
      // Not signed in yet: ask again a little later.
      _tries++;
      _stageAt = now;
      _screenMark = _screen.length;
      _keys = _keys.then((_) => Future<void>.delayed(retryDelay));
      unawaited(_type('/voice live'));
      return;
    }
    if (_stage < 2) {
      final m = _failure == null ? _failureIn(_stage == 1 ? _readableSince(_screenMark) : _readable()) : null;
      if (m != null) {
        _failure = m;
        unawaited(stop(failed: true));
        return;
      }
    }
    switch (_stage) {
      case 0:
        if (ready.hasMatch(flat) || now.difference(_stageAt) > readyTimeout) {
          _stage = 1;
          _stageAt = now;
          _tries = 1;
          _screenMark = _screen.length;
          // Esc closes a "what's new" banner; wait before typing, or Esc+/ reads as Alt+/.
          _write('\x1b');
          _keys = _keys.then((_) => Future<void>.delayed(keyDelay));
          unawaited(_type('/voice live'));
        }
      case 1:
        if (flat.contains('Startedvoicechat')) {
          _stage = 2;
          _stageAt = now;
          _setState(LiveState.listening);
        } else if (now.difference(_stageAt) > liveTimeout) {
          final screen = _readable(1500).split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
          _failure = 'voice didn\'t start${screen.isEmpty ? '' : ': ${oneLine(screen.last, 160)}'}';
          unawaited(stop(failed: true));
          return;
        }
      case 2:
        final words = RegExp(r'Live\d+:\d+·([a-z]+)').allMatches(_flat(3000)).toList();
        final w = words.isEmpty ? null : words.last.group(1);
        switch (w) {
          case 'listening':
            _setState(LiveState.listening);
          case 'speaking':
            _setState(LiveState.speaking);
          case 'thinking' || 'working' || 'connecting' || 'reconnecting' || 'starting':
            _setState(LiveState.thinking);
        }
    }
    _mirror();
  }

  static String? _failureIn(String screen) => _failurePattern.firstMatch(screen)?.group(0)?.trim();

  void _setState(LiveState s) {
    if (s == _state) return;
    _state = s;
    onState?.call(s);
  }

  /// Types [text] into the call (a line typed in the home bar while voice is on).
  Future<void> send(String text) async {
    final clean = text.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
    if (clean.isEmpty || !running) return;
    _typed.add(clean);
    await _type(clean, paste: true);
  }

  /// Types one of agy's slash commands into it (`/voice speaker Tari`).
  Future<void> command(String text) async {
    if (!running || !text.startsWith('/')) return;
    await _type(text.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' '));
  }

  /// Ends the call and agy: `/voice stop`, `/exit`, then signals if it lingers.
  Future<void> stop({bool failed = false}) async {
    final p = _process;
    if (p == null || _stage == 3) return;
    final wasLive = _stage == 2;
    _stage = 3;
    if (!failed) _failure = null;
    if (wasLive) {
      unawaited(_type('/voice stop'));
      await _keys;
      await Future<void>.delayed(const Duration(milliseconds: 800));
    } else {
      _write('\x1b');
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    unawaited(_type('/exit'));
    final code = await _exited.future.timeout(const Duration(seconds: 5), onTimeout: () {
      p.kill(ProcessSignal.sigterm);
      return _exited.future.timeout(const Duration(seconds: 2), onTimeout: () {
        p.kill(ProcessSignal.sigkill);
        return -1;
      });
    });
    if (code == -1) _end(_failure);
  }

  /// Ends at once (the app is closing).
  void kill() {
    _stage = 3;
    _process?.kill(ProcessSignal.sigkill);
    _end(null);
  }

  void _end(String? failure) {
    if (_ended) return;
    _ended = true;
    _ticker?.cancel();
    onEnded?.call(failure);
  }

  // ------------------------------------------------------------ transcript

  Set<String> _conversations() {
    try {
      return {
        for (final e in Directory(_brain).listSync())
          if (e is Directory) e.uri.pathSegments.where((s) => s.isNotEmpty).last,
      };
    } catch (_) {
      return const {};
    }
  }

  /// The conversation agy made for this run (a new call): a folder that wasn't there before.
  void _findNew() {
    for (final id in _conversations().difference(_before)) {
      final t = File(_transcriptOf(id));
      if (!t.existsSync()) continue;
      try {
        if (t.statSync().modified.isBefore(_startedAt.subtract(const Duration(seconds: 2)))) continue;
      } catch (_) {
        continue;
      }
      session = id;
      _transcript = t.path;
      _offset = 0;
      onSession?.call(id);
      return;
    }
  }

  /// Shows new transcript steps. Only whole lines count; a half-written one waits.
  void _mirror() {
    if (_transcript == null) {
      final id = session;
      if (id == null) {
        _findNew();
      } else if (File(_transcriptOf(id)).existsSync()) {
        _transcript = _transcriptOf(id);
        _offset = 0;
      }
      if (_transcript == null) return;
    }
    RandomAccessFile? f;
    List<int> bytes;
    try {
      f = File(_transcript!).openSync();
      final len = f.lengthSync();
      if (len < _offset) _offset = 0;
      if (len == _offset) return;
      f.setPositionSync(_offset);
      bytes = f.readSync(len - _offset);
      _offset = len;
    } catch (_) {
      return;
    } finally {
      f?.closeSync();
    }
    final all = [..._partial, ...bytes];
    final end = all.lastIndexOf(10);
    if (end < 0) {
      _partial = all;
      return;
    }
    _partial = all.sublist(end + 1);
    for (final line in utf8.decode(all.sublist(0, end), allowMalformed: true).split('\n')) {
      final entry = entryOf(line, _typed);
      if (entry != null) onEntry?.call(entry);
    }
  }

  /// What a transcript line shows in the home log, or null. [typed] are lines the home bar
  /// already showed; one that comes back is taken off the list and not shown again.
  static LiveEntry? entryOf(String line, List<String> typed) {
    Object? j;
    try {
      j = jsonDecode(line);
    } catch (_) {
      return null;
    }
    if (j is! Map) return null;
    final type = '${j['type'] ?? ''}';
    final source = '${j['source'] ?? ''}';
    final content = '${j['content'] ?? ''}';
    if (source == 'SYSTEM' || const {'SYSTEM_MESSAGE', 'CHECKPOINT', 'EPHEMERAL_MESSAGE'}.contains(type)) return null;
    switch (type) {
      case 'USER_INPUT':
        final m = RegExp(r'<USER_REQUEST>\s*([\s\S]*?)\s*</USER_REQUEST>').firstMatch(content);
        final text = (m?.group(1) ?? content).trim();
        if (text.isEmpty) return null;
        // agy's own messages around a call: its handoff from the live voice to the
        // agent (<voice_instructions>, <talker_agent_context>) and the summary when
        // a call ends. Internal, and long: never shown.
        if (text.startsWith('The live voice call has ended') ||
            text.startsWith('Earlier in this live voice call') ||
            text.contains('<voice_instructions>') ||
            text.contains('<talker_agent_context>')) {
          return null;
        }
        if (typed.remove(text)) return null;
        return LiveEntry(LiveEntryKind.user, text);
      case 'PLANNER_RESPONSE':
        final text = content.trim();
        return text.isEmpty ? null : LiveEntry(LiveEntryKind.agent, text);
      case 'GENERIC':
        return null; // a command's output
      default:
        final first = '${j['command'] ?? content}'.trim().split('\n').first;
        final label = type.isEmpty ? 'step' : type.replaceAll('_', ' ').toLowerCase();
        return LiveEntry(LiveEntryKind.tool, first.isEmpty ? label : '$label: ${oneLine(first, 80)}');
    }
  }
}
