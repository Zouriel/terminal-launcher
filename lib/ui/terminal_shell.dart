import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:xterm/xterm.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/contracts.dart';
import '../core/bootstrap.dart';
import '../core/terminal_store.dart';
import '../core/terminal_tools.dart';
import 'home_agent.dart';
import 'settings_sheet.dart';
import 'terminal_links.dart' as links;
import 'terminal_mouse.dart';
import 'unblock_puzzle.dart';
import 'voice_glow.dart';

/// The complete terminal surface. The engine remains deliberately outside this
/// widget: tests and other hosts can provide a small [ShellApi] fake.
class TerminalShell extends StatefulWidget {
  const TerminalShell({
    super.key,
    required this.shell,
    this.platform,
    this.clock = DateTime.now,
    this.ptyFactory = nativeTerminalPtyFactory,
    this.terminalStore,
    this.bootstrapAsset = bootstrapAssetForAbi,
  });
  final ShellApi shell;

  /// Where open tabs are saved so they come back after a restart. Defaults to
  /// a file in the platform's private folder (none without a platform).
  final TerminalStore? terminalStore;
  final PlatformServices? platform;

  /// Time source for the header clock (tests pass a fake).
  final DateTime Function() clock;
  final TerminalPtyFactory ptyFactory;
  final BootstrapAsset Function() bootstrapAsset;

  @override
  State<TerminalShell> createState() => _TerminalShellState();
}

class _TerminalShellState extends State<TerminalShell>
    with WidgetsBindingObserver {
  final _controller = TextEditingController();

  /// The prompt text before the latest edit (for CTRL + a typed letter).
  String _promptBefore = '';
  String _promptNow = '';
  final _focus = FocusNode(debugLabel: 'terminal prompt');
  final _log = ScrollController();
  final _paneScroll = ScrollController();
  StreamSubscription<void>? _changes;
  StreamSubscription<String>? _platformEvents;
  StreamSubscription<MusicState?>? _musicEvents;

  /// Decoded once per wallpaper; a rebuild never reloads it (that flashed the
  /// whole screen whenever a setting or the directory changed).
  MemoryImage? _wallpaper;
  Uint8List? _wallpaperBytes;
  BgMode? _wallpaperMode;
  bool? _showSystemWallpaper;
  List<LogLine> _lines = [];
  PaneSpec? _pane;
  int _selected = 0;
  List<Suggestion> _suggestions = [];
  int _suggestionIndex = 0;
  int _historyIndex = -1;
  bool _pickerOpen = false;
  bool _settingsSheetOpen = false;
  bool _editMode = false;
  bool _headerCollapsedForLog = false;
  bool _ready = false;
  bool _launcherResumed = true;
  MusicState? _musicState;

  /// The pane shows while something plays; after a pause it stays briefly
  /// (to resume) then hides. A paused session found on its own (e.g. Spotify
  /// closed but keeping its session) never shows.
  bool _musicVisible = false;
  Timer? _musicHide;
  static const musicPauseGrace = Duration(seconds: 8);

  void _setMusic(MusicState? state) {
    if (!mounted) return;
    _musicHide?.cancel();
    _musicHide = null;
    final playing = state?.playing ?? false;
    final wasVisible = _musicVisible;
    setState(() {
      _musicState = state;
      _musicVisible = playing || (state != null && wasVisible);
    });
    if (state != null && !playing && wasVisible) {
      _musicHide = Timer(musicPauseGrace, () {
        if (mounted) setState(() => _musicVisible = false);
      });
    }
  }

  String _bracket = '()';
  late DateTime _now = widget.clock();
  Timer? _clock;
  final _terminals = <_TerminalSession>[];
  int? _activeTerminal;
  bool _openingTerminal = false;
  _TerminalModifier _modifier = _TerminalModifier.none;
  late final HomeAgent _agent = HomeAgent(
    platform: widget.platform,
    shell: widget.shell,
    log: _appendLog,
    openTab: (command) => _openTerminal(command: command),
    submit: (line) => _submit(line, true),
  )..addListener(_agentChanged);

  void _agentChanged() {
    if (mounted) setState(() {});
  }

  /// Lines from the agent or voice mode. The log follows them unless it was
  /// scrolled up to read (see _LogState).
  void _appendLog(List<LogLine> lines) {
    if (!mounted || lines.isEmpty) return;
    setState(() => _lines = [..._lines, ...lines].takeLast(500).toList());
  }

  /// Bumped whenever the home page is shown again, so the log jumps to its end.
  int _homeVisit = 0;

  /// Ticks on each minute boundary; stopped while the launcher is not in front.
  void _scheduleClock() {
    _clock?.cancel();
    if (_editMode || _settingsSheetOpen || !_launcherResumed) return;
    final now = widget.clock();
    final next = DateTime(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute + 1,
    );
    _clock = Timer(next.difference(now) + const Duration(milliseconds: 50), () {
      if (!mounted) return;
      setState(() => _now = widget.clock());
      _scheduleClock();
    });
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      if (_controller.text == _promptNow) return;
      _promptBefore = _promptNow;
      _promptNow = _controller.text;
    });
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTouch;
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_onFocus);
    _scheduleClock();
    _load();
  }

  Future<bool> _unblockGate(String what) async {
    if (!mounted) return false;
    return showUnblockPuzzle(context, what);
  }

  Future<void> _load() async {
    widget.shell.unblockGate = _unblockGate;
    await widget.shell.init();
    if (!mounted) return;
    _changes = widget.shell.changes.listen((_) {
      if (mounted) setState(() {});
      // Only a change of background mode needs the wallpaper again.
      if (widget.shell.settings.bgMode != _wallpaperMode) _loadWallpaper();
    });
    final platform = widget.platform;
    if (platform != null) {
      final toolPlatform = platform is TerminalToolPlatform
          ? platform as TerminalToolPlatform
          : null;
      if (toolPlatform != null) {
        try {
          await toolPlatform.prepareTerminalTools();
        } catch (_) {}
      }
      _platformEvents = platform.events.listen((event) {
        if (event == 'wallpaperChanged') _loadWallpaper(force: true);
        screenEvent(event, _agent);
        if (event == 'homePressed') {
          // Match tapping ~ only when a terminal tab is selected.
          if (_activeTerminal != null) _selectLauncher();
          _resetForHome();
        }
        if (event.startsWith('bootstrap:') && mounted) {
          final text = _bootstrapEventText(event);
          if (text.isEmpty) return;
          final line = LogLine(text);
          // A progress bar updates its own line instead of adding one per percent.
          final replace =
              _isProgressEvent(event) &&
              _lines.isNotEmpty &&
              _lines.last.text.startsWith(line.text.substring(0, 8));
          setState(() {
            _lines = [
              ...(replace ? _lines.take(_lines.length - 1) : _lines),
              line,
            ].takeLast(500).toList();
          });
        }
      });
      _musicEvents = platform.musicEvents.listen((state) {
        _setMusic(state);
      });
    }
    setState(() {
      _ready = true;
      _bracket = widget.shell.settings.bracket;
    });
    await _loadWallpaper();
    await _refreshMusicState();
    _focus.requestFocus();
    await _restoreTerminals();
    if (mounted) unawaited(_agent.init());
  }

  Future<void> _refreshMusicState() async {
    if (!_launcherResumed || widget.platform == null) return;
    try {
      final state = await widget.platform!.currentMusicState();
      _setMusic(state);
    } catch (_) {}
  }

  Future<void> _loadWallpaper({bool force = false}) async {
    final platform = widget.platform;
    if (platform == null) return;
    final settings = widget.shell.settings;
    if (!force && settings.bgMode == _wallpaperMode) return;
    _wallpaperMode = settings.bgMode;
    Uint8List? bytes;
    try {
      bytes = settings.bgMode == BgMode.system
          ? await platform.systemWallpaper(1080)
          : null;
    } catch (_) {
      bytes = null;
    }
    if (!mounted) return;
    if (!_sameBytes(bytes, _wallpaperBytes)) {
      setState(() {
        _wallpaperBytes = bytes;
        _wallpaper = bytes == null ? null : MemoryImage(bytes);
      });
    }
    // The system wallpaper layer is only needed when we can't draw it ourselves.
    final show = settings.bgMode == BgMode.system && bytes == null;
    if (show != _showSystemWallpaper) {
      _showSystemWallpaper = show;
      try {
        await platform.setShowSystemWallpaper(show);
      } catch (_) {}
    }
  }

  static bool _sameBytes(Uint8List? a, Uint8List? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _onFocus() => setState(() {});

  _TerminalSession? get _activeSession =>
      _activeTerminal == null ? null : _terminals[_activeTerminal!];

  /// Download and unpack progress share one bar each (redrawn in place).
  static bool _isProgressEvent(String event) =>
      event.startsWith('bootstrap:download:') ||
      event.startsWith('bootstrap:extract:');

  String _bootstrapEventText(String event) {
    if (_isProgressEvent(event)) {
      final download = event.startsWith('bootstrap:download:');
      final value = int.tryParse(event.substring(event.lastIndexOf(':') + 1));
      final pct = (value ?? 0).clamp(0, 100);
      final filled = (pct / 10).round();
      final label = download
          ? 'downloading dependencies'
          : 'unpacking dependencies  ';
      return '$label [${List.filled(filled, '#').join()}${List.filled(10 - filled, '-').join()}] $pct%';
    }
    return switch (event) {
      // The unpacking bar says it; no extra line.
      'bootstrap:extract' => '',
      'bootstrap:setup' => 'setting it up…',
      'bootstrap:done' => 'ready',
      _ when event.startsWith('bootstrap:error:') =>
        'setup error: ${event.substring('bootstrap:error:'.length)}',
      _ => event,
    };
  }

  Future<void> _openTerminal({SavedTerminal? restore, String? command}) async {
    if (_openingTerminal || _terminals.length >= 8) return;
    _openingTerminal = true;
    String filesDir;
    try {
      filesDir =
          await widget.platform?.privateDir() ?? Directory.systemTemp.path;
    } catch (_) {
      filesDir = Directory.systemTemp.path;
    }
    var installed = false;
    final platform = widget.platform;
    if (platform != null) {
      try {
        installed = await platform.bootstrapInstalled();
      } catch (_) {}
    }
    if (!mounted) return;
    final home = filesDir;
    final cwd = restore?.cwd;
    // Arch Linux once installed (a restored tab starts in its old folder;
    // the login script falls back to home if it is gone). Android's sh only
    // without a platform (tests) or when Arch can't start.
    TerminalPtySpec? spec;
    String? startProblem;
    if (installed) {
      try {
        final command = await platform!.userlandShell(cwd);
        if (command != null) spec = specFromAslCommand(command);
      } catch (e) {
        startProblem = '$e';
      }
      if (spec == null) {
        startProblem ??= 'no start command';
        spec = androidShellSpec(home);
      }
    } else if (platform == null) {
      spec = androidShellSpec(home);
    }
    if (!mounted) return;
    final introText = [
      if (restore != null) _restoredText(restore),
      if (startProblem != null)
        'the terminal could not start ($startProblem); this is Android\'s plain shell.\r\n',
    ].join();
    final session = _TerminalSession(
      home: home,
      ptyFactory: widget.ptyFactory,
      // A restored tab shows its old output first, then a fresh shell.
      initialText: introText.isEmpty ? null : introText,
      cwd: cwd,
      onOutputChanged: _scheduleSave,
      onRecordRequest: _recordTab,
      spec: spec,
      onInput: _onTerminalInput,
      onChanged: () {
        if (mounted) setState(() {});
      },
      // `exit` (or the shell ending) closes its tab.
      onExited: (session) {
        if (!mounted) return;
        _closeTerminal(_terminals.indexOf(session));
      },
      onOpen: _openFromTerminal,
    );
    _terminals.add(session);
    _openingTerminal = false;
    session.focus.addListener(_onTerminalFocusChanged);
    _terminalsChanged();
    if (restore != null) {
      // Restored in the background: the launcher stays where it is.
      setState(() {});
      return;
    }
    _activeTerminal = _terminals.length - 1;
    _promptAutofocus = true;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_activeSession, session))
        session.focus.requestFocus();
    });
    if (!installed && platform != null) {
      unawaited(_installForTerminal(session, filesDir, command: command));
    } else if (command != null) {
      // Typed ahead: the shell reads it once it is up.
      Timer(const Duration(milliseconds: 700), () {
        if (!session.closed) session.write('$command\r');
      });
    }
  }

  Future<void> _installForTerminal(
    _TerminalSession session,
    String filesDir, {
    String? command,
  }) async {
    final platform = widget.platform;
    if (platform == null) return;
    var onProgressLine = false;
    String? progressKind;
    final events = platform.events.listen((event) {
      if (!event.startsWith('bootstrap:') || session.closed) return;
      final text = _bootstrapEventText(event);
      if (text.isEmpty) return;
      if (_isProgressEvent(event)) {
        // Redraw one progress line in place (carriage return, clear the
        // line); a new kind of progress starts on its own line.
        final kind = event.substring(0, event.lastIndexOf(':'));
        final newLine = onProgressLine && kind != progressKind ? '\r\n' : '';
        session.writeDisplay('$newLine\r\x1b[K$text');
        onProgressLine = true;
        progressKind = kind;
      } else {
        session.writeDisplay('${onProgressLine ? '\r\n' : ''}$text\r\n');
        onProgressLine = false;
      }
    });
    var installed = false;
    String? error;
    try {
      final bootstrap = widget.bootstrapAsset();
      session.writeDisplay('${kBootstrapSetupText(bootstrap)}\r\n');
      await platform.installBootstrap(bootstrap.url, bootstrap.sha256);
      installed = await platform.bootstrapInstalled();
      if (!installed) error = 'bootstrap did not report a completed install';
    } catch (e) {
      error = '$e';
      try {
        installed = await platform.bootstrapInstalled();
      } catch (_) {}
    } finally {
      await events.cancel();
    }
    if (session.closed || !mounted || !_terminals.contains(session)) return;
    if (installed) {
      try {
        final shellCommand = await platform.userlandShell(null);
        if (shellCommand != null && !session.closed) {
          session.start(specFromAslCommand(shellCommand));
          // Linux is there now: the home bar's agent can set itself up.
          unawaited(_agent.refresh());
          if (command != null) {
            Timer(const Duration(milliseconds: 1500), () {
              if (!session.closed) session.write('$command\r');
            });
          }
          return;
        }
        error = 'no start command';
      } catch (e) {
        error = '$e';
      }
      if (session.closed) return;
    }
    session.writeDisplay(
      'bootstrap failed: ${error ?? 'unknown error'}\r\n'
      'type `setup` in the launcher (~ tab) to retry\r\n',
    );
    session.start(androidShellSpec(filesDir));
  }

  /// `termrec [seconds]` in a tab: record it to Download/terminal-recording.jsonl
  /// (or app storage) and say where.
  Future<void> _recordTab(_TerminalSession session, int seconds) async {
    final platform = widget.platform;
    String dir;
    try {
      dir = platform == null
          ? Directory.systemTemp.path
          : '${await platform.externalStorageRoot()}/Download';
      if (!Directory(dir).existsSync())
        throw const FileSystemException('no Download folder');
    } catch (_) {
      dir = platform == null
          ? Directory.systemTemp.path
          : await platform.privateDir();
    }
    final file = File('$dir/terminal-recording.jsonl');
    final length = Duration(seconds: seconds.clamp(5, 300));
    try {
      session.startRecording(file, length);
      session.writeDisplay(
        '\r\n[recording this tab for ${length.inSeconds} s -> ${file.path}]\r\n',
      );
    } catch (e) {
      session.writeDisplay('\r\n[could not record: $e]\r\n');
    }
  }

  /// `xdg-open <link|file>` from a terminal.
  Future<void> _openFromTerminal(
    _TerminalSession session,
    String target,
  ) async {
    final platform = widget.platform;
    if (platform == null || target.isEmpty) return;
    final isLink = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(target);
    var opened = false;
    try {
      opened = isLink
          ? await platform.openUrl(target)
          : await platform.openFile(target);
    } catch (_) {}
    if (!opened && !session.closed) {
      session.writeDisplay(
        '\r\nxdg-open: nothing on this phone can open $target\r\n',
      );
    }
  }

  void _onTerminalFocusChanged() {
    if (mounted) setState(() {});
  }

  void _selectLauncher({bool focus = true}) {
    _activeTerminal = null;
    _modifier = _TerminalModifier.none;
    _promptAutofocus = focus;
    setState(() {});
    if (focus) _focus.requestFocus();
  }

  void _selectTerminal(int index, {bool focus = true}) {
    if (index < 0 || index >= _terminals.length) return;
    _activeTerminal = index;
    _modifier = _TerminalModifier.none;
    _promptAutofocus = focus;
    _focus.unfocus();
    setState(() {});
    if (!focus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _activeSession?.focus.requestFocus();
    });
  }

  double _swipeDistance = 0;

  /// Header pieces (banner, time) that fly between the launcher and terminal
  /// headers when the view changes.
  final _flights = _FlightRegistry();
  final _flightLayer = GlobalKey<_FlightLayerState>();
  bool? _builtLauncher;

  /// Whether the launcher prompt takes focus (and so the keyboard) when it is
  /// built again. Off after a swipe with the keyboard down.
  bool _promptAutofocus = true;

  /// A sideways swipe steps through `~`, then each terminal, and loops round.
  /// The keyboard stays as it was: up if it was up, down if it was down.
  void _swipeTabs(DragEndDetails details) {
    final distance = _swipeDistance;
    _swipeDistance = 0;
    final velocity = details.primaryVelocity ?? 0;
    final count = _terminals.length + 1;
    if (count < 2) return;
    final int step;
    if (velocity.abs() > 300) {
      step = velocity < 0 ? 1 : -1;
    } else if (distance.abs() > 60) {
      step = distance < 0 ? 1 : -1;
    } else {
      return;
    }
    // The keyboard really on screen, not just a focused field: Android's back
    // gesture hides the keyboard but leaves the field focused.
    final keyboardUp =
        MediaQuery.viewInsetsOf(context).bottom > 0 &&
        (_focus.hasFocus || _activeSession?.focus.hasFocus == true);
    if (!keyboardUp) FocusManager.instance.primaryFocus?.unfocus();
    final current = _activeTerminal == null ? 0 : _activeTerminal! + 1;
    final next = (current + step) % count;
    if (next == 0) {
      _selectLauncher(focus: keyboardUp);
    } else {
      _selectTerminal(next - 1, focus: keyboardUp);
    }
  }

  void _closeTerminal(int index) {
    if (index < 0 || index >= _terminals.length) return;
    final wasActive = _activeTerminal == index;
    final oldActive = _activeTerminal;
    final session = _terminals.removeAt(index);
    session.focus.removeListener(_onTerminalFocusChanged);
    session.dispose();
    _terminalsChanged();
    if (wasActive) {
      _activeTerminal = null;
      _promptAutofocus = true;
      _focus.requestFocus();
    } else if (oldActive != null && index < oldActive) {
      _activeTerminal = oldActive - 1;
    }
    setState(() {});
  }

  /// Tabs were opened or closed: tell Android (it keeps them alive while any
  /// are open) and save the list straight away.
  void _terminalsChanged() {
    final platform = widget.platform;
    if (platform != null)
      unawaited(platform.setTerminalSessions(_terminals.length));
    _saveTerminals();
  }

  Timer? _saveTimer;
  TerminalStore? _store;

  /// Output arrived: save within 10 s (once, however much arrives).
  void _scheduleSave() {
    if (_store == null || (_saveTimer?.isActive ?? false)) return;
    _saveTimer = Timer(const Duration(seconds: 10), _saveTerminals);
  }

  void _saveTerminals() {
    final store = _store;
    if (store == null) return;
    _saveTimer?.cancel();
    unawaited(
      store.save([
        for (final t in _terminals)
          if (!t.closed)
            SavedTerminal(cwd: t.cwd, scrollback: t.scrollbackText()),
      ]),
    );
  }

  /// Saved tabs come back after the app was killed or the phone restarted.
  Future<void> _restoreTerminals() async {
    final platform = widget.platform;
    TerminalStore? store = widget.terminalStore;
    if (store == null && platform != null) {
      try {
        store = TerminalStore(
          '${await platform.privateDir()}/terminal_sessions.json',
        );
      } catch (_) {}
    }
    if (store == null || !mounted) return;
    final saved = await store.load();
    var installed = platform == null;
    if (platform != null) {
      try {
        installed = await platform.bootstrapInstalled();
      } catch (_) {}
    }
    if (!mounted) return;
    // Without the userland a restored tab would start the download again.
    if (installed) {
      for (final tab in saved.take(8)) {
        await _openTerminal(restore: tab);
        if (!mounted) return;
      }
    }
    _store = store;
    _saveTerminals();
    // A fresh start: whatever an earlier run left the service showing, it now
    // matches the tabs that exist.
    if (platform != null)
      unawaited(platform.setTerminalSessions(_terminals.length));
  }

  static String _restoredText(SavedTerminal tab) {
    final old = tab.scrollback.isEmpty
        ? ''
        : '${tab.scrollback.replaceAll('\n', '\r\n')}\r\n';
    return '$old\x1b[2m── restored after a restart · programs that were running have ended ──\x1b[0m\r\n';
  }

  void _armModifier(bool shift) {
    final session = _activeSession;
    if (session != null && !session.focus.hasFocus)
      session.focus.requestFocus();
    setState(() {
      _modifier = shift ? _TerminalModifier.ctrlShift : _TerminalModifier.ctrl;
    });
  }

  void _onTerminalInput(_TerminalSession session, String data) {
    if (!identical(session, _activeSession)) {
      // Not typed (only the tab on screen gets keys): the terminal answering
      // its program, e.g. fish's start-up "what terminal are you?" query.
      // Dropping these left fish in restored background tabs waiting forever.
      session.write(data);
      return;
    }
    if (session.exited && (data.contains('\r') || data.contains('\n'))) {
      session.restart();
      return;
    }
    final modifier = _modifier;
    if (modifier == _TerminalModifier.none) {
      session.write(data);
      return;
    }
    setState(() => _modifier = _TerminalModifier.none);
    // CTRL+SHIFT+V pastes and CTRL+SHIFT+C copies, as in desktop terminals.
    if (modifier == _TerminalModifier.ctrlShift && data.toLowerCase() == 'v') {
      unawaited(_pasteInto(session));
      return;
    }
    if (modifier == _TerminalModifier.ctrlShift && data.toLowerCase() == 'c') {
      final range = session.controller.selection;
      if (range != null) {
        final text = session.terminal.buffer.getText(range);
        unawaited(Clipboard.setData(ClipboardData(text: text)));
        session.controller.clearSelection();
      }
      return;
    }
    final arrow = modifiedArrow(
      data,
      shift: modifier == _TerminalModifier.ctrlShift,
    );
    if (arrow != null) {
      session.write(arrow);
      return;
    }
    final code = terminalControlByte(data);
    if (code == null) {
      session.write(data);
    } else {
      session.writeBytes(Uint8List.fromList([code]));
    }
  }

  /// Clipboard text into the terminal; bracketed when the program asked for
  /// it, so a shell doesn't run pasted lines by itself.
  Future<void> _pasteInto(_TerminalSession session) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted) return;
    session.terminal.paste(text);
  }

  void _sendTerminalKey(String key) {
    final session = _activeSession;
    if (session == null) return;
    // The phone keyboard keeps typing into the terminal after a key cap.
    if (!session.focus.hasFocus) session.focus.requestFocus();
    final data = switch (key) {
      'esc' => '\x1b',
      'tab' => '\x09',
      '↑' => '\x1b[A',
      '↓' => '\x1b[B',
      '→' => '\x1b[C',
      '←' => '\x1b[D',
      'clr' => '\x0c',
      _ => key,
    };
    _onTerminalInput(session, data);
  }

  void _launcherModifierKey(String key) {
    final modifier = _modifier;
    if (modifier == _TerminalModifier.none) return;
    setState(() => _modifier = _TerminalModifier.none);
    switch (key.toLowerCase()) {
      case 'c':
        _controller.clear();
      case 'l':
        setState(() => _lines = []);
      case 'a':
        _controller.selection = const TextSelection.collapsed(offset: 0);
      case 'e':
        _controller.selection = TextSelection.collapsed(
          offset: _controller.text.length,
        );
      case 'u':
        final end = _controller.selection.baseOffset.clamp(
          0,
          _controller.text.length,
        );
        _controller.value = TextEditingValue(
          text: _controller.text.substring(end),
          selection: const TextSelection.collapsed(offset: 0),
        );
      case 'k':
        final at = _controller.selection.baseOffset.clamp(
          0,
          _controller.text.length,
        );
        _controller.value = TextEditingValue(
          text: _controller.text.substring(0, at),
          selection: TextSelection.collapsed(offset: at),
        );
      case 'w':
        final at = _controller.selection.baseOffset.clamp(
          0,
          _controller.text.length,
        );
        final before = _controller.text.substring(0, at);
        final start = before.trimRight().lastIndexOf(' ') + 1;
        _controller.value = TextEditingValue(
          text:
              _controller.text.substring(0, start) +
              _controller.text.substring(at),
          selection: TextSelection.collapsed(offset: start),
        );
      default:
        _keyAction(key);
    }
    _focus.requestFocus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _launcherResumed = true;
      // Back in front: the unlock event isn't sent when the screen comes back
      // within the lock's grace period, so this wakes the home chat too.
      unawaited(_agent.screenOn());
      // Re-post the "terminals running" notice: after notifications are
      // allowed (the prompt pauses the app) it shows only once posted again.
      if (_terminals.isNotEmpty)
        unawaited(widget.platform?.setTerminalSessions(_terminals.length));
      setState(() => _now = widget.clock());
      _scheduleClock();
      _refreshMusicState();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _launcherResumed = false;
      // Let go of the keyboard while leaving, so the frame Android shows on the
      // way back is the normal layout. Keeping it showed the keyboard layout
      // (collapsed header, raised glass cards) and then jumped: the Home flicker.
      _resetForHome();
    } else if (state == AppLifecycleState.paused) {
      _launcherResumed = false;
      _clock?.cancel();
      // Android may kill a paused app: save the tabs as they are now.
      _saveTerminals();
    }
  }

  /// Home state: keyboard down, no list open. Used when leaving the launcher
  /// and when Home is pressed while it is already in front.
  void _resetForHome() {
    // Coming back shows the newest lines.
    _homeVisit++;
    if (_focus.hasFocus) _focus.unfocus();
    if (_settingsSheetOpen) {
      _settingsSheetOpen = false;
      uiNavigatorOf(context, rootNavigator: true).pop();
    }
    _leaveEditMode();
    if (!mounted) return;
    setState(() {});
    if (_pane != null || _suggestions.isNotEmpty || _headerCollapsedForLog) {
      setState(() {
        _pane = null;
        _suggestions = [];
        _suggestionIndex = 0;
        _headerCollapsedForLog = false;
      });
    }
  }

  @override
  void dispose() {
    if (widget.shell.unblockGate == _unblockGate)
      widget.shell.unblockGate = null;
    _musicHide?.cancel();
    _saveTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _clock?.cancel();
    _changes?.cancel();
    _platformEvents?.cancel();
    _musicEvents?.cancel();
    _agent.removeListener(_agentChanged);
    _agent.dispose();
    _controller.dispose();
    _focus.dispose();
    _log.dispose();
    _paneScroll.dispose();
    for (final session in _terminals) {
      session.focus.removeListener(_onTerminalFocusChanged);
      session.dispose();
    }
    _terminals.clear();
    super.dispose();
  }

  void _changed(String value) {
    // CTRL armed and one character typed on the phone keyboard: run the
    // shortcut instead of typing it.
    if (_modifier != _TerminalModifier.none &&
        value.length == _promptBefore.length + 1) {
      var at = 0;
      while (at < _promptBefore.length && value[at] == _promptBefore[at]) {
        at++;
      }
      final typed = value[at];
      _controller.value = TextEditingValue(
        text: _promptBefore,
        selection: TextSelection.collapsed(offset: at),
      );
      _launcherModifierKey(typed);
      value = _controller.text;
    }
    _historyIndex = -1;
    _suggestionIndex = 0;
    // Cleared prompt: no suggestions until something is typed again.
    setState(
      () => _suggestions = value.trim().isEmpty
          ? []
          : widget.shell.suggest(value),
    );
  }

  /// Runs a line from the prompt, or (with [voice]) one heard in voice mode;
  /// returns what voice mode should say about it.
  Future<String?> _submit([String? value, bool voice = false]) async {
    final line = value ?? _controller.text;
    if (line.trim().isEmpty && _pane != null) {
      _activateRow(_selected);
      return null;
    }
    if (line.trim().isEmpty) return null;
    final result = await widget.shell.run(line);
    if (!mounted) return null;
    final agent = result.agent;
    // An unknown command's "not found" lines show only when no agent answers.
    final forAgent = agent?.kind == AgentRequestKind.prompt;
    setState(() {
      _lines = result.clearLog
          ? []
          : [
              ..._lines,
              LogLine(voice ? '“$line”' : line, LineKind.command),
              if (!forAgent) ...result.lines,
            ].takeLast(500).toList();
      if (!voice) _controller.clear();
      _suggestions = [];
      _suggestionIndex = 0;
      _historyIndex = -1;
      if (result.pane != null) {
        _pane = result.pane;
        _selected = 0;
      } else if (result.closePane ||
          (!result.keepPane && !line.trimLeft().startsWith('ls'))) {
        _pane = null;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_log.hasClients) {
        _log.animateTo(
          _log.position.maxScrollExtent,
          duration: context.ui.motionFast,
          curve: Curves.easeOut,
        );
      }
      if (!voice) _focus.requestFocus();
    });
    if (agent != null) {
      if (forAgent && voice)
        return _agent.voicePrompt(agent.text, fallback: result.lines);
      return _agent.handle(agent, fallback: result.lines, voice: voice);
    }
    // A known command in voice mode: say its first lines.
    return result.lines.take(2).map((l) => l.text).join('. ');
  }

  /// A button left of the banner: the phone's camera or assistant, or an app.
  Future<void> _openQuickApp(int slot) async {
    final value = widget.shell.settings.quickApps[slot];
    if (value.startsWith('@')) {
      await widget.platform?.openDefaultApp(value.substring(1));
    } else {
      await widget.shell.launchPackage(value);
    }
  }

  /// Long press: the quick apps settings (pick each button's app).
  void _editQuickApp(int slot) => _openSettingsSheet(SettingsCategory.quick);

  void _acceptSuggestion() {
    if (_suggestions.isEmpty) return;
    final s = _suggestions[_suggestionIndex % _suggestions.length];
    _controller.value = TextEditingValue(
      text: s.replacement,
      selection: TextSelection.collapsed(offset: s.replacement.length),
    );
    setState(() {
      _suggestionIndex = (_suggestionIndex + 1) % _suggestions.length;
      _suggestions = widget.shell.suggest(_controller.text);
    });
    _focus.requestFocus();
  }

  void _history(int direction) {
    if (_pane != null) {
      _moveSelection(direction);
      return;
    }
    final h = widget.shell.history;
    if (h.isEmpty) return;
    _historyIndex = (_historyIndex < 0 ? h.length : _historyIndex) + direction;
    _historyIndex = _historyIndex.clamp(0, h.length);
    final text = _historyIndex == h.length ? '' : h[_historyIndex];
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _changed(text);
  }

  void _moveSelection(int delta) {
    if (_pane == null || _pane!.rows.isEmpty) return;
    setState(
      () => _selected = (_selected + delta).clamp(0, _pane!.rows.length - 1),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_paneScroll.hasClients) return;
      final target = (_selected * 30.0).clamp(
        0.0,
        _paneScroll.position.maxScrollExtent,
      );
      _paneScroll.animateTo(
        target,
        duration: context.ui.motionFast,
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _activateRow(int index) async {
    if (_pane == null || index < 0 || index >= _pane!.rows.length) return;
    final row = _pane!.rows[index];
    final action = row.action;
    if (action is LaunchAppAction) {
      // Launch the exact package and show the outcome in the log (a tap used to
      // run `start <package>`, which matched nothing and was never shown).
      final result = await widget.shell.launchPackage(action.package);
      if (!mounted) return;
      setState(() {
        _lines = [
          ..._lines,
          LogLine('start ${row.title}', LineKind.command),
          ...result.lines,
        ].takeLast(500).toList();
        _pane = null;
        _suggestions = [];
        _headerCollapsedForLog = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_log.hasClients) _log.jumpTo(_log.position.maxScrollExtent);
      });
      return;
    }
    if (action is CallAction) await _submit('call ${action.number}');
    if (action is RunCommandAction) await _submit(action.commandLine);
  }

  void _insert(String value) {
    final old = _controller.value;
    final text = old.text.replaceRange(
      old.selection.start,
      old.selection.end,
      value,
    );
    final offset = old.selection.start + value.length;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset),
    );
    _changed(text);
    _focus.requestFocus();
  }

  void _keyAction(String key) {
    if (_activeSession != null) {
      _sendTerminalKey(key);
      return;
    }
    if (_modifier != _TerminalModifier.none) {
      _launcherModifierKey(key);
      return;
    }
    switch (key) {
      case 'tab':
        _acceptSuggestion();
      case '↑':
        _history(-1);
      case '↓':
        _history(1);
      case '←':
        _moveCursor(-1);
      case '→':
        _moveCursor(1);
      case 'esc':
        if (_pickerOpen || _pane != null) {
          setState(() {
            _pickerOpen = false;
            _pane = null;
          });
        }
      case 'clr':
        setState(() => _lines = []);
      default:
        _insert(key);
    }
  }

  void _moveCursor(int amount) {
    final s = _controller.selection;
    final at = (s.baseOffset + amount).clamp(0, _controller.text.length);
    _controller.selection = TextSelection.collapsed(offset: at);
    _focus.requestFocus();
  }

  /// Kept as one provider per wallpaper so the backdrop blurs it only once.
  FileImage? _fileImage;
  ImageProvider? _backgroundImage(Settings settings) {
    switch (settings.bgMode) {
      case BgMode.black:
        return null;
      case BgMode.image:
        final path = settings.currentWallpaperPath;
        if (path == null) return null;
        if (_fileImage?.file.path != path) _fileImage = FileImage(File(path));
        return _fileImage;
      case BgMode.system:
        return _wallpaper;
    }
  }

  /// Double tap on the empty middle locks the phone.
  Future<void> _lockScreen() async {
    final platform = widget.platform;
    if (platform == null) return;
    var result = LockResult.failed;
    try {
      result = await platform.lockScreen();
    } catch (_) {}
    if (result == LockResult.locked || !mounted) return;
    final message = switch (result) {
      LockResult.off =>
        'to lock: Terminal Launcher is switched off in Accessibility. opening it: turn it on '
            '(greyed out? App info > menu > Allow restricted settings first)',
      LockResult.stopped =>
        'to lock: Terminal Launcher is on in Accessibility but Android stopped it. '
            'opening it: turn it off and on again',
      LockResult.old => 'locking needs Android 9 or newer',
      _ => 'Android refused to lock the screen',
    };
    setState(() {
      _lines = [
        ..._lines,
        LogLine(message, LineKind.error),
      ].takeLast(500).toList();
    });
    if (result == LockResult.off || result == LockResult.stopped) {
      try {
        await platform.requestPermission(LauncherPermission.accessibility);
      } catch (_) {}
    }
  }

  void _enterEditMode() {
    if (!mounted || _editMode || _settingsSheetOpen) return;
    // Don't steal a long press while text in the prompt is being selected.
    if (!_controller.selection.isCollapsed) return;
    _clock?.cancel();
    _focus.unfocus();
    setState(() {
      _pane = null;
      _suggestions = [];
      _suggestionIndex = 0;
      _pickerOpen = false;
      _editMode = true;
    });
  }

  void _leaveEditMode() {
    if (!_editMode) return;
    setState(() => _editMode = false);
    _scheduleClock();
  }

  void _openEditCategory(String name) {
    if (!_editMode || _settingsSheetOpen) return;
    if (name == 'android') {
      unawaited(widget.shell.run('settings'));
      return;
    }
    _openSettingsSheet(
      SettingsCategory.values.firstWhere((value) => value.name == name),
    );
  }

  void _openSettingsSheet(SettingsCategory category) {
    if (_settingsSheetOpen) return;
    final name = category.name;
    _focus.unfocus();
    setState(() => _settingsSheetOpen = true);
    final opened = showUiBottomSheet<void>(
      context: context,
      title: '[$name]',
      snaps: switch (category) {
        SettingsCategory.wallpaper => const [0, .48],
        SettingsCategory.lockscreen => const [0, .34],
        SettingsCategory.colours => const [0, .5],
        SettingsCategory.text => const [0, .94],
        SettingsCategory.clock => const [0, .46],
        SettingsCategory.keys => const [0, .38],
        SettingsCategory.reels => const [0, .42],
        SettingsCategory.permissions => const [0, .84],
        SettingsCategory.quick => const [0, .6],
        SettingsCategory.agent => const [0, .8],
      },
      initialSnap: 1,
      glass: false,
      bodyBuilder: (context, controller) => StreamBuilder<void>(
        stream: widget.shell.changes,
        builder: (context, _) => UiTheme(
          data: launcherTheme(widget.shell.settings, solid: true),
          child: SettingsSheet(
            category: category,
            shell: widget.shell,
            platform: widget.platform,
            controller: controller,
            agent: _agent,
          ),
        ),
      ),
    );
    opened.whenComplete(() {
      if (!mounted) return;
      _settingsSheetOpen = false;
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const SizedBox.expand();
    final settings = widget.shell.settings;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (_, result) {
        if (_editMode) {
          _leaveEditMode();
        } else if (_pane != null || _pickerOpen) {
          setState(() {
            _pane = null;
            _pickerOpen = false;
          });
        }
      },
      child: UiTheme(
        data: launcherTheme(settings, solid: false),
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                key: const ValueKey('edit-window-tap-target'),
                behavior: HitTestBehavior.opaque,
                onTap: _editMode ? _leaveEditMode : null,
                child: AbsorbPointer(
                  absorbing: _editMode,
                  child: AnimatedScale(
                    key: const ValueKey('edit-window'),
                    scale: _editMode ? .7 : 1,
                    alignment: Alignment.topCenter,
                    duration: context.uiAnimate
                        ? context.ui.motionSlow
                        : Duration.zero,
                    curve: Curves.easeOutCubic,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        _editMode ? context.ui.radiusLg : 0,
                      ),
                      // The wallpaper is blurred once here; the glass cards
                      // paint slices of that copy instead of re-blurring the
                      // screen on every frame.
                      child: UiGlassBackdrop(
                        image: _backgroundImage(settings),
                        color: settings.bgMode == BgMode.black
                            ? const Color(0xff000000)
                            : const Color(0x00000000),
                        dim: settings.bgMode == BgMode.black
                            ? 0
                            : settings.dim / 100,
                        child: Builder(builder: _build),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: box.maxHeight * .7 + context.ui.space3,
                left: 0,
                right: 0,
                bottom: 0,
                child: AnimatedSwitcher(
                  duration: context.uiAnimate
                      ? context.ui.motionSlow
                      : Duration.zero,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeOutCubic,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, .12),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: _editMode
                      ? UiTheme(
                          key: const ValueKey('edit-categories'),
                          data: launcherTheme(settings, solid: true),
                          child: _EditCategories(onTap: _openEditCategory),
                        )
                      : const SizedBox(key: ValueKey('edit-categories-empty')),
                ),
              ),
              // Voice mode: the accent glow and orb at the bottom of the screen.
              Positioned.fill(
                child: ListenableBuilder(
                  listenable: _agent,
                  builder: (context, _) => VoiceGlow(
                    phase: _agent.voicePhase,
                    color: context.ui.primary,
                    animate: context.uiAnimate,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _build(BuildContext context) {
    final launcherNow = _activeSession == null;
    if (_builtLauncher != null &&
        _builtLauncher != launcherNow &&
        context.uiAnimate) {
      _flightLayer.currentState?.fly(
        toTerminal: !launcherNow,
        duration: context.ui.motionSlow * 1.5,
      );
    }
    _builtLauncher = launcherNow;
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildBody(context),
        Positioned.fill(
          child: _FlightLayer(
            key: _flightLayer,
            registry: _flights,
            tabs: _tabStrip(),
            banner: widget.shell.settings.banner,
            clock24: widget.shell.settings.clock24,
            clock: widget.clock,
          ),
        ),
      ],
    );
  }

  // Tabs under the banner: `~` is the launcher, then terminals, `+` adds one.
  Widget _tabStrip() => _TabStrip(
    terminalCount: _terminals.length,
    active: _activeTerminal,
    activeTitle: _activeTerminal == null
        ? null
        : _terminals[_activeTerminal!].title,
    onLauncher: _selectLauncher,
    onTerminal: _selectTerminal,
    onAdd: _openTerminal,
    onClose: _closeTerminal,
  );

  Widget _buildBody(BuildContext context) {
    final media = MediaQuery.of(context);
    // Keyboard space counts only while the prompt has focus. Android reports the
    // keyboard closing late when the launcher comes back to the front; trusting
    // that stale inset showed the keyboard layout and then jumped (Home flicker).
    final editorFocused =
        _focus.hasFocus || _activeSession?.focus.hasFocus == true;
    final keyboardInset = editorFocused ? media.viewInsets.bottom : 0.0;
    final keyboardOpen = keyboardInset > 0;
    final bottomInset = math.max(keyboardInset, media.viewPadding.bottom);
    final tabStrip = _tabStrip();
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: true,
        bottom: false,
        child: Column(
          children: [
            // Header and log share the space above the list and prompt. The
            // header is capped at that height, so while it animates it is
            // clipped rather than pushing the prompt and key bar off screen.
            Expanded(
              // Swiping left or right moves between tabs in a loop. Only
              // touch drags count; the terminal's own drag is mouse-only and
              // its scroll is vertical, so neither competes with this.
              child: GestureDetector(
                key: const ValueKey('tab-swipe'),
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: (_) => _swipeDistance = 0,
                onHorizontalDragUpdate: (d) =>
                    _swipeDistance += d.primaryDelta ?? 0,
                onHorizontalDragEnd: _swipeTabs,
                onHorizontalDragCancel: () => _swipeDistance = 0,
                // A short fade between the launcher and a terminal; nothing
                // animates once it has switched (and none with animations off).
                child: AnimatedSwitcher(
                  // As long as the header flight, so the rest fades out while
                  // the banner and time move.
                  duration: context.uiAnimate
                      ? context.ui.motionSlow * 1.5
                      : Duration.zero,
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: KeyedSubtree(
                    key: ValueKey(
                      _activeSession == null
                          ? 'launcher-view'
                          : 'terminal-view',
                    ),
                    child: _activeSession == null
                        ? LayoutBuilder(
                            builder: (context, box) => Column(
                              children: [
                                ConstrainedBox(
                                  // Leave room for the tab row under the header.
                                  constraints: BoxConstraints(
                                    maxHeight: math.max(
                                      0,
                                      box.maxHeight - _TabStrip.height,
                                    ),
                                  ),
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onLongPress: _enterEditMode,
                                    child: _Header(
                                      now: _now,
                                      weekStart:
                                          widget.shell.settings.weekStart,
                                      banner: widget.shell.settings.banner,
                                      // A constrained test window can be shorter than the expanded
                                      // header plus the glass controls; collapse it once suggestions
                                      // are visible so the prompt remains usable without overflow.
                                      collapsed:
                                          keyboardOpen ||
                                          _headerCollapsedForLog ||
                                          (media.size.height < 650 &&
                                              (_suggestions.isNotEmpty ||
                                                  _pane != null)),
                                      glitch: widget.shell.settings.glitch,
                                      active: !_editMode && !_settingsSheetOpen,
                                      clock24: widget.shell.settings.clock24,
                                      clock: widget.clock,
                                      instantCollapse: _headerCollapsedForLog,
                                      showWallpaperNavigation:
                                          widget.shell.settings.bgMode ==
                                              BgMode.image &&
                                          widget
                                                  .shell
                                                  .settings
                                                  .wallpapers
                                                  .length >=
                                              2,
                                      onWallpaperPrevious: () =>
                                          _cycleWallpaper('bg prev'),
                                      onWallpaperNext: () =>
                                          _cycleWallpaper('bg next'),
                                      flights: _flights,
                                      quickApps: [
                                        for (var i = 0; i < 2; i++)
                                          _QuickAppButton(
                                            key: ValueKey('quick-app-${i + 1}'),
                                            value: widget
                                                .shell
                                                .settings
                                                .quickApps[i],
                                            platform: widget.platform,
                                            iconFor: widget.shell.iconFor,
                                            onTap: () => _openQuickApp(i),
                                            onLongPress: () => _editQuickApp(i),
                                          ),
                                      ],
                                      onClock: () => widget.platform
                                          ?.openDefaultApp('clock'),
                                      onCalendar: () => widget.platform
                                          ?.openDefaultApp('calendar'),
                                    ),
                                  ),
                                ),
                                _FlightAnchor.wrap(
                                  _flights,
                                  'launcher/tabs',
                                  tabStrip,
                                ),
                                Expanded(
                                  child: _Log(
                                    lines: _lines,
                                    controller: _log,
                                    onPullDown: () =>
                                        widget.platform?.expandNotifications(),
                                    onDoubleTap: _lockScreen,
                                    onLongPress: _enterEditMode,
                                    visit: _homeVisit,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : _TerminalArea(
                            now: _now,
                            weekStart: widget.shell.settings.weekStart,
                            banner: widget.shell.settings.banner,
                            glitch: widget.shell.settings.glitch,
                            clock24: widget.shell.settings.clock24,
                            clock: widget.clock,
                            sessions: _terminals,
                            active: _activeTerminal!,
                            accent: context.ui.primary,
                            tabs: tabStrip,
                            flights: _flights,
                            onClose: () => _closeTerminal(_activeTerminal!),
                            onPaste: _pasteInto,
                            onLink: _openFromTerminal,
                          ),
                  ),
                ),
              ),
            ),
            // One see-through near-black strip, like the keyboard's own
            // background, so lists, prompt and keys run on into the keyboard.
            ColoredBox(
              key: const ValueKey('key-strip'),
              color: keyStripColour,
              child: Padding(
                padding: EdgeInsets.only(top: context.ui.space1),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_activeSession == null && _pane != null)
                      _Pane(
                        spec: _pane!,
                        selected: _selected,
                        controller: _paneScroll,
                        iconFor: widget.shell.iconFor,
                        colourIcons: widget.shell.settings.colourIcons,
                        onTap: (i) {
                          setState(() => _selected = i);
                          _activateRow(i);
                        },
                      ),
                    if (_activeSession == null && _suggestions.isNotEmpty)
                      _Suggestions(
                        items: _suggestions,
                        selected: _suggestionIndex,
                        onTap: (s) {
                          _controller.value = TextEditingValue(
                            text: s.replacement,
                            selection: TextSelection.collapsed(
                              offset: s.replacement.length,
                            ),
                          );
                          _changed(s.replacement);
                          _focus.requestFocus();
                        },
                      ),
                    if (_activeSession == null &&
                        _musicVisible &&
                        _musicState != null &&
                        widget.platform != null)
                      RepaintBoundary(
                        child: NowPlayingPane(
                          state: _musicState!,
                          resumed:
                              _launcherResumed &&
                              !_editMode &&
                              !_settingsSheetOpen,
                          clock: widget.clock,
                          onControl: (action) =>
                              widget.platform!.controlMusic(action),
                          onSeek: (positionMs) => widget.platform!.controlMusic(
                            'seek',
                            positionMs: positionMs,
                          ),
                        ),
                      ),
                    if (_activeSession == null)
                      _Prompt(
                        dir: widget.shell.promptDir,
                        controller: _controller,
                        focus: _focus,
                        autofocus: _promptAutofocus,
                        onChanged: _changed,
                        onSubmitted: (_) => _submit(),
                        voicePhase: _agent.voicePhase,
                        agentBusy: _agent.busy,
                        onVoice: widget.platform == null
                            ? null
                            : () => _agent.setVoice(!_agent.voiceOn),
                        onStop: () => _agent.handle(
                          const AgentRequest(AgentRequestKind.stop),
                        ),
                      ),
                    // The key bar belongs to typing: it comes up with the phone
                    // keyboard and goes away with it.
                    _KeyBarReveal(
                      visible: keyboardOpen,
                      child: _KeyBar(
                        bracket: _bracket,
                        pickerOpen: _pickerOpen,
                        onPickerChanged: (open) =>
                            setState(() => _pickerOpen = open),
                        onKey: _keyAction,
                        ctrlArmed: _modifier != _TerminalModifier.none,
                        onCtrl: _armModifier,
                        onBracket: (pair) {
                          if (_activeSession != null) {
                            _sendTerminalKey(pair);
                          } else if (pair.length == 2) {
                            setState(() => _bracket = pair);
                          } else {
                            _insert(pair);
                          }
                        },
                      ),
                    ),
                    if (!keyboardOpen && widget.platform != null)
                      _UsageBar(
                        platform: widget.platform!,
                        active: !_editMode && !_settingsSheetOpen,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _cycleWallpaper(String command) {
    unawaited(widget.shell.run(command));
  }
}

extension on List<LogLine> {
  Iterable<LogLine> takeLast(int n) => length <= n ? this : skip(length - n);
}

enum _TerminalModifier { none, ctrl, ctrlShift }

class _TerminalSession {
  _TerminalSession({
    required this.home,
    required this.ptyFactory,
    required TerminalPtySpec? spec,
    required this.onInput,
    required this.onChanged,
    required this.onExited,
    this.onOpen,
    this.onOutputChanged,
    this.onRecordRequest,
    String? initialText,
    this.cwd,
  }) : terminal = Terminal(
         maxLines: 10000,
         mouseHandler: const LauncherMouseHandler(),
       ),
       focus = FocusNode(debugLabel: 'terminal session') {
    if (initialText != null) terminal.write(initialText);
    terminal.onOutput = (data) => onInput(this, data);
    // The window title programs set (OSC 0/2): Claude Code puts its
    // conversation topic there, fish the running command. The active tab
    // shows it.
    terminal.onTitleChange = (value) {
      final t = tabTitle(value);
      if (t == title) return;
      title = t;
      onChanged();
    };
    // `xdg-open` in the userland prints OSC 7777;open;<target> to ask the
    // launcher to open a link or file (Android won't let the shell do it).
    terminal.onPrivateOSC = (code, args) {
      if (code == '7777' && args.length >= 2 && args.first == 'open') {
        onOpen?.call(this, args.sublist(1).join(';'));
      }
      // fish reports its folder (OSC 7777;cwd;<path>) so a restored tab
      // starts where it was.
      if (code == '7777' && args.length >= 2 && args.first == 'cwd') {
        cwd = args.sublist(1).join(';');
      }
      // `termrec [seconds]` in Arch: record this tab for debugging.
      if (code == '7777' && args.length >= 2 && args.first == 'rec') {
        onRecordRequest?.call(this, int.tryParse(args[1]) ?? 60);
      }
    };
    terminal.onResize = (width, height, pixelWidth, pixelHeight) {
      _record({
        'resize': [width, height],
      });
      // The keyboard slides in over ~20 frames, each a new size. Programs
      // redraw on every size change (Claude Code cleared the whole screen
      // each time, over ssh): tell the shell the final size only.
      _resizeTimer?.cancel();
      _resizeTimer = Timer(resizeSettle, () => _pty?.resize(height, width));
    };
    if (spec != null) start(spec);
  }

  final String home;
  final TerminalPtyFactory ptyFactory;

  /// The program's title for this tab, or null when none was set.
  String? title;
  final void Function(_TerminalSession session, String data) onInput;
  final VoidCallback onChanged;
  final void Function(_TerminalSession session) onExited;
  final void Function(_TerminalSession session, String target)? onOpen;
  final void Function(_TerminalSession session, int seconds)? onRecordRequest;

  /// Swipes in full-screen programs become wheel steps (see FullScreenSwipe).
  late final FullScreenSwipe swipe = FullScreenSwipe(
    terminal: terminal,
    send: write,
  );
  int? _swipePointer;

  void pointerDown(PointerDownEvent e) {
    recordPointer('down', e.position.dy);
    // While text is selected, fingers belong to the handles and the bar.
    if (_swipePointer != null || controller.selection != null) return;
    _swipePointer = e.pointer;
    swipe.down(e.localPosition.dy);
  }

  void pointerMove(PointerMoveEvent e, Size box) {
    recordPointer('move', e.position.dy);
    if (e.pointer != _swipePointer ||
        terminal.viewHeight <= 0 ||
        terminal.viewWidth <= 0)
      return;
    final lineHeight = box.height / terminal.viewHeight;
    final col = (e.localPosition.dx / (box.width / terminal.viewWidth))
        .floor()
        .clamp(0, terminal.viewWidth - 1);
    final row = (e.localPosition.dy / lineHeight).floor().clamp(
      0,
      terminal.viewHeight - 1,
    );
    swipe.move(e.localPosition.dy, lineHeight, col, row);
  }

  void pointerUp(PointerEvent e) {
    if (e is PointerUpEvent) recordPointer('up', e.position.dy);
    if (e.pointer != _swipePointer) return;
    _swipePointer = null;
    swipe.up();
  }

  /// How long the size must stay put before the shell is told: longer than
  /// the key bar's own slide (motionBase, 200 ms), which follows the keyboard.
  static const resizeSettle = Duration(milliseconds: 260);
  Timer? _resizeTimer;

  /// The view's scroll position (also what the recorder logs).
  final ScrollController scroll = ScrollController();

  File? _recording;
  Timer? _recordingTimer;
  final _recordBuffer = StringBuffer();
  DateTime? _recordingUntil;
  final _recordingClock = Stopwatch();
  int _lastPointerLog = -1000;

  /// Records what this tab receives (output, resizes) and what the finger and
  /// the view do (pointer, scroll position) as JSON lines, to replay a
  /// problem seen only on a phone.
  void startRecording(File file, Duration length) {
    stopRecording();
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('');
    _recording = file;
    _recordingUntil = DateTime.now().add(length);
    _recordingClock
      ..reset()
      ..start();
    _record({
      'start': {
        'cols': terminal.viewWidth,
        'rows': terminal.viewHeight,
        'altBuffer': terminal.isUsingAltBuffer,
      },
    });
    scroll.addListener(_recordScroll);
    _recordingTimer = Timer(length, stopRecording);
  }

  void stopRecording() {
    if (_recording == null) return;
    scroll.removeListener(_recordScroll);
    _recordingTimer?.cancel();
    _flushRecording();
    final path = _recording!.path;
    _recording = null;
    writeDisplay('\r\n[recording saved: $path]\r\n');
  }

  void _recordScroll() {
    if (!scroll.hasClients) return;
    _record({
      'scroll': scroll.position.pixels.round(),
      'max': scroll.position.maxScrollExtent.round(),
    });
  }

  void recordPointer(String kind, double y) {
    if (_recording == null) return;
    final ms = _recordingClock.elapsedMilliseconds;
    if (kind == 'move' && ms - _lastPointerLog < 50) return;
    _lastPointerLog = ms;
    _record({'ptr': kind, 'y': y.round(), 'alt': terminal.isUsingAltBuffer});
  }

  void _record(Map<String, Object?> event) {
    if (_recording == null) return;
    if (DateTime.now().isAfter(_recordingUntil!)) {
      stopRecording();
      return;
    }
    _recordBuffer.writeln(
      jsonEncode({'t': _recordingClock.elapsedMilliseconds, ...event}),
    );
    if (_recordBuffer.length > 64 * 1024) _flushRecording();
  }

  /// Written in chunks, synchronously: a recording is small, and a killed
  /// app then loses at most the last chunk.
  void _flushRecording() {
    final file = _recording;
    if (file == null || _recordBuffer.isEmpty) return;
    try {
      file.writeAsStringSync(_recordBuffer.toString(), mode: FileMode.append);
    } catch (_) {}
    _recordBuffer.clear();
  }

  final VoidCallback? onOutputChanged;

  /// The shell's folder, as last reported.
  String? cwd;
  final Terminal terminal;
  final FocusNode focus;

  /// Selection (long-press / drag in the view), for CTRL+SHIFT+C.
  final TerminalController controller = TerminalController();

  /// The view, for cell positions (selection handles).
  final viewKey = GlobalKey<TerminalViewState>();
  TerminalPty? _pty;
  StreamSubscription<String>? _output;
  bool exited = false;
  bool _closed = false;

  bool get closed => _closed;

  void start(TerminalPtySpec spec) {
    if (_closed) return;
    final pty = ptyFactory(
      home: home,
      rows: terminal.viewHeight,
      columns: terminal.viewWidth,
      spec: spec,
    );
    _pty = pty;
    exited = false;
    _output = pty.output
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((text) {
          _record({'out': text});
          terminal.write(text);
          onOutputChanged?.call();
        });
    pty.exitCode.then((code) {
      if (_closed || !identical(_pty, pty)) return;
      _pty = null;
      exited = true;
      onExited(this);
    });
  }

  void restart() {
    if (_closed || !exited) return;
    terminal.write('\r\n');
    start(androidShellSpec(home));
  }

  void writeDisplay(String data) {
    if (_closed) return;
    terminal.write(data);
  }

  /// The link at a tapped cell of the current screen, if any.
  String? linkAt(CellOffset cell) {
    final buffer = terminal.buffer;
    final lines = buffer.lines;
    if (cell.y < 0 || cell.y >= lines.length) return null;
    // Only the rows around the tap: a link never spans more than a few.
    final from = math.max(0, cell.y - 8);
    final to = math.min(lines.length - 1, cell.y + 8);
    final rows = <String>[];
    final wrapped = <bool>[];
    for (var y = from; y <= to; y++) {
      final line = lines[y];
      final b = StringBuffer();
      for (var x = 0; x < line.length; x++) {
        final cp = line.getCodePoint(x);
        b.writeCharCode(cp == 0 ? 0x20 : cp);
      }
      rows.add(b.toString());
      wrapped.add(line.isWrapped);
    }
    wrapped[0] = false;
    return links.linkAt(rows, wrapped, cell.y - from, cell.x);
  }

  /// The end of the normal screen's text (not a full-screen app's) to save.
  String scrollbackText() {
    final buffer = terminal.mainBuffer;
    final from = math.max(0, buffer.height - TerminalStore.maxLines - 1);
    return TerminalStore.trimScrollback(
      buffer.getText(
        BufferRangeLine(
          CellOffset(0, from),
          CellOffset(buffer.viewWidth - 1, buffer.height - 1),
        ),
      ),
    );
  }

  void write(String data) => writeBytes(terminalBytes(data));

  void writeBytes(Uint8List data) {
    if (_closed) return;
    // Recorded too: what the launcher sends (keys, wheel reports, replies).
    _record({'in': utf8.decode(data, allowMalformed: true)});
    _pty?.write(data);
  }

  void dispose() {
    _resizeTimer?.cancel();
    stopRecording();
    scroll.dispose();
    _closed = true;
    _output?.cancel();
    _pty?.kill();
    _pty = null;
    focus.dispose();
  }
}

class _TabStrip extends StatelessWidget {
  const _TabStrip({
    required this.terminalCount,
    required this.active,
    required this.onLauncher,
    required this.onTerminal,
    required this.onAdd,
    required this.onClose,
    this.activeTitle,
  });
  final int terminalCount;
  final int? active;

  /// The active terminal's title, shown after its number.
  final String? activeTitle;
  final VoidCallback onLauncher;
  final ValueChanged<int> onTerminal;
  final VoidCallback onAdd;
  final ValueChanged<int> onClose;
  static const double height = 42;

  @override
  Widget build(BuildContext context) => SizedBox(
    key: const ValueKey('terminal-tabs'),
    height: height,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: context.ui.space1),
      children: [
        _TabCap(label: '~', active: active == null, onTap: onLauncher),
        for (var i = 0; i < terminalCount; i++)
          _TabCap(
            label: '${i + 1}',
            title: active == i ? activeTitle : null,
            active: active == i,
            onTap: () => onTerminal(i),
            onLongPress: () => onClose(i),
          ),
        _TabCap(
          label: '+',
          active: false,
          onTap: terminalCount < 8 ? onAdd : null,
        ),
      ],
    ),
  );
}

class _TabCap extends StatelessWidget {
  const _TabCap({
    required this.label,
    required this.active,
    required this.onTap,
    this.onLongPress,
    this.title,
  });
  final String label;
  final String? title;
  final bool active;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  static const maxTitledWidth = 180.0;

  @override
  Widget build(BuildContext context) {
    // Not under "remove animations": AnimatedSize can't take a zero duration.
    if (!context.uiAnimate) return _content(context, active ? 1 : 0);
    // The highlight fades from the old tab to the new one over the same time
    // as the widths change, so it reads as moving across, not jumping.
    return TweenAnimationBuilder<double>(
      tween: Tween(end: active ? 1 : 0),
      duration: context.ui.motionSlow,
      curve: Curves.easeInOutCubic,
      builder: (context, on, _) => AnimatedSize(
        duration: context.ui.motionSlow,
        curve: Curves.easeInOutCubic,
        alignment: Alignment.centerLeft,
        child: _content(context, on),
      ),
    );
  }

  /// [on] is how highlighted the tab is, 0 (not active) to 1 (active).
  Widget _content(BuildContext context, double on) {
    final t = title;
    if (t == null || t.isEmpty)
      return _cap(context, 44, on, Text(label, style: _style(context, on)));
    return _cap(
      context,
      null,
      on,
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          '$label $t',
          key: const ValueKey('tab-title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          softWrap: false,
          style: _style(context, on),
        ),
      ),
    );
  }

  TextStyle _style(BuildContext context, double on) =>
      context.uiText.code.copyWith(
        color: Color.lerp(context.ui.text, context.ui.primaryContrast, on),
      );

  Widget _cap(BuildContext context, double? width, double on, Widget text) =>
      ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: 44,
          maxWidth: width ?? maxTitledWidth,
        ),
        child: UiInteractive(
          padTouchTarget: false,
          onTap: onTap,
          onLongPress: onLongPress,
          semanticLabel: 'terminal tab $label',
          builder: (_, state) => Padding(
            padding: const EdgeInsets.all(3),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color.lerp(
                  state.pressed
                      ? Color.lerp(
                          context.ui.surface,
                          const Color(0xffffffff),
                          .18,
                        )
                      : context.ui.surface,
                  context.ui.primary,
                  on,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(widthFactor: width == null ? 1 : null, child: text),
            ),
          ),
        ),
      );
}

/// Phones select text with handles: long press picks a word, then the two
/// handles move its ends, and a bar above offers copy, paste and select all.
/// xterm draws the selection; this only adds the handles and the bar.
class _SelectionOverlay extends StatefulWidget {
  const _SelectionOverlay({
    required this.session,
    required this.accent,
    this.onPaste,
  });
  final _TerminalSession session;
  final Color accent;
  final VoidCallback? onPaste;

  static const handleSize = 22.0;

  @override
  State<_SelectionOverlay> createState() => _SelectionOverlayState();
}

class _SelectionOverlayState extends State<_SelectionOverlay> {
  TerminalController get _controller => widget.session.controller;
  Terminal get _terminal => widget.session.terminal;

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    widget.session.scroll.addListener(_changed);
    _terminal.addListener(_changed);
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    widget.session.scroll.removeListener(_changed);
    _terminal.removeListener(_changed);
    super.dispose();
  }

  BufferRange? get _range => _controller.selection?.normalized;

  /// [cell]'s top-left in this overlay's coordinates, or null before layout.
  Offset? _point(CellOffset cell) {
    final view = widget.session.viewKey.currentState;
    final me = context.findRenderObject() as RenderBox?;
    if (view == null || me == null || !me.hasSize) return null;
    final rt = view.renderTerminal;
    return me.globalToLocal(rt.localToGlobal(rt.getOffset(cell)));
  }

  double get _lineHeight =>
      widget.session.viewKey.currentState?.renderTerminal.lineHeight ?? 16;

  /// The cell a handle finger points at: the line above the handle.
  CellOffset? _cellAt(Offset global) {
    final view = widget.session.viewKey.currentState;
    if (view == null) return null;
    final rt = view.renderTerminal;
    return rt.getCellOffset(
      rt.globalToLocal(
        global -
            Offset(0, _lineHeight * .5 + _SelectionOverlay.handleSize * .5),
      ),
    );
  }

  void _moveEnd(bool start, Offset global) {
    final range = _range;
    final cell = _cellAt(global);
    if (range == null || cell == null) return;
    final buffer = _terminal.buffer;
    // The end is exclusive: the cell under the finger is included.
    final moved = start
        ? cell
        : CellOffset(math.min(cell.x + 1, _terminal.viewWidth), cell.y);
    final fixed = start ? range.end : range.begin;
    _controller.setSelection(
      buffer.createAnchorFromOffset(fixed),
      buffer.createAnchorFromOffset(moved),
    );
  }

  void _copy() {
    final range = _range;
    if (range == null) return;
    unawaited(
      Clipboard.setData(ClipboardData(text: _terminal.buffer.getText(range))),
    );
    _controller.clearSelection();
  }

  void _selectAll() {
    final buffer = _terminal.buffer;
    _controller.setSelection(
      buffer.createAnchorFromOffset(const CellOffset(0, 0)),
      buffer.createAnchorFromOffset(
        CellOffset(_terminal.viewWidth, buffer.height - 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final range = _range;
    if (range == null) return const SizedBox.shrink();
    // Positions come from the last layout; ask for one more frame the first time.
    final begin = _point(range.begin);
    final end = _point(range.end);
    if (begin == null || end == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
      return const SizedBox.shrink();
    }
    const size = _SelectionOverlay.handleSize;
    final line = _lineHeight;
    return LayoutBuilder(
      builder: (context, box) {
        // The bar sits above the selection, or below it when that's off the top.
        final barTop = begin.dy - 40 >= 0
            ? begin.dy - 40
            : math.min(end.dy + line + size + 4, box.maxHeight - 36);
        return Stack(
          children: [
            _handle(
              'selection-start',
              Offset(begin.dx, begin.dy + line),
              start: true,
            ),
            _handle(
              'selection-end',
              Offset(end.dx, end.dy + line),
              start: false,
            ),
            Positioned(
              key: const ValueKey('selection-bar'),
              top: barTop.clamp(0, math.max(0, box.maxHeight - 36)).toDouble(),
              left: 0,
              right: 0,
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _barButton('copy', _copy),
                    if (widget.onPaste != null)
                      _barButton('paste', () {
                        _controller.clearSelection();
                        widget.onPaste!();
                      }),
                    _barButton('all', _selectAll),
                    _barButton(
                      '×',
                      _controller.clearSelection,
                      semantic: 'clear selection',
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// A round handle hanging under the selection's [start] or end; drag moves that end.
  Widget _handle(String key, Offset at, {required bool start}) {
    const size = _SelectionOverlay.handleSize;
    // A bigger invisible touch area around the dot.
    const touch = 44.0;
    return Positioned(
      key: ValueKey(key),
      left: at.dx - touch / 2,
      top: at.dy - (touch - size) / 2,
      width: touch,
      height: touch,
      // Takes the finger as it lands, so the tab swipe and scrolling never
      // get a handle drag.
      // (the eager recognizer wins the gesture arena at once; the raw
      // pointer events then move the end).
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          EagerGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                EagerGestureRecognizer.new,
                (_) {},
              ),
        },
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerMove: (e) => _moveEnd(start, e.position),
          child: Center(
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: widget.accent,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _barButton(String label, VoidCallback onTap, {String? semantic}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: SizedBox(
          height: 32,
          child: UiInteractive(
            key: ValueKey('selection-$label'),
            onTap: onTap,
            semanticLabel: semantic ?? label,
            builder: (_, state) => DecoratedBox(
              decoration: BoxDecoration(
                color: state.pressed
                    ? Color.lerp(keyCapColour, const Color(0xffffffff), .18)
                    : const Color(0xF22C2C2E),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(
                  child: Text(
                    label,
                    style: context.uiText.code.copyWith(color: context.ui.text),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// A program's title cut down for a tab: no control characters, no
/// spinner or status glyphs in front (Claude Code's "✳ "), single spaces.
String? tabTitle(String raw) {
  var t = raw
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  // Leading symbols that aren't letters or digits (spinners, stars, dots).
  t = t.replaceFirst(RegExp(r'^[^\p{L}\p{N}~/(\[]+', unicode: true), '').trim();
  return t.isEmpty ? null : t;
}

class _TerminalArea extends StatelessWidget {
  const _TerminalArea({
    required this.now,
    required this.weekStart,
    required this.banner,
    required this.glitch,
    required this.clock24,
    required this.clock,
    required this.sessions,
    required this.active,
    required this.accent,
    required this.tabs,
    this.flights,
    this.onClose,
    this.onPaste,
    this.onLink,
  });
  final _FlightRegistry? flights;

  /// The × at the top right: closes this tab and ends its shell.
  final VoidCallback? onClose;

  /// The selection bar's paste.
  final Future<void> Function(_TerminalSession session)? onPaste;

  /// A tapped link in a tab (opened in the phone's browser).
  final Future<void> Function(_TerminalSession session, String url)? onLink;

  /// The tab row, shown under the folded header.
  final Widget tabs;
  final DateTime now;
  final WeekStart weekStart;
  final String banner;
  final bool glitch;
  final bool clock24;
  final DateTime Function() clock;
  final List<_TerminalSession> sessions;
  final int active;
  final Color accent;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      // A small centred header: the time above a smaller banner. Static (no
      // glitch, minute clock from the shell), so a terminal tab stays light.
      // The × to close the tab sits at its top right.
      Stack(
        children: [
          Padding(
            key: const ValueKey('terminal-header'),
            padding: EdgeInsets.only(top: context.ui.space1),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _FlightAnchor.wrap(
                  flights,
                  'terminal/time',
                  Text(
                    clockText(now, clock24),
                    key: const ValueKey('terminal-header-time'),
                    style: context.uiText.code.copyWith(
                      fontSize: 22,
                      color: context.ui.text,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Center(
                  child: FractionallySizedBox(
                    widthFactor: 0.5,
                    child: _FlightAnchor.wrap(
                      flights,
                      'terminal/banner',
                      _AsciiBanner(text: banner, glitch: false, active: false),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (onClose != null)
            Positioned(
              top: 4,
              right: 4,
              child: _HeaderButton(
                key: const ValueKey('terminal-close'),
                label: '×',
                semanticLabel: 'close this terminal',
                onTap: onClose!,
              ),
            ),
        ],
      ),
      _FlightAnchor.wrap(flights, 'terminal/tabs', tabs),
      Expanded(
        // TerminalView paints rows partly scrolled out of view above its top
        // edge; the clip keeps that text off the tab row.
        child: ClipRect(
          key: const ValueKey('terminal-clip'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (var i = 0; i < sessions.length; i++)
                Offstage(
                  offstage: i != active,
                  child: LayoutBuilder(
                    builder: (context, box) => Listener(
                      // Raw touches: full-screen swipes (wheel/arrows) and the
                      // recorder (termrec).
                      onPointerDown: sessions[i].pointerDown,
                      onPointerMove: (e) =>
                          sessions[i].pointerMove(e, box.biggest),
                      onPointerUp: sessions[i].pointerUp,
                      onPointerCancel: sessions[i].pointerUp,
                      child: Stack(
                        key: ValueKey('terminal-view-$i'),
                        fit: StackFit.expand,
                        children: [
                          TerminalView(
                            sessions[i].terminal,
                            key: sessions[i].viewKey,
                            // A tap clears a selection (the handles stay otherwise).
                            onTapUp: (_, _) =>
                                sessions[i].controller.clearSelection(),
                            // A tap on a link opens it in the phone's browser.
                            onTapCell: (cell) {
                              final link = onLink == null
                                  ? null
                                  : sessions[i].linkAt(cell);
                              if (link == null) return false;
                              onLink!(sessions[i], link);
                              return true;
                            },
                            scrollController: sessions[i].scroll,
                            controller: sessions[i].controller,
                            focusNode: sessions[i].focus,
                            // Focus is asked for by whoever switches to the tab (tap,
                            // +, or a swipe with the keyboard up), never by the view
                            // itself: rebuilt after a swipe it would pop the keyboard.
                            autofocus: false,
                            alwaysShowCursor: true,
                            // Like Termux: a "visible password" field makes phone
                            // keyboards send each character straight away. As an email
                            // field (xterm's default) Samsung's keyboard held each word
                            // as a draft drawn ahead of the cursor until space.
                            keyboardType: TextInputType.visiblePassword,
                            // Full-screen swipes are FullScreenSwipe's (no duplicates).
                            simulateScroll: false,
                            backgroundOpacity: 0,
                            cursorType: TerminalCursorType.block,
                            textStyle: TerminalStyle.fromTextStyle(
                              context.uiText.code.copyWith(
                                fontSize: 14,
                                height: 1.15,
                              ),
                            ),
                            theme: _terminalTheme(context, accent),
                          ),
                          _SelectionOverlay(
                            session: sessions[i],
                            accent: accent,
                            onPaste: onPaste == null
                                ? null
                                : () => onPaste!(sessions[i]),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  static TerminalTheme _terminalTheme(BuildContext context, Color accent) {
    final base = TerminalThemes.defaultTheme;
    final text = context.ui.text;
    return TerminalTheme(
      cursor: accent,
      selection: accent.withAlpha(110),
      foreground: text,
      background: const Color(0x00000000),
      black: base.black,
      red: base.red,
      green: accent,
      yellow: base.yellow,
      blue: base.blue,
      magenta: base.magenta,
      cyan: base.cyan,
      white: text,
      brightBlack: base.brightBlack,
      brightRed: base.brightRed,
      brightGreen: accent,
      brightYellow: base.brightYellow,
      brightBlue: base.brightBlue,
      brightMagenta: base.brightMagenta,
      brightCyan: base.brightCyan,
      brightWhite: text,
      searchHitBackground: base.searchHitBackground,
      searchHitBackgroundCurrent: base.searchHitBackgroundCurrent,
      searchHitForeground: base.searchHitForeground,
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.now,
    required this.weekStart,
    required this.banner,
    required this.collapsed,
    required this.glitch,
    this.active = true,
    this.clock24 = true,
    this.clock = DateTime.now,
    this.instantCollapse = false,
    this.showWallpaperNavigation = false,
    this.onWallpaperPrevious,
    this.onWallpaperNext,
    this.flights,
    this.quickApps = const [],
    this.onClock,
    this.onCalendar,
  });
  final _FlightRegistry? flights;

  /// Buttons left of the banner (the two quick apps).
  final List<Widget> quickApps;
  final VoidCallback? onClock;
  final VoidCallback? onCalendar;
  final bool clock24;
  final DateTime Function() clock;
  final DateTime now;
  final WeekStart weekStart;
  final String banner;
  final bool collapsed;
  final bool glitch;
  final bool active;
  final bool instantCollapse;
  final bool showWallpaperNavigation;
  final VoidCallback? onWallpaperPrevious;
  final VoidCallback? onWallpaperNext;
  @override
  Widget build(BuildContext context) {
    final date =
        '${_weekday(now.weekday)} ${now.day.toString().padLeft(2, '0')} ${_month(now.month)}';
    final content = KeyedSubtree(
      key: ValueKey(collapsed ? 'header-collapsed' : 'header-expanded'),
      child: _content(context, date),
    );
    // Under "remove animations" switch directly: AnimatedSize with a zero
    // duration asserts (it re-dirties itself during layout).
    if (!context.uiAnimate || instantCollapse) {
      return UnconstrainedBox(
        constrainedAxis: Axis.horizontal,
        alignment: Alignment.topCenter,
        clipBehavior: Clip.hardEdge,
        child: content,
      );
    }
    final duration = context.ui.motionSlow * 1.5;
    // The header folds into one line as the keyboard opens and unfolds as it
    // closes: size and fade together, slowly, so the glass panes never jump.
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: UnconstrainedBox(
          constrainedAxis: Axis.horizontal,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.hardEdge,
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.topCenter,
              children: [...previous, ?current],
            ),
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, String date) {
    if (collapsed) {
      return SizedBox(
        height: 28,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: context.ui.space2),
            child: Text(
              '$banner  $date  ${clockText(now, clock24)}',
              style: context.uiText.code.copyWith(color: context.ui.text),
            ),
          ),
        ),
      );
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _HeaderPane(
                key: const ValueKey('calendar-pane'),
                title: '[0] ${_month(now.month)} ${now.year}',
                onTap: onCalendar,
                child: _Calendar(now: now, weekStart: weekStart),
              ),
            ),
            Expanded(
              child: _HeaderPane(
                key: const ValueKey('clock-pane'),
                title: '[1] clock',
                onTap: onClock,
                // The time fills the pane's width, centred with the day below.
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: _FlightAnchor.wrap(
                          flights,
                          'launcher/time',
                          _LiveClock(
                            clock: clock,
                            clock24: clock24,
                            active: active,
                          ),
                        ),
                      ),
                      SizedBox(height: context.ui.space2),
                      Text(
                        _weekday(now.weekday),
                        style: context.uiText.code.copyWith(
                          color: context.ui.primary,
                        ),
                      ),
                      Text(
                        '${now.day} ${_month(now.month)} ${now.year}',
                        style: context.uiText.caption,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        // A smaller banner, centred between the quick apps and the wallpaper
        // buttons (when there are any); tabs sit right under it.
        LayoutBuilder(
          builder: (context, box) {
            final bannerWidth = box.maxWidth * 0.72;
            return Row(
              key: const ValueKey('banner-row'),
              children: [
                if (quickApps.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < quickApps.length; i++) ...[
                          if (i > 0) const SizedBox(height: 2),
                          quickApps[i],
                        ],
                      ],
                    ),
                  ),
                Expanded(
                  child: Center(
                    child: LayoutBuilder(
                      builder: (context, free) => SizedBox(
                        width: math.min(bannerWidth, free.maxWidth),
                        child: _FlightAnchor.wrap(
                          flights,
                          'launcher/banner',
                          _AsciiBanner(
                            text: banner,
                            glitch: glitch,
                            active: active,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (showWallpaperNavigation)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Column(
                      key: const ValueKey('wallpaper-buttons'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _HeaderButton(
                          key: const ValueKey('wallpaper-previous'),
                          label: '▲',
                          semanticLabel: 'previous wallpaper',
                          onTap: onWallpaperPrevious!,
                        ),
                        const SizedBox(height: 2),
                        _HeaderButton(
                          key: const ValueKey('wallpaper-next'),
                          label: '▼',
                          semanticLabel: 'next wallpaper',
                          onTap: onWallpaperNext!,
                        ),
                      ],
                    ),
                  )
                else if (quickApps.isNotEmpty)
                  // As wide as the quick apps, so the banner stays centred.
                  const SizedBox(width: 44),
              ],
            );
          },
        ),
      ],
    );
  }

  static String _month(int m) => const [
    '',
    'jan',
    'feb',
    'mar',
    'apr',
    'may',
    'jun',
    'jul',
    'aug',
    'sep',
    'oct',
    'nov',
    'dec',
  ][m];
  static String _weekday(int d) =>
      const ['', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'][d];
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.onTap,
  });
  final String label;
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 40,
    height: 32,
    child: UiInteractive(
      onTap: onTap,
      semanticLabel: semanticLabel,
      builder: (_, state) => DecoratedBox(
        decoration: BoxDecoration(
          color: state.pressed
              ? Color.lerp(keyCapColour, const Color(0xffffffff), .18)
              : keyCapColour,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Text(
            label,
            style: context.uiText.code.copyWith(color: context.ui.text),
          ),
        ),
      ),
    ),
  );
}

/// A quick app left of the banner: its icon (the phone's default camera or
/// assistant resolved to its app). Tap opens it; long press changes it.
class _QuickAppButton extends StatefulWidget {
  const _QuickAppButton({
    super.key,
    required this.value,
    required this.platform,
    required this.iconFor,
    required this.onTap,
    required this.onLongPress,
  });
  final String value;
  final PlatformServices? platform;
  final Future<List<int>?> Function(String package) iconFor;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_QuickAppButton> createState() => _QuickAppButtonState();
}

class _QuickAppButtonState extends State<_QuickAppButton> {
  MemoryImage? _icon;

  @override
  void initState() {
    super.initState();
    _loadIcon();
  }

  @override
  void didUpdateWidget(_QuickAppButton old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) {
      _icon = null;
      _loadIcon();
    }
  }

  Future<void> _loadIcon() async {
    final value = widget.value;
    try {
      final package = value.startsWith('@')
          ? await widget.platform?.defaultAppFor(value.substring(1))
          : value;
      if (package == null) return;
      final bytes = await widget.iconFor(package);
      if (!mounted || bytes == null || widget.value != value) return;
      setState(() => _icon = MemoryImage(Uint8List.fromList(bytes)));
    } catch (_) {
      // No icon: the button shows its letter.
    }
  }

  String get _name => switch (widget.value) {
    '@camera' => 'camera',
    '@assistant' => 'assistant',
    final v => v,
  };

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 40,
    height: 32,
    child: UiInteractive(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      semanticLabel: _name,
      builder: (_, state) => DecoratedBox(
        decoration: BoxDecoration(
          color: state.pressed
              ? Color.lerp(keyCapColour, const Color(0xffffffff), .18)
              : keyCapColour,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: _icon != null
              ? Image(
                  image: _icon!,
                  width: 22,
                  height: 22,
                  gaplessPlayback: true,
                )
              : Text(switch (widget.value) {
                  '@camera' => '◉',
                  '@assistant' => '✦',
                  final v => v.split('.').last.characters.first.toUpperCase(),
                }, style: context.uiText.code.copyWith(color: context.ui.text)),
        ),
      ),
    ),
  );
}

class _HeaderPane extends StatelessWidget {
  const _HeaderPane({
    super.key,
    required this.title,
    required this.child,
    this.onTap,
  });
  final String title;
  final Widget child;

  /// Opens the app behind the pane (the phone's calendar or clock).
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext c) => onTap == null
      ? _pane(c)
      : GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: _pane(c),
        );

  Widget _pane(BuildContext c) => Padding(
    padding: EdgeInsets.all(c.ui.space1),
    child: SizedBox(
      height: 224,
      // The calendar and clock let more wallpaper through than the panes
      // by the keyboard.
      child: UiTheme(
        data: UiThemeData(
          name: UiTheme.of(c).name,
          tokens: c.ui.copyWith(
            surface: headerPaneColour,
            surfaceRaised: headerPaneColour,
          ),
          config: UiTheme.of(c).config,
        ),
        child: UiCard(
          padding: UiSize.sm,
          glass: false,
          child: SizedBox(
            height: 196,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: c.uiText.caption),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _Calendar extends StatelessWidget {
  const _Calendar({required this.now, required this.weekStart});
  final DateTime now;
  final WeekStart weekStart;
  @override
  Widget build(BuildContext c) {
    final first = DateTime(now.year, now.month, 1);
    final start = switch (weekStart) {
      WeekStart.monday => 1,
      WeekStart.saturday => 6,
      WeekStart.sunday => 7,
    };
    final offset = (first.weekday - start + 7) % 7;
    final cells = List.generate(42, (i) {
      final day = i - offset + 1;
      return day > 0 && day <= DateTime(now.year, now.month + 1, 0).day
          ? day
          : null;
    });
    final names = <String>['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
    final ordered = [...names.skip(start - 1), ...names.take(start - 1)];
    return Column(
      children: [
        Row(
          children: [
            for (final name in ordered)
              Expanded(
                child: Center(child: Text(name[0], style: c.uiText.caption)),
              ),
          ],
        ),
        Expanded(
          child: Column(
            children: [
              for (var week = 0; week < 6; week++)
                Expanded(
                  child: Row(
                    children: [
                      for (var day = 0; day < 7; day++)
                        Expanded(
                          child: _CalendarCell(
                            day: cells[week * 7 + day],
                            today: now.day,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CalendarCell extends StatelessWidget {
  const _CalendarCell({required this.day, required this.today});
  final int? day;
  final int today;
  @override
  Widget build(BuildContext c) => Center(
    child: day == today
        ? DecoratedBox(
            decoration: BoxDecoration(color: c.ui.primary),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: c.ui.space1,
                vertical: c.ui.space1 / 2,
              ),
              child: Text(
                '$day',
                style: c.uiText.caption.copyWith(color: c.ui.primaryContrast),
              ),
            ),
          )
        : Text(day?.toString() ?? '', style: c.uiText.caption),
  );
}

class _AsciiBanner extends StatefulWidget {
  const _AsciiBanner({
    required this.text,
    required this.glitch,
    this.active = true,
  });
  final String text;
  final bool glitch;
  final bool active;

  @override
  State<_AsciiBanner> createState() => _AsciiBannerState();
}

class _AsciiBannerState extends State<_AsciiBanner>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _jitter = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (!widget.glitch || !widget.active) return;
    _timer = Timer.periodic(const Duration(milliseconds: 2600), (_) {
      if (!mounted || !context.uiAnimate) return;
      setState(() => _jitter = true);
      Timer(const Duration(milliseconds: 250), () {
        if (mounted) setState(() => _jitter = false);
      });
    });
  }

  @override
  void didUpdateWidget(covariant _AsciiBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.glitch != widget.glitch ||
        oldWidget.active != widget.active) {
      _schedule();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _timer?.cancel();
    } else if (state == AppLifecycleState.resumed) {
      _schedule();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final rows = bannerBitmap(widget.text);
    return LayoutBuilder(
      builder: (_, constraints) {
        // Square cells (a cell is two terminal characters wide). The width of the
        // two panes is the limit; banners shorter than seven letters keep the
        // seven-letter cell size and are centred instead of growing taller.
        final columns = rows.first.length;
        final cell =
            constraints.maxWidth / math.max(columns, bannerColumnsFor(7));
        return SizedBox(
          width: constraints.maxWidth,
          height: cell * 5 + c.ui.space2 * 2,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: c.ui.space2),
            // Its own layer: the glitch redraws repaint only the banner.
            child: RepaintBoundary(
              child: CustomPaint(
                painter: AsciiBannerPainter(
                  rows: rows,
                  cell: cell,
                  color: c.ui.primary,
                  jitter: _jitter,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The banner alone, for tests.
@visibleForTesting
class TerminalBannerForTest extends StatelessWidget {
  const TerminalBannerForTest({super.key, required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => _AsciiBanner(text: text, glitch: false);
}

/// Draws an app icon in one colour while keeping its shape: each pixel's
/// brightness becomes its opacity. A plain srcIn tint would turn the round,
/// fully opaque launcher icons into solid discs.
ColorFilter monochromeIconFilter(Color tint) {
  final r = tint.r * 255, g = tint.g * 255, b = tint.b * 255;
  return ColorFilter.matrix(<double>[
    0, 0, 0, 0, r, //
    0, 0, 0, 0, g, //
    0, 0, 0, 0, b, //
    0.2126, 0.7152, 0.0722, 0, 0,
  ]);
}

/// "14:05" with the 24-hour clock, "2:05 pm" with `clock 12h`; with
/// [seconds], "14:05:09" / "2:05:09 pm".
String clockText(DateTime t, bool clock24, {bool seconds = false}) {
  final mm = t.minute.toString().padLeft(2, '0');
  final ss = seconds ? ':${t.second.toString().padLeft(2, '0')}' : '';
  if (clock24) return '${t.hour.toString().padLeft(2, '0')}:$mm$ss';
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:$mm$ss ${t.hour < 12 ? 'am' : 'pm'}';
}

/// The big clock: terminal font with seconds. It ticks once a second on its own (never
/// rebuilding the whole launcher), inside a repaint boundary, and only while the
/// launcher is in front and the header is open (collapsed, it isn't built).
class _LiveClock extends StatefulWidget {
  const _LiveClock({
    required this.clock,
    required this.clock24,
    this.active = true,
  });
  final DateTime Function() clock;
  final bool clock24;
  final bool active;
  @override
  State<_LiveClock> createState() => _LiveClockState();
}

class _LiveClockState extends State<_LiveClock> with WidgetsBindingObserver {
  late DateTime _now = widget.clock();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    _tick?.cancel();
    if (!widget.active) return;
    final now = widget.clock();
    // Wake just after the next second boundary, never more often.
    final wait = Duration(milliseconds: 1000 - now.millisecond + 20);
    _tick = Timer(wait, () {
      if (!mounted) return;
      setState(() => _now = widget.clock());
      _schedule();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      setState(() => _now = widget.clock());
      _schedule();
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void didUpdateWidget(covariant _LiveClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        setState(() => _now = widget.clock());
        _schedule();
      } else {
        _tick?.cancel();
        _tick = null;
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = context.uiText.code.copyWith(
      fontSize: 72,
      height: 1,
      color: context.ui.text,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return RepaintBoundary(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          key: const ValueKey('clock-face'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              clockText(_now, widget.clock24, seconds: true),
              key: const ValueKey('clock-time'),
              style: style,
            ),
          ],
        ),
      ),
    );
  }
}

/// Columns used by [count] letters: three per glyph and one between glyphs.
int bannerColumnsFor(int count) => count <= 0 ? 0 : count * 4 - 1;

/// The banner as rows of '1'/'0' cells, glyphs separated by one empty column.
List<String> bannerBitmap(String text) {
  final letters = text
      .toUpperCase()
      .split('')
      .where((l) => l.trim().isNotEmpty)
      .toList();
  final glyphs = [
    for (final l in letters) _bannerGlyphs[l] ?? _bannerGlyphs['?']!,
  ];
  if (glyphs.isEmpty) return List.filled(5, '');
  return List.generate(5, (row) => glyphs.map((g) => g[row]).join('0'));
}

class AsciiBannerPainter extends CustomPainter {
  AsciiBannerPainter({
    required this.rows,
    required this.cell,
    required this.color,
    required this.jitter,
  });
  final List<String> rows;
  final double cell;
  final Color color;
  final bool jitter;

  void _paint(Canvas canvas, Size size, Color c, double dx) {
    final width = rows.first.length * cell;
    final left = (size.width - width) / 2 + dx;
    final paint = Paint()..color = c;
    for (var y = 0; y < rows.length; y++) {
      for (var x = 0; x < rows[y].length; x++) {
        if (rows[y][x] != '1') continue;
        // Overlap by a hair so neighbouring cells don't show seams.
        canvas.drawRect(
          Rect.fromLTWH(left + x * cell, y * cell, cell + .5, cell + .5),
          paint,
        );
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (rows.first.isEmpty) return;
    if (jitter) {
      _paint(canvas, size, const Color(0xccef476f), -cell * .25);
      _paint(canvas, size, const Color(0xcc55d6e8), cell * .25);
    }
    _paint(canvas, size, color, jitter ? cell * .1 : 0);
  }

  @override
  bool shouldRepaint(AsciiBannerPainter old) =>
      old.rows.join() != rows.join() ||
      old.cell != cell ||
      old.color != color ||
      old.jitter != jitter;
}

const _bannerGlyphs = <String, List<String>>{
  'A': ['010', '101', '111', '101', '101'],
  'B': ['110', '101', '110', '101', '110'],
  'C': ['011', '100', '100', '100', '011'],
  'D': ['110', '101', '101', '101', '110'],
  'E': ['111', '100', '110', '100', '111'],
  'F': ['111', '100', '110', '100', '100'],
  'G': ['011', '100', '101', '101', '011'],
  'H': ['101', '101', '111', '101', '101'],
  'I': ['111', '010', '010', '010', '111'],
  'J': ['001', '001', '001', '101', '010'],
  'K': ['101', '101', '110', '101', '101'],
  'L': ['100', '100', '100', '100', '111'],
  'M': ['101', '111', '111', '101', '101'],
  'N': ['110', '101', '101', '101', '101'],
  'O': ['010', '101', '101', '101', '010'],
  'P': ['110', '101', '110', '100', '100'],
  'Q': ['010', '101', '101', '011', '001'],
  'R': ['110', '101', '110', '101', '101'],
  'S': ['011', '100', '010', '001', '110'],
  'T': ['111', '010', '010', '010', '010'],
  'U': ['101', '101', '101', '101', '010'],
  'V': ['101', '101', '101', '010', '010'],
  'W': ['101', '101', '111', '111', '101'],
  'X': ['101', '101', '010', '101', '101'],
  'Y': ['101', '101', '010', '010', '010'],
  'Z': ['111', '001', '010', '100', '111'],
  '0': ['010', '101', '101', '101', '010'],
  '1': ['010', '110', '010', '010', '111'],
  '2': ['110', '001', '010', '100', '111'],
  '3': ['110', '001', '010', '001', '110'],
  '4': ['101', '101', '111', '001', '001'],
  '5': ['111', '100', '110', '001', '110'],
  '6': ['011', '100', '110', '101', '010'],
  '7': ['111', '001', '010', '010', '010'],
  '8': ['010', '101', '010', '101', '010'],
  '9': ['010', '101', '011', '001', '110'],
  '?': ['110', '001', '010', '000', '010'],
};

/// The banner font is deliberately tiny and deterministic: every glyph is
/// exactly three columns by five rows.
String renderBannerGlyph(String character) =>
    (_bannerGlyphs[character.toUpperCase()] ?? _bannerGlyphs['?']!).join('\n');

/// The output log. Pulling it down past its top (or on an empty log) opens the
/// notification shade, like swiping down on any home screen.
class _Log extends StatefulWidget {
  const _Log({
    required this.lines,
    required this.controller,
    this.onPullDown,
    this.onDoubleTap,
    this.onLongPress,
    this.visit = 0,
  });
  final List<LogLine> lines;
  final ScrollController controller;

  /// Changes each time the home page is shown again (Home, back from another
  /// app): the log goes to its newest line even if it was scrolled up before.
  final int visit;
  final VoidCallback? onPullDown;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onLongPress;
  @override
  State<_Log> createState() => _LogState();
}

class _LogState extends State<_Log> {
  static const _pullDistance = 48.0;
  double _pulled = 0;
  bool _fired = false;

  /// Stay on the newest line: true until the user scrolls up in this visit.
  /// The log is built anew whenever the home page comes back from a terminal
  /// tab; its list used to start at the top then, with the newest lines out
  /// of sight below.
  bool _follow = true;
  bool _userScrolling = false;
  bool _endQueued = false;

  @override
  void initState() {
    super.initState();
    _queueEnd();
  }

  @override
  void didUpdateWidget(covariant _Log old) {
    super.didUpdateWidget(old);
    if (old.visit != widget.visit) {
      _follow = true;
      _queueEnd();
    } else if (_follow && !identical(old.lines, widget.lines)) {
      _queueEnd();
    }
  }

  /// Jumps to the newest line after layout. A lazily built list only knows
  /// its true length once those lines are laid out, so it jumps again until
  /// the end stops moving.
  void _queueEnd([int tries = 4]) {
    if (_endQueued) return;
    _endQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _endQueued = false;
      if (!mounted || !_follow || _userScrolling) return;
      final c = widget.controller;
      if (!c.hasClients) return;
      final p = c.positions.last;
      if (p.pixels < p.maxScrollExtent) {
        p.jumpTo(p.maxScrollExtent);
        if (tries > 1) {
          _queueEnd(tries - 1);
          WidgetsBinding.instance.ensureVisualUpdate();
        }
      }
    });
  }

  bool _onMetrics(ScrollMetricsNotification n) {
    // Viewport or content changed size (keyboard, header, new lines).
    if (_follow && !_userScrolling) _queueEnd();
    return false;
  }

  bool _onScroll(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _userScrolling = true;
    } else if (n is ScrollEndNotification) {
      final atEnd = n.metrics.pixels >= n.metrics.maxScrollExtent - 24;
      // Scrolled up to read: stay there. Back at the end (by hand or after a
      // command scrolled down): follow new lines again.
      if (atEnd) {
        _follow = true;
      } else if (_userScrolling) {
        _follow = false;
      }
      _userScrolling = false;
    }
    if (n is ScrollStartNotification) {
      _pulled = 0;
      _fired = false;
    } else if (n is OverscrollNotification &&
        n.dragDetails != null &&
        n.overscroll < 0 &&
        n.metrics.pixels <= n.metrics.minScrollExtent) {
      _pulled -= n.overscroll;
      if (!_fired && _pulled >= _pullDistance) {
        _fired = true;
        widget.onPullDown?.call();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext c) {
    final lines = widget.lines;
    return GestureDetector(
      key: const ValueKey('home-log'),
      behavior: HitTestBehavior.opaque,
      onDoubleTap: widget.onDoubleTap,
      onLongPress: widget.onLongPress,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: _onMetrics,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: _logList(c, lines),
        ),
      ),
    );
  }

  Widget _logList(BuildContext c, List<LogLine> lines) => UiScrollFade(
    axis: Axis.vertical,
    child: ListView.builder(
      // Draggable even when the log is short or empty, so the pull-down works.
      physics: const AlwaysScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      controller: widget.controller,
      // Keep the short command outcome immediately after a pane action in the
      // tree even while the soft keyboard leaves only a shallow log viewport.
      scrollCacheExtent: ScrollCacheExtent.pixels(1000),
      padding: EdgeInsets.all(c.ui.space2),
      itemCount: lines.length,
      itemBuilder: (_, i) {
        final l = lines[i];
        return Text(
          l.kind == LineKind.command ? '\$ ${l.text}' : l.text,
          textDirection: TextDirection.ltr,
          style: c.uiText.code.copyWith(
            color: l.kind == LineKind.command
                ? c.ui.text
                : (l.kind == LineKind.error ? c.ui.danger : c.ui.textMuted),
          ),
        );
      },
    ),
  );
}

/// Extrapolates an event's position without asking Android for another state.
/// The caller controls when this is evaluated, so the pane can stop entirely
/// while paused or while the launcher is not visible.
int musicPositionAt(MusicState state, DateTime now) {
  final elapsed = now.millisecondsSinceEpoch - state.positionUpdateTime;
  final position = state.positionMs + (elapsed * state.speed).round();
  if (state.durationMs <= 0) return position.clamp(0, 1 << 31);
  return position.clamp(0, state.durationMs);
}

String musicTimeText(int milliseconds) {
  final seconds = (milliseconds / 1000).floor().clamp(0, 359999);
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes >= 60) {
    final hours = minutes ~/ 60;
    return '$hours:${(minutes % 60).toString().padLeft(2, '0')}:${rest.toString().padLeft(2, '0')}';
  }
  return '$minutes:${rest.toString().padLeft(2, '0')}';
}

String musicProgressText(MusicState state, DateTime now, double width) {
  final position = musicPositionAt(state, now);
  final fraction = state.durationMs <= 0
      ? 0.0
      : (position / state.durationMs).clamp(0.0, 1.0);
  // Eight pixels is the conservative width of one block in the code font.
  // Keep the timestamp in the same terminal line and spend the rest on blocks.
  final timestamp =
      '${musicTimeText(position)}/${musicTimeText(state.durationMs)}';
  final slots = math.max(4, (width / 8).floor() - timestamp.length - 1);
  final filled = (slots * fraction).round().clamp(0, slots);
  return '${'█' * filled}${'░' * (slots - filled)} $timestamp';
}

class NowPlayingPane extends StatefulWidget {
  const NowPlayingPane({
    super.key,
    required this.state,
    required this.resumed,
    required this.clock,
    required this.onControl,
    required this.onSeek,
  });

  final MusicState state;
  final bool resumed;
  final DateTime Function() clock;
  final ValueChanged<String> onControl;
  final ValueChanged<int> onSeek;

  @override
  State<NowPlayingPane> createState() => _NowPlayingPaneState();
}

class _NowPlayingPaneState extends State<NowPlayingPane>
    with WidgetsBindingObserver {
  Timer? _timer;
  late bool _isResumed = widget.resumed;
  late final ValueNotifier<int> _position = ValueNotifier(
    musicPositionAt(widget.state, widget.clock()),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant NowPlayingPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _position.value = musicPositionAt(widget.state, widget.clock());
    if (oldWidget.resumed != widget.resumed) {
      _isResumed = widget.resumed;
    }
    if (oldWidget.resumed != widget.resumed ||
        oldWidget.state.playing != widget.state.playing) {
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (!_isResumed || !widget.state.playing) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_isResumed || !widget.state.playing) return;
      _position.value = musicPositionAt(widget.state, widget.clock());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isResumed = state == AppLifecycleState.resumed;
    _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _position.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The same side margin as the prompt below it, so both are one width.
  @override
  Widget build(BuildContext c) => Padding(
    key: const ValueKey('now-playing'),
    padding: EdgeInsets.only(
      left: c.ui.space1 + 3,
      right: c.ui.space1 + 3,
      top: 3,
    ),
    child: _card(c),
  );

  Widget _card(BuildContext c) => UiCard(
    padding: UiSize.sm,
    glass: false,
    child: Column(
      children: [
        SizedBox(
          height: 24,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '♪ ${widget.state.title}${widget.state.artist.trim().isEmpty ? '' : ' — ${widget.state.artist}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: c.uiText.code.copyWith(color: c.ui.textMuted),
                ),
              ),
              SizedBox(width: c.ui.space2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 96),
                child: Text(
                  widget.state.appLabel.isEmpty
                      ? widget.state.package
                      : widget.state.appLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: c.uiText.code.copyWith(color: c.ui.textMuted),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 40,
          child: Row(
            children: [
              _MusicControl(
                label: '[|<]',
                semanticLabel: 'Previous track',
                enabled: widget.state.canPrev,
                onTap: () => widget.onControl('prev'),
              ),
              _MusicControl(
                label: widget.state.playing ? '[||]' : '[> ]',
                semanticLabel: widget.state.playing ? 'Pause' : 'Play',
                onTap: () =>
                    widget.onControl(widget.state.playing ? 'pause' : 'play'),
              ),
              _MusicControl(
                label: '[>|]',
                semanticLabel: 'Next track',
                enabled: widget.state.canNext,
                onTap: () => widget.onControl('next'),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (_, constraints) => _MusicSeekTarget(
                    enabled: widget.state.canSeek,
                    width: constraints.maxWidth,
                    state: widget.state,
                    position: _position,
                    onSeek: widget.onSeek,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _MusicControl extends StatelessWidget {
  const _MusicControl({
    required this.label,
    required this.semanticLabel,
    required this.onTap,
    this.enabled = true,
  });

  final String label;
  final String semanticLabel;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext c) => SizedBox(
    width: 44,
    height: 40,
    child: UiInteractive(
      padTouchTarget: false,
      enabled: enabled,
      semanticLabel: semanticLabel,
      onTap: enabled ? onTap : null,
      builder: (_, state) => Center(
        child: Text(
          label,
          style: c.uiText.code.copyWith(
            color: state.pressed
                ? c.ui.primary
                : (enabled ? c.ui.primary : c.ui.textMuted),
          ),
        ),
      ),
    ),
  );
}

class _MusicSeekTarget extends StatefulWidget {
  const _MusicSeekTarget({
    required this.enabled,
    required this.width,
    required this.state,
    required this.position,
    required this.onSeek,
  });

  final bool enabled;
  final double width;
  final MusicState state;
  final ValueListenable<int> position;
  final ValueChanged<int> onSeek;

  @override
  State<_MusicSeekTarget> createState() => _MusicSeekTargetState();
}

class _MusicSeekTargetState extends State<_MusicSeekTarget> {
  double _tapX = 0;

  @override
  Widget build(BuildContext c) => Listener(
    onPointerDown: widget.enabled
        ? (event) => _tapX = event.localPosition.dx
        : null,
    child: UiInteractive(
      padTouchTarget: false,
      enabled: widget.enabled,
      semanticLabel: 'Seek in track',
      onTap: widget.enabled && widget.state.durationMs > 0
          ? () => widget.onSeek(
              (widget.state.durationMs * (_tapX / widget.width).clamp(0.0, 1.0))
                  .round(),
            )
          : null,
      builder: (_, state) => Align(
        alignment: Alignment.centerLeft,
        child: ValueListenableBuilder<int>(
          valueListenable: widget.position,
          builder: (_, position, _) => Text(
            musicProgressText(
              widget.state,
              DateTime.fromMillisecondsSinceEpoch(
                widget.state.positionUpdateTime +
                    ((position - widget.state.positionMs) /
                            (widget.state.speed == 0 ? 1 : widget.state.speed))
                        .round(),
              ),
              widget.width,
            ),
            maxLines: 1,
            softWrap: false,
            style: c.uiText.code.copyWith(
              color: state.pressed ? c.ui.primary : c.ui.textMuted,
            ),
          ),
        ),
      ),
    ),
  );
}

class _Suggestions extends StatelessWidget {
  const _Suggestions({
    required this.items,
    required this.selected,
    required this.onTap,
  });
  final List<Suggestion> items;
  final int selected;
  final ValueChanged<Suggestion> onTap;
  @override
  Widget build(BuildContext c) => Padding(
    padding: EdgeInsets.symmetric(horizontal: c.ui.space1),
    child: SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (var i = 0; i < items.length; i++)
            UiInteractive(
              padTouchTarget: false,
              onTap: () => onTap(items[i]),
              builder: (_, state) => Padding(
                padding: EdgeInsets.symmetric(horizontal: c.ui.space3),
                child: Center(
                  child: Text(
                    items[i].display,
                    style: c.uiText.code.copyWith(
                      color: i == selected % items.length
                          ? c.ui.primary
                          : c.ui.textMuted,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// The home chat's kept-running agent: off with the screen, back (on the same
/// conversation) when the user is back on the phone.
@visibleForTesting
void screenEvent(String event, HomeAgent agent) {
  if (event == 'screenOff') agent.sleep();
  if (event == 'screenOn') unawaited(agent.screenOn());
  if (event == 'voiceTrigger') unawaited(agent.voiceTrigger());
}

/// The prompt's voice button: a mic to turn voice mode on; while it is on
/// (listening, thinking or speaking), a stop button that ends it.
@visibleForTesting
({List<List<dynamic>> icon, String label}) voiceButton(VoicePhase phase) =>
    phase == VoicePhase.off
    ? (icon: HugeIcons.strokeRoundedMic01, label: 'Voice mode on')
    : (icon: HugeIcons.strokeRoundedStopCircle, label: 'Stop voice mode');

class _Prompt extends StatelessWidget {
  const _Prompt({
    required this.dir,
    required this.controller,
    required this.focus,
    required this.onChanged,
    required this.onSubmitted,
    this.autofocus = true,
    this.voicePhase = VoicePhase.off,
    this.agentBusy = false,
    this.onVoice,
    this.onStop,
  });
  final VoicePhase voicePhase;
  final bool agentBusy;

  /// Voice mode on or off (the mic button); null hides it.
  final VoidCallback? onVoice;

  /// Ends the agent's answer (shown while it works).
  final VoidCallback? onStop;
  final String dir;
  final TextEditingController controller;
  final FocusNode focus;
  final bool autofocus;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  @override
  // Same side margin as the key caps, so the prompt lines up with them.
  Widget build(BuildContext c) => Padding(
    padding: EdgeInsets.symmetric(horizontal: c.ui.space1 + 3, vertical: 3),
    child: UiCard(
      padding: UiSize.sm,
      glass: false,
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            Padding(
              padding: EdgeInsets.only(left: c.ui.space2, right: c.ui.space1),
              child: Text(
                '$dir \$',
                style: c.uiText.code.copyWith(color: c.ui.primary),
              ),
            ),
            Expanded(
              child: UiTextEditor(
                controller: controller,
                focusNode: focus,
                style: c.uiText.code.copyWith(color: c.ui.text),
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                semanticLabel: 'Command prompt',
                autofocus: autofocus,
                padding: EdgeInsets.symmetric(vertical: c.ui.space2),
              ),
            ),
            if (agentBusy && onStop != null)
              _promptButton(
                c,
                key: const ValueKey('agent-stop'),
                icon: HugeIcons.strokeRoundedStopCircle,
                semantic: 'Stop the agent',
                on: true,
                onTap: onStop!,
              ),
            if (onVoice != null)
              _promptButton(
                c,
                key: const ValueKey('voice-button'),
                icon: voiceButton(voicePhase).icon,
                semantic: voiceButton(voicePhase).label,
                on: voicePhase != VoicePhase.off,
                onTap: onVoice!,
              ),
          ],
        ),
      ),
    ),
  );

  Widget _promptButton(
    BuildContext c, {
    required Key key,
    required UiIconData icon,
    required String semantic,
    required bool on,
    required VoidCallback onTap,
  }) => SizedBox(
    key: key,
    width: 40,
    height: 40,
    child: UiInteractive(
      onTap: onTap,
      semanticLabel: semantic,
      builder: (_, state) => AnimatedOpacity(
        opacity: state.pressed ? .55 : 1,
        duration: c.uiAnimate ? c.ui.motionFast : Duration.zero,
        child: Center(
          child: UiIcon(
            icon,
            size: 20,
            color: on ? c.ui.primary : c.ui.textMuted,
          ),
        ),
      ),
    ),
  );
}

class _Pane extends StatelessWidget {
  const _Pane({
    required this.spec,
    required this.selected,
    required this.controller,
    required this.onTap,
    required this.iconFor,
    required this.colourIcons,
  });
  final PaneSpec spec;
  final int selected;
  final ScrollController controller;
  final ValueChanged<int> onTap;
  final Future<List<int>?> Function(String package) iconFor;
  final bool colourIcons;

  @override
  Widget build(BuildContext c) {
    return Padding(
      padding: EdgeInsets.all(c.ui.space1),
      child: SizedBox(
        height: 190,
        child: UiCard(
          padding: UiSize.sm,
          glass: false,
          child: SizedBox(
            height: 162,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: c.ui.space2,
                    vertical: c.ui.space1,
                  ),
                  child: Text(spec.title, style: c.uiText.caption),
                ),
                Expanded(
                  child: UiScrollFade(
                    axis: Axis.vertical,
                    child: ListView.builder(
                      controller: controller,
                      itemCount: spec.rows.length,
                      itemBuilder: (_, i) {
                        final row = spec.rows[i];
                        return UiInteractive(
                          padTouchTarget: false,
                          selected: i == selected,
                          onTap: () => onTap(i),
                          builder: (_, state) => Container(
                            height: 30,
                            color: i == selected
                                ? c.ui.primary
                                : const Color(0x00000000),
                            padding: EdgeInsets.symmetric(
                              horizontal: c.ui.space2,
                            ),
                            child: Row(
                              children: [
                                if (row.leading != null)
                                  Padding(
                                    padding: EdgeInsets.only(
                                      right: c.ui.space2,
                                    ),
                                    child: row.leading!.contains('.')
                                        ? FutureBuilder<List<int>?>(
                                            future: _iconFuture(row.leading!),
                                            builder: (_, snapshot) {
                                              final bytes = snapshot.data;
                                              if (bytes == null) {
                                                return UiIcon(
                                                  HugeIcons.strokeRoundedFile01,
                                                  size: 14,
                                                  color: i == selected
                                                      ? c.ui.primaryContrast
                                                      : c.ui.text,
                                                );
                                              }
                                              final image = Image(
                                                image: _iconImage(
                                                  row.leading!,
                                                  bytes,
                                                ),
                                                width: 14,
                                                height: 14,
                                                fit: BoxFit.contain,
                                                gaplessPlayback: true,
                                              );
                                              return colourIcons
                                                  ? image
                                                  : ColorFiltered(
                                                      colorFilter:
                                                          monochromeIconFilter(
                                                            i == selected
                                                                ? c.ui.primaryContrast
                                                                : c.ui.text,
                                                          ),
                                                      child: image,
                                                    );
                                            },
                                          )
                                        : UiIcon(
                                            _icon(row.leading!),
                                            size: 14,
                                            color: i == selected
                                                ? c.ui.primaryContrast
                                                : c.ui.text,
                                          ),
                                  ),
                                Expanded(
                                  child: Text(
                                    row.title,
                                    style: c.uiText.code.copyWith(
                                      fontSize: 13,
                                      color: i == selected
                                          ? c.ui.primaryContrast
                                          : c.ui.text,
                                    ),
                                  ),
                                ),
                                if (row.detail.isNotEmpty)
                                  Text(row.detail, style: c.uiText.caption),
                                if (row.trailing.isNotEmpty)
                                  Padding(
                                    padding: EdgeInsets.only(left: c.ui.space2),
                                    child: Text(
                                      row.trailing,
                                      style: c.uiText.caption,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static final Map<String, Future<List<int>?>> _iconFutures = {};

  /// One image provider per app, so a rebuild (each keystroke, each minute)
  /// reuses the decoded icon instead of decoding it again and blinking.
  static final Map<String, MemoryImage> _iconImages = {};
  static MemoryImage _iconImage(String package, List<int> bytes) => _iconImages
      .putIfAbsent(package, () => MemoryImage(Uint8List.fromList(bytes)));

  /// A missing icon is not remembered, so it is asked for again next time
  /// (it can be missing only while the app list is still loading).
  Future<List<int>?> _iconFuture(String package) => _iconFutures.putIfAbsent(
    package,
    () => iconFor(package).then((bytes) {
      if (bytes == null) _iconFutures.remove(package);
      return bytes;
    }),
  );

  static UiIconData _icon(String name) => switch (name) {
    'folder' => HugeIcons.strokeRoundedFolder01,
    'file' => HugeIcons.strokeRoundedFile01,
    'up' => HugeIcons.strokeRoundedArrowUp01,
    'out' => HugeIcons.strokeRoundedArrowUpRight01,
    'in' => HugeIcons.strokeRoundedArrowDownLeft01,
    _ => HugeIcons.strokeRoundedCancel01,
  };
}

/// The key bar's 16 keys, row by row (two rows of eight). [pair] is the
/// current bracket pair, e.g. "()".
/// The byte CTRL+[ch] sends, as xterm does: letters and @[\\]^_ to 0x00-0x1f,
/// space/2 to NUL, 3-7 to ESC..US, 8 and ? to DEL, / and - to US.
int? terminalControlByte(String ch) {
  if (ch.length != 1) return null;
  final value = ch.codeUnitAt(0);
  if ((value >= 0x40 && value <= 0x5f) || (value >= 0x60 && value <= 0x7e)) {
    final upper = value >= 0x60 ? value - 0x20 : value;
    return upper & 0x1f;
  }
  return switch (ch) {
    ' ' || '2' => 0x00,
    '3' => 0x1b,
    '4' => 0x1c,
    '5' => 0x1d,
    '6' => 0x1e,
    '7' || '/' || '-' => 0x1f,
    '8' || '?' => 0x7f,
    _ => null,
  };
}

/// Ctrl+arrow as xterm sends it (`ESC[1;5A`), Ctrl+Shift+arrow `ESC[1;6A`;
/// null if [data] isn't an arrow.
String? modifiedArrow(String data, {bool shift = false}) {
  const arrows = {'\x1b[A': 'A', '\x1b[B': 'B', '\x1b[C': 'C', '\x1b[D': 'D'};
  final letter = arrows[data];
  if (letter == null) return null;
  return '\x1b[1;${shift ? 6 : 5}$letter';
}

List<String> keyBarLayout(String pair) => [
  'tab', '-', '_', pair[0], '↑', pair[1], '/', 'esc', //
  '~', ':', '"', '←', '↓', '→', '|', 'ctrl', //
];

/// "ram: 41%  cpu: 23%  storage: 68%": one small line under the key bar.
/// Reads every 5 s, only while the launcher is in front; repaints only itself.
class _UsageBar extends StatefulWidget {
  const _UsageBar({required this.platform, this.active = true});
  final PlatformServices platform;
  final bool active;
  @override
  State<_UsageBar> createState() => _UsageBarState();
}

class _UsageBarState extends State<_UsageBar> with WidgetsBindingObserver {
  SystemUsage? _usage;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  void _start() {
    _timer?.cancel();
    if (!widget.active) return;
    _read();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _read());
  }

  @override
  void didUpdateWidget(covariant _UsageBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        _start();
      } else {
        _timer?.cancel();
        _timer = null;
      }
    }
  }

  Future<void> _read() async {
    SystemUsage? u;
    try {
      u = await widget.platform.systemUsage();
    } catch (_) {
      u = null;
    }
    if (!mounted) return;
    if (u?.ramUsed == _usage?.ramUsed &&
        u?.storageUsed == _usage?.storageUsed &&
        u?.cpu?.round() == _usage?.cpu?.round()) {
      return;
    }
    setState(() => _usage = u);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _start();
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final u = _usage;
    if (u == null) return const SizedBox.shrink();
    return RepaintBoundary(
      child: Padding(
        padding: EdgeInsets.only(bottom: context.ui.space1),
        child: Text(
          usageText(u),
          key: const ValueKey('usage-bar'),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.uiText.caption.copyWith(
            fontFamily: context.uiText.code.fontFamily,
            fontFamilyFallback: context.uiText.code.fontFamilyFallback,
            color: context.ui.textMuted,
          ),
        ),
      ),
    );
  }
}

String usageText(SystemUsage u) {
  String pct(int used, int total) =>
      total <= 0 ? '--' : '${(used * 100 / total).round()}%';
  final cpu = u.cpu == null ? '--' : '${u.cpu!.round()}%';
  return 'ram: ${pct(u.ramUsed, u.ramTotal)}  cpu: $cpu  storage: ${pct(u.storageUsed, u.storageTotal)}';
}

/// Shows [child] while [visible], growing from nothing (and fading) on the
/// way in and shrinking away on the way out. Animates only during the change;
/// instant with animations off. Hidden, the child isn't built at all.
class _KeyBarReveal extends StatelessWidget {
  const _KeyBarReveal({required this.visible, required this.child});
  final bool visible;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (!context.uiAnimate) {
      return visible
          ? child
          : const SizedBox(
              key: ValueKey('key-bar-hidden'),
              width: double.infinity,
            );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1 : 0),
      duration: context.ui.motionBase,
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, t, child) {
        if (t <= 0)
          return const SizedBox(
            key: ValueKey('key-bar-hidden'),
            width: double.infinity,
          );
        if (t >= 1) return child!;
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: t,
            child: Opacity(opacity: t, child: child),
          ),
        );
      },
    );
  }
}

class _KeyBar extends StatelessWidget {
  const _KeyBar({
    required this.bracket,
    required this.pickerOpen,
    required this.onPickerChanged,
    required this.onKey,
    required this.ctrlArmed,
    required this.onCtrl,
    required this.onBracket,
  });
  final String bracket;
  final bool pickerOpen;
  final ValueChanged<bool> onPickerChanged;
  final ValueChanged<String> onKey;
  final bool ctrlArmed;
  final ValueChanged<bool> onCtrl;
  final ValueChanged<String> onBracket;
  @override
  Widget build(BuildContext c) {
    final pair = bracket.length == 2 ? bracket : '()';
    // Two rows of eight: arrows centred under ↑, `~` under tab, CTRL under
    // esc. Extra characters live in pop-ups: long-press `:` for `;`, `-` for
    // `+`. Tabs live in the row under the banner.
    final keys = keyBarLayout(pair);
    return KeyedSubtree(
      key: const ValueKey('key-bar'),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: c.ui.space1),
        child: Column(
          children: [
            for (var row = 0; row < 2; row++)
              SizedBox(
                height: 46,
                child: Row(
                  children: [
                    for (var col = 0; col < 8; col++)
                      Expanded(
                        child: keys[row * 8 + col].isEmpty
                            ? const SizedBox.shrink()
                            : keys[row * 8 + col] == '-'
                            ? PopKey(
                                label: '-',
                                onTap: () => onKey('-'),
                                options: [PopOption('+', () => onKey('+'))],
                              )
                            : keys[row * 8 + col] == ':'
                            ? PopKey(
                                label: ':',
                                onTap: () => onKey(':'),
                                options: [PopOption(';', () => onKey(';'))],
                              )
                            : keys[row * 8 + col] == 'ctrl'
                            ? _CtrlKey(armed: ctrlArmed, onCtrl: onCtrl)
                            : _Key(
                                label: keys[row * 8 + col],
                                onTap: () =>
                                    keys[row * 8 + col] == pair[0] ||
                                        keys[row * 8 + col] == pair[1]
                                    ? onBracket(keys[row * 8 + col])
                                    : onKey(keys[row * 8 + col]),
                                onLongPress:
                                    keys[row * 8 + col] == pair[0] ||
                                        keys[row * 8 + col] == pair[1]
                                    ? () => onPickerChanged(!pickerOpen)
                                    : null,
                              ),
                      ),
                  ],
                ),
              ),
            if (pickerOpen)
              SizedBox(
                height: 40,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final option in const ['()', '[]', '{}', '<>'])
                      UiInteractive(
                        padTouchTarget: false,
                        onTap: () {
                          onBracket(option);
                          onPickerChanged(false);
                        },
                        builder: (_, state) => Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: c.ui.space3,
                          ),
                          child: Text(
                            option,
                            style: c.uiText.code.copyWith(
                              color: option == pair ? c.ui.primary : c.ui.text,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One choice in a [PopKey]'s pop-up.
class PopOption {
  const PopOption(this.label, this.onSelect, {this.active = false});
  final String label;
  final VoidCallback onSelect;
  final bool active;
}

/// A key cap that types/acts on tap; long-press shows [options] in a row of
/// caps above it, and sliding onto one and letting go picks it (unlike CTRL,
/// which arms a modifier, this acts straight away).
class PopKey extends StatefulWidget {
  const PopKey({
    super.key,
    required this.label,
    required this.onTap,
    this.options = const [],
    this.highlighted = false,
  });
  final String label;
  final VoidCallback onTap;
  final List<PopOption> options;
  final bool highlighted;
  @override
  State<PopKey> createState() => _PopKeyState();
}

class _PopKeyState extends State<PopKey> {
  bool _open = false;
  int? _hover;

  double _itemWidth(double keyWidth) {
    final screen = MediaQuery.sizeOf(context).width;
    final n = widget.options.length;
    return n == 0 ? keyWidth : math.min(keyWidth, (screen - 16) / n);
  }

  void _track(PointerMoveEvent event) {
    if (!_open) return;
    final box = context.findRenderObject();
    if (box is! RenderBox) return;
    final local = box.globalToLocal(event.position);
    final width = _itemWidth(box.size.width);
    final index = (local.dx / width).floor();
    final over = local.dy < 0 && index >= 0 && index < widget.options.length;
    setState(() => _hover = over ? index : null);
  }

  void _release(PointerUpEvent event) {
    if (!_open) return;
    final pick = _hover;
    setState(() {
      _open = false;
      _hover = null;
    });
    if (pick != null) widget.options[pick].onSelect();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final itemWidth = _itemWidth(box.maxWidth);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Listener(
            onPointerMove: _track,
            onPointerUp: _release,
            child: _Key(
              label: widget.label,
              highlighted: widget.highlighted,
              bordered: widget.options.isNotEmpty,
              onTap: widget.onTap,
              onLongPress: widget.options.isEmpty
                  ? null
                  : () => setState(() => _open = true),
            ),
          ),
          if (_open)
            for (var i = 0; i < widget.options.length; i++)
              Positioned(
                left: i * itemWidth + 3,
                width: itemWidth - 6,
                bottom: 43,
                height: 40,
                child: DecoratedBox(
                  key: ValueKey('pop-${widget.options[i].label}'),
                  decoration: BoxDecoration(
                    // Solid, so the keys underneath don't show through.
                    color: i == _hover || widget.options[i].active
                        ? context.ui.primary
                        : popUpCapColour,
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x99000000),
                        blurRadius: 6,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Text(
                      widget.options[i].label,
                      style: context.uiText.code.copyWith(
                        color: i == _hover || widget.options[i].active
                            ? context.ui.primaryContrast
                            : context.ui.text,
                      ),
                    ),
                  ),
                ),
              ),
        ],
      );
    },
  );
}

class _CtrlKey extends StatefulWidget {
  const _CtrlKey({required this.armed, required this.onCtrl});
  final bool armed;
  final ValueChanged<bool> onCtrl;

  @override
  State<_CtrlKey> createState() => _CtrlKeyState();
}

class _CtrlKeyState extends State<_CtrlKey> {
  bool _shiftVisible = false;
  bool _slidingToShift = false;

  void _showShift() => setState(() => _shiftVisible = true);

  void _track(PointerMoveEvent event) {
    if (!_shiftVisible) return;
    final box = context.findRenderObject();
    if (box is! RenderBox) return;
    final local = box.globalToLocal(event.position);
    // Only the SHIFT cap itself (just above CTRL) counts; sliding up and
    // away to the side means "not SHIFT".
    _slidingToShift =
        local.dx >= 0 &&
        local.dx <= box.size.width &&
        local.dy < 0 &&
        local.dy >= -box.size.height;
  }

  void _release(PointerUpEvent event) {
    if (!_shiftVisible) return;
    final shift = _slidingToShift;
    setState(() {
      _shiftVisible = false;
      _slidingToShift = false;
    });
    widget.onCtrl(shift);
  }

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      Listener(
        onPointerMove: _track,
        onPointerUp: _release,
        child: UiInteractive(
          padTouchTarget: false,
          onTap: () => widget.onCtrl(false),
          onLongPress: _showShift,
          semanticLabel: 'CTRL',
          builder: (_, state) => Padding(
            padding: const EdgeInsets.all(3),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: state.pressed
                    ? Color.lerp(
                        context.ui.surface,
                        const Color(0xffffffff),
                        .18,
                      )
                    : context.ui.surface,
                border: Border.all(color: context.ui.primary, width: 1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(
                child: Text(
                  'CTRL',
                  style: context.uiText.code.copyWith(
                    color: widget.armed ? context.ui.primary : context.ui.text,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      if (_shiftVisible)
        Positioned(
          left: 3,
          right: 3,
          bottom: 43,
          height: 40,
          child: UiInteractive(
            padTouchTarget: false,
            onTap: () => setState(() => _slidingToShift = true),
            semanticLabel: 'SHIFT',
            builder: (_, state) => DecoratedBox(
              decoration: BoxDecoration(
                color: context.ui.primary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(
                child: Text(
                  'SHIFT',
                  style: context.uiText.code.copyWith(
                    color: context.ui.primaryContrast,
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

class _Key extends StatelessWidget {
  const _Key({
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.highlighted = false,
    this.bordered = false,
  });
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool highlighted;

  /// Keys that hide more under a long press wear CTRL's accent outline.
  final bool bordered;
  @override
  Widget build(BuildContext c) => UiInteractive(
    padTouchTarget: false,
    onTap: onTap,
    onLongPress: onLongPress,
    semanticLabel: label,
    // A key cap like the phone keyboard's: rounded grey, a little lighter
    // while pressed.
    builder: (_, s) => Padding(
      padding: const EdgeInsets.all(3),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: highlighted
              ? c.ui.primary
              : s.pressed
              ? Color.lerp(c.ui.surface, const Color(0xffffffff), .18)
              : c.ui.surface,
          border: bordered ? Border.all(color: c.ui.primary, width: 1) : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Text(
            label,
            style: c.uiText.code.copyWith(
              color: highlighted
                  ? c.ui.primaryContrast
                  : s.pressed
                  ? c.ui.primary
                  : c.ui.text,
            ),
          ),
        ),
      ),
    ),
  );
}

class _EditCategories extends StatelessWidget {
  const _EditCategories({required this.onTap});
  final ValueChanged<String> onTap;

  static const _items = <({String name, UiIconData icon})>[
    (name: 'wallpaper', icon: HugeIcons.strokeRoundedImage01),
    (name: 'lockscreen', icon: HugeIcons.strokeRoundedLock),
    (name: 'colours', icon: HugeIcons.strokeRoundedPaintBrush01),
    (name: 'text', icon: HugeIcons.strokeRoundedText),
    (name: 'clock', icon: HugeIcons.strokeRoundedAlarmClock),
    (name: 'keys', icon: HugeIcons.strokeRoundedKeyboard),
    (name: 'reels', icon: HugeIcons.strokeRoundedVideo01),
    (name: 'permissions', icon: HugeIcons.strokeRoundedSecurityCheck),
    (name: 'agent', icon: HugeIcons.strokeRoundedAiBrain01),
    (name: 'android', icon: HugeIcons.strokeRoundedAndroid),
  ];

  @override
  Widget build(BuildContext context) {
    return GridView.count(
      padding: EdgeInsets.symmetric(horizontal: context.ui.space2),
      // Ten settings: two rows of five fit the space under the shrunk screen.
      crossAxisCount: 5,
      crossAxisSpacing: context.ui.space2,
      mainAxisSpacing: context.ui.space2,
      childAspectRatio: 1.05,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        for (final item in _items)
          // Just the icon and name, centred in the whole cell: no box behind
          // them. A press dims them.
          UiInteractive(
            key: ValueKey('edit-tile-${item.name}'),
            padTouchTarget: false,
            semanticLabel: item.name,
            onTap: () => onTap(item.name),
            builder: (_, state) => AnimatedOpacity(
              opacity: state.pressed ? .55 : 1,
              duration: context.uiAnimate
                  ? context.ui.motionFast
                  : Duration.zero,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    UiIcon(item.icon, size: 26, color: context.ui.primary),
                    SizedBox(height: context.ui.space1),
                    // Long names shrink to fit instead of being cut off.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        item.name,
                        maxLines: 1,
                        style: context.uiText.code.copyWith(
                          color: context.ui.text,
                          // Readable over any wallpaper without a box.
                          shadows: const [
                            Shadow(color: Color(0xCC000000), blurRadius: 6),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The launcher's look (accent, terminal font, see-through surfaces) from its
/// settings. Applied inside the shell and, through [LauncherTheme], around the
/// app's navigator so sheets and dialogs wear it too.
/// The keyboard's key grey, see-through: panes, prompt and key caps.
const keyCapColour = Color(0xC72C2C2E);

/// Pop-up caps above a held key: opaque, a little lighter than the keys.
const popUpCapColour = Color(0xFF3A3A3D);

/// The calendar and clock: the same grey, more see-through.
const headerPaneColour = Color(0x802C2C2E);

/// The keyboard's near-black background, see-through: the strip that holds
/// the prompt and keys, so it runs on into the keyboard below.
const keyStripColour = Color(0xB8000000);

UiThemeData launcherTheme(Settings settings, {bool solid = false}) {
  final base = UiThemeData(
    name: UiThemeName.dark,
    config: UiConfig(
      radius: true,
      glass: !solid,
      density: UiDensity.compact,
      fontFamily: _launcherFont(settings.font),
      fontFamilyFallback: const ['IBM Plex Sans Arabic'],
    ),
  );
  final a = Color(settings.accent);
  final tokens = base.tokens.copyWith(
    bg: solid ? const Color(0xff101218) : const Color(0x00000000),
    // Home: flat see-through grey caps like the phone keyboard's keys.
    surface: solid ? const Color(0xff14171d) : keyCapColour,
    surfaceRaised: solid ? const Color(0xff1b1f27) : keyCapColour,
    border: solid ? null : const Color(0x00000000),
    shadow1: solid ? null : const <BoxShadow>[],
    shadow2: solid ? null : const <BoxShadow>[],
    primary: a,
    primaryHover: Color.lerp(a, const Color(0xffffffff), .15),
    primaryActive: Color.lerp(a, const Color(0xff000000), .15),
    accent: a,
    accentStrong: a,
    accentSubtle: a.withValues(alpha: .2),
    // Switches use their own tokens; give a checked switch the accent too.
    switchTrackChecked: a,
    primaryContrast: a.computeLuminance() > .42
        ? const Color(0xff101010)
        : const Color(0xffffffff),
    borderFocus: const Color(0x00000000),
    focusRing: const [],
  );
  return UiThemeData(
    name: UiThemeName.dark,
    tokens: tokens,
    config: base.config,
  );
}

String _launcherFont(String name) => switch (name) {
  'space' => 'Space Mono',
  'plex' => 'IBM Plex Mono',
  'fira' => 'Fira Code',
  'vt323' => 'VT323',
  _ => 'JetBrains Mono',
};

/// Puts [launcherTheme] around [child] (use it in `UiApp.builder`), following
/// setting changes. Dialog and sheet routes are built under the navigator, so
/// this is what gives them the launcher's accent and font.
class LauncherTheme extends StatelessWidget {
  const LauncherTheme({
    super.key,
    required this.shell,
    required this.child,
    this.solid = true,
  });
  final ShellApi shell;
  final Widget child;
  final bool solid;
  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: shell.changes,
    builder: (context, _) => UiTheme(
      data: launcherTheme(shell.settings, solid: solid),
      child: child,
    ),
  );
}

/// Where each header piece sits in each view, so it can fly between them.
/// Ids are `<view>/<piece>`: view is launcher or terminal, piece is banner or
/// time. A view fading out and its replacement can both be mounted, so each id
/// keeps a list and the newest one wins.
class _FlightRegistry {
  final _anchors = <String, List<BuildContext>>{};

  /// Pieces in flight: their resting copies are hidden meanwhile.
  final hidden = ValueNotifier<Set<String>>(const {});

  Rect? rectOf(String id, RenderBox layer) {
    final list = _anchors[id];
    if (list == null) return null;
    for (final c in list.reversed) {
      final box = c.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        return MatrixUtils.transformRect(
          box.getTransformTo(layer),
          Offset.zero & box.size,
        );
      }
    }
    return null;
  }
}

class _FlightAnchor extends StatefulWidget {
  const _FlightAnchor({
    required this.registry,
    required this.id,
    required this.child,
  });
  final _FlightRegistry registry;
  final String id;
  final Widget child;

  static Widget wrap(_FlightRegistry? registry, String id, Widget child) =>
      registry == null
      ? child
      : _FlightAnchor(registry: registry, id: id, child: child);

  @override
  State<_FlightAnchor> createState() => _FlightAnchorState();
}

class _FlightAnchorState extends State<_FlightAnchor> {
  String get _piece => widget.id.split('/').last;

  @override
  void initState() {
    super.initState();
    widget.registry._anchors.putIfAbsent(widget.id, () => []).add(context);
  }

  @override
  void dispose() {
    widget.registry._anchors[widget.id]?.remove(context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Set<String>>(
    valueListenable: widget.registry.hidden,
    // Invisible but still laid out and tappable while its copy flies.
    builder: (_, hidden, child) =>
        Opacity(opacity: hidden.contains(_piece) ? 0 : 1, child: child),
    child: widget.child,
  );
}

class _Flight {
  const _Flight(this.piece, this.from, this.to);
  final String piece;
  final Rect from;
  final Rect to;
}

/// Draws the banner and time moving between the launcher header and the
/// small terminal header: the banner shrinks and rises into a terminal and
/// grows back down on the way out, while the rest of each view cross-fades.
/// Only paints while a flight runs; nothing is drawn or ticks otherwise.
class _FlightLayer extends StatefulWidget {
  const _FlightLayer({
    super.key,
    required this.registry,
    required this.banner,
    required this.clock24,
    required this.clock,
    required this.tabs,
  });
  final _FlightRegistry registry;

  /// The tab row as it is now (the new view's), flown non-interactive.
  final Widget tabs;
  final String banner;
  final bool clock24;
  final DateTime Function() clock;

  @override
  State<_FlightLayer> createState() => _FlightLayerState();
}

class _FlightLayerState extends State<_FlightLayer>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this);
  List<_Flight> _flights = const [];
  bool _toTerminal = true;

  /// Called while the shell builds the new view; measures both ends once that
  /// frame is laid out.
  void fly({required bool toTerminal, required Duration duration}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final layer = context.findRenderObject();
      if (layer is! RenderBox || !layer.hasSize) return;
      final from = toTerminal ? 'launcher' : 'terminal';
      final to = toTerminal ? 'terminal' : 'launcher';
      final flights = <_Flight>[];
      for (final piece in const ['banner', 'time', 'tabs']) {
        final a = widget.registry.rectOf('$from/$piece', layer);
        final b = widget.registry.rectOf('$to/$piece', layer);
        if (a != null && b != null) flights.add(_Flight(piece, a, b));
      }
      _controller.stop();
      if (flights.isEmpty) {
        _finish();
        return;
      }
      setState(() {
        _flights = flights;
        _toTerminal = toTerminal;
      });
      widget.registry.hidden.value = {for (final f in flights) f.piece};
      _controller.duration = duration;
      _controller.forward(from: 0).whenCompleteOrCancel(() {
        if (mounted && identical(_flights, flights)) _finish();
      });
    });
  }

  void _finish() {
    widget.registry.hidden.value = const {};
    if (_flights.isNotEmpty) setState(() => _flights = const []);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_flights.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = Curves.easeInOutCubic.transform(_controller.value);
          return Stack(
            key: const ValueKey('header-flight'),
            children: [
              for (final f in _flights)
                Positioned.fromRect(
                  rect: Rect.lerp(f.from, f.to, t)!,
                  child: switch (f.piece) {
                    'banner' => _AsciiBanner(
                      text: widget.banner,
                      glitch: false,
                      active: false,
                    ),
                    'tabs' => widget.tabs,
                    _ => _time(context, t),
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  /// One time that moves: the big clock has seconds and the small one
  /// doesn't, so the `:ss` part folds away (or opens up) as it flies.
  Widget _time(BuildContext context, double t) {
    final now = widget.clock();
    final small = clockText(now, widget.clock24);
    // 24h "16:40", 12h "4:40 pm": the seconds go after the minutes.
    final cut = small.indexOf(' ');
    final hm = cut < 0 ? small : small.substring(0, cut);
    final suffix = cut < 0 ? '' : small.substring(cut);
    final ss = ':${now.second.toString().padLeft(2, '0')}';
    final style = context.uiText.code.copyWith(
      fontSize: 72,
      color: context.ui.text,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final seconds = _toTerminal ? 1 - t : t;
    return FittedBox(
      fit: BoxFit.contain,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(hm, style: style),
          ClipRect(
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: seconds,
              child: Opacity(
                opacity: seconds,
                child: Text(ss, style: style),
              ),
            ),
          ),
          if (suffix.isNotEmpty) Text(suffix, style: style),
        ],
      ),
    );
  }
}
