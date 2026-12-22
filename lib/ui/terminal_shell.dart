import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, SystemChannels;
import 'package:flutter/widgets.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:xterm/xterm.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/agent_platform.dart';
import '../core/contracts.dart';
import '../core/bootstrap.dart';
import '../core/terminal_store.dart';
import '../core/canvas_history.dart';
import '../core/home_history.dart';
import '../core/home_notices.dart';
import '../core/terminal_tools.dart';
import '../core/update_check.dart';
import '../agent/agent_activity.dart';
import 'agent_canvas.dart';
import 'agent_question.dart';
import 'agent_viewer.dart';
import 'blob_content.dart';
import 'home_agent.dart';
import 'home_feed.dart';
import 'home_surface.dart';
import 'launcher_palette.dart';
import 'notice_strip.dart';
import 'photo_caption.dart';
import 'rail.dart';
import 'voice_ui.dart';
import 'settings_sheet.dart';
import 'terminal_links.dart' as links;
import 'terminal_mouse.dart';
import 'unblock_puzzle.dart';
import 'switcher_layout.dart';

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
    this.canvasHistoryStore,
    this.homeHistoryStore,
    this.homeNoticeStore,
    this.bootstrapAsset = bootstrapAssetForAbi,
    this.updates,
  });
  final ShellApi shell;

  /// Self-update: checked when the launcher opens (at most hourly), and the
  /// "What's new" canvas after the version changed.
  final UpdateChecker? updates;

  /// Where open tabs are saved so they come back after a restart. Defaults to
  /// a file in the platform's private folder (none without a platform).
  final TerminalStore? terminalStore;
  final CanvasHistoryStore? canvasHistoryStore;

  /// Where the home log (the history's commands and replies) is saved so it
  /// survives the launcher being killed. Defaults to a file beside the tabs'.
  final HomeHistoryStore? homeHistoryStore;

  /// Where the home strip's notices are saved. Defaults to a file beside the
  /// tabs'.
  final HomeNoticeStore? homeNoticeStore;
  final PlatformServices? platform;

  /// Time source for the header clock (tests pass a fake).
  final DateTime Function() clock;
  final TerminalPtyFactory ptyFactory;
  final BootstrapAsset Function() bootstrapAsset;

  @override
  State<TerminalShell> createState() => _TerminalShellState();
}

/// Over-app `phone show`s, for the canvas history only (Android:
/// PlatformBridge.SHOW_RECORD_PREFIX; `+`: it added to the canvas open there).
const agentShowRecordPrefix = 'agentShowRecord:';

class _TerminalShellState extends State<TerminalShell>
    with WidgetsBindingObserver {
  final _controller = TextEditingController();

  /// The prompt text before the latest edit (for CTRL + a typed letter).
  String _promptBefore = '';
  String _promptNow = '';
  final _focus = FocusNode(debugLabel: 'terminal prompt');

  /// The home prompt, to tell a tap on it while editing (see [_onEditWindowTap]).
  final _promptKey = GlobalKey(debugLabel: 'home prompt');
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
  /// The home log: typed lines and what they printed (the agent's replies).
  /// The history lists it, so it is saved (see [_homeStore]) and every change
  /// goes through the setter.
  List<LogLine> _log = [];
  List<LogLine> get _lines => _log;
  set _lines(List<LogLine> lines) {
    _log = trimHomeLog(lines);
    for (final l in _log) {
      if (l.kind == LineKind.command && !l.text.startsWith(' ')) {
        stampLogLine(l);
      }
    }
    _scheduleHomeSave();
  }

  HomeHistoryStore? _homeStore;

  /// The saved log is read: until then a save would overwrite it.
  bool _homeLoaded = false;
  Timer? _homeSaveTimer;

  void _scheduleHomeSave() {
    if (!_homeLoaded || (_homeSaveTimer?.isActive ?? false)) return;
    _homeSaveTimer = Timer(const Duration(milliseconds: 800), _saveHomeHistory);
  }

  void _saveHomeHistory() {
    _homeSaveTimer?.cancel();
    final store = _homeStore;
    if (store != null && _homeLoaded) unawaited(store.save(_log));
  }

  Future<void> _loadHomeHistory(HomeHistoryStore store) async {
    final saved = await store.load();
    if (!mounted || !identical(_homeStore, store)) return;
    // Lines logged while the file was read come after the saved ones.
    final arrived = _log.isNotEmpty;
    _homeLoaded = true;
    if (saved.isNotEmpty) {
      setState(
        () => _lines = [
          ...saved,
          if (!isRunStart(saved.last)) runStart,
          ..._log,
        ],
      );
    }
    if (arrived || saved.isNotEmpty) _saveHomeHistory();
  }
  PaneSpec? _pane;
  int _selected = 0;

  /// Completions for the line typed; app names are not among them (those are
  /// [_appResults]).
  List<Suggestion> _suggestions = [];

  /// The app search: the apps the prompt finds, shown as an icon grid on home.
  List<AppInfo> _appResults = const [];
  bool _searchActive = false;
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
    notices: _notices,
    log: _appendLog,
    openTab: (command) => _openTerminal(command: command),
    submit: (line) => _submit(line, true),
  )..addListener(_agentChanged);

  void _agentChanged() {
    if (mounted) setState(() {});
  }

  /// The strip under the calendar: new inbox messages, scheduled runs' results.
  final _notices = HomeNotices();

  void _noticesChanged() {
    if (mounted) setState(() {});
  }

  /// Reads the saved notices, then brings the update notice up to date.
  Future<void> _loadNotices() async {
    await _notices.load();
    await _syncUpdateNotice();
  }

  /// This build's version, for dropping an update notice once installed.
  String? _runningVersion;

  /// The strip's "Update available: X.Y.Z" follows [UpdateChecker.available]:
  /// one per version, gone once that version is installed or a check finds
  /// none (or a newer one). Tapped, it runs the install (`update install`),
  /// not the history.
  Future<void> _syncUpdateNotice() async {
    final updates = widget.updates;
    if (updates == null) return;
    if (_runningVersion == null) {
      try {
        final info = await updates.platform.updateInstallInfo();
        final v = cleanVersion('${info['version'] ?? ''}');
        if (v.isNotEmpty) _runningVersion = v;
      } catch (_) {}
      if (!mounted) return;
    }
    final available = updates.available.value;
    final checked = updates.last != null;
    for (final n in _notices.all) {
      if (n.kind != HomeNoticeKind.update) continue;
      if (updateNoticeStale(
        n.id,
        current: _runningVersion,
        checked: checked,
        available: available,
      )) {
        _notices.remove(n.id);
      } else if (n.onOpen == null) {
        // Saved from an earlier run: its action again (it stays read if it was).
        _addUpdateNotice(updateNoticeVersion(n.id)!, createdAt: n.createdAt);
      }
    }
    if (available != null &&
        _notices.byId(updateNoticeId(available.version))?.onOpen == null &&
        !updateNoticeStale(
          updateNoticeId(available.version),
          current: _runningVersion,
          checked: checked,
          available: available,
        )) {
      _addUpdateNotice(available.version);
    }
  }

  void _addUpdateNotice(String version, {DateTime? createdAt}) {
    _notices.add(
      HomeNotice(
        id: updateNoticeId(version),
        kind: HomeNoticeKind.update,
        title: 'Update available: $version',
        createdAt: createdAt,
        onOpen: () {
          final updates = widget.updates;
          if (updates != null)
            unawaited(updates.install().catchError((_) => ''));
        },
      ),
    );
  }

  void _updatesChanged() => unawaited(_syncUpdateNotice());

  /// A tapped notice flying from its row to the rail tab.
  ({HomeNotice notice, Rect from, Rect to})? _noticeFlight;
  final _shellStackKey = GlobalKey(debugLabel: 'shell stack');
  final _railTabKey = GlobalKey(debugLabel: 'rail tab');

  /// A notice tapped at [globalRect]: it flies into the rail, then opens.
  void _tapNotice(HomeNotice n, Rect globalRect) {
    if (_noticeFlight != null) return;
    final stack =
        _shellStackKey.currentContext?.findRenderObject() as RenderBox?;
    final rail = _railTabKey.currentContext?.findRenderObject() as RenderBox?;
    // Out of the strip at once: the row in flight takes its place.
    _notices.markOpened(n.id);
    if (!context.uiAnimate ||
        stack == null ||
        rail == null ||
        !rail.hasSize ||
        globalRect.isEmpty) {
      _openNotice(n);
      return;
    }
    final from = Rect.fromPoints(
      stack.globalToLocal(globalRect.topLeft),
      stack.globalToLocal(globalRect.bottomRight),
    );
    final to = stack.globalToLocal(rail.localToGlobal(Offset.zero)) & rail.size;
    setState(() => _noticeFlight = (notice: n, from: from, to: to));
  }

  /// A notice opened: its own action, or the history with its entry open
  /// (which it now is in for good).
  void _openNotice(HomeNotice n) {
    _notices.markOpened(n.id);
    if (n.onOpen case final open?) {
      open();
      return;
    }
    _openHistoryAt(_noticeEntry(n));
  }

  /// The history with [entry] open.
  void _openHistoryAt(FeedEntry entry) {
    _openHistory();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _blob == _Blob.history) {
        _historyKey.currentState?.openEntry(entry);
      }
    });
  }

  /// A notice swiped away: read, and in the history all the same.
  void _dismissNotice(HomeNotice n) {
    _notices.markOpened(n.id);
    if (n.onOpen == null) _noticeEntry(n);
  }

  /// [n]'s history entry: the one it was logged as (an inbox message's or a
  /// scheduled run's turn), else a new one made of its title and text.
  FeedEntry _noticeEntry(HomeNotice n) {
    final at = n.historyAt?.microsecondsSinceEpoch;
    if (at != null) {
      for (final e in feedEntries(_lines).reversed) {
        if (logLineTime(e.command)?.microsecondsSinceEpoch == at) return e;
      }
    }
    final line = LogLine(n.historyLine, LineKind.command);
    stampLogLine(line, n.createdAt);
    final body = [
      for (final l in n.body.split('\n'))
        if (l.trim().isNotEmpty) LogLine(l),
    ];
    setState(() => _lines = [..._lines, line, ...body]);
    n.historyAt = n.createdAt;
    unawaited(_notices.save());
    return FeedEntry(line, body);
  }

  Widget _noticeStrip() {
    final fresh = _notices.unopened;
    return AnimatedSize(
      duration: context.uiAnimate ? context.ui.motionFast : Duration.zero,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: fresh.isEmpty
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 2),
              child: NoticeStrip(
                notices: fresh,
                now: _now,
                onOpen: _tapNotice,
                onDismiss: _dismissNotice,
              ),
            ),
    );
  }

  /// The voice pill over other apps follows voice mode (see [VoicePillSync]).
  late final VoicePillSync? _pill = widget.platform is VoiceTriggerPlatform
      ? VoicePillSync(
          agent: _agent,
          platform: widget.platform as VoiceTriggerPlatform,
          palette: () => LauncherPalette.of(widget.shell.settings.theme),
          accent: () => Color(widget.shell.settings.accent),
        )
      : null;

  /// Lines from the agent or voice mode. The log follows them unless it was
  /// scrolled up to read (see _LogState).
  /// Lines the agent side has logged so far (the log itself is capped, so
  /// its length can't tell whether something new arrived).
  int _appended = 0;

  void _appendLog(List<LogLine> lines) {
    if (!mounted || lines.isEmpty) return;
    _appended += lines.length;
    setState(() => _lines = [..._lines, ...lines]);
    _pillLiveChanged();
    // Round 9 item 1b: when the agent's reply text first arrives on home,
    // open straight to the full scrollable message (unless already expanded
    // for this turn, or the user is browsing history/viewer).
    if (_activeSession == null &&
        _agent.activity.value.state.working &&
        _blob != _Blob.history &&
        _blob != _Blob.viewer &&
        _autoExpandedRun != _agentRuns &&
        lines.any(
          (l) => l.kind == LineKind.output && l.text.trim().isNotEmpty,
        )) {
      _autoExpandedRun = _agentRuns;
      _openFull();
    }
  }

  /// The rail tab: blobs spring out of it ([RailBlob] follows this link).
  final _railLink = LayerLink();

  /// Days with calendar events, for the home calendar's dots (none without a
  /// platform that can tell). Asked for only when the calendar page is shown.
  late final _CalendarDots? _calendarDots =
      widget.platform is CalendarEventsPlatform
      ? _CalendarDots(
          (widget.platform as CalendarEventsPlatform).calendarEventDays,
        )
      : null;

  /// ram / cpu / storage in the rail, read only while the launcher is in front.
  late final RailUsage _usage = RailUsage(
    () async => widget.platform?.systemUsage(),
  );

  /// Which blob is out of the rail, and whether it is opening (or closing).
  _Blob _blob = _Blob.none;
  bool _blobOpen = false;
  Timer? _blobTimer;

  /// Text selection owns an overlay anchored in global coordinates. The rail
  /// target is intentionally replaced during a tab flight, so unmount it for
  /// that short interval instead of leaving an overlay attached to a zero-size
  /// follower.
  bool _viewerSelectionEnabled = true;
  Timer? _viewerSelectionTimer;

  void _pauseViewerSelection() {
    _viewerSelectionTimer?.cancel();
    _viewerSelectionEnabled = false;
    _viewerSelectionTimer = Timer(tabFlight, () {
      if (mounted && _activeSession == null) {
        setState(() => _viewerSelectionEnabled = true);
      }
    });
  }

  /// The owner opened the blob (a tap on the rail or the status bar): it
  /// stays until closed, in a terminal tab too, and a tap outside closes it.
  bool _blobByTap = false;

  /// The agent's latest activity, kept after the run ends (a tap on the rail
  /// shows it while the agent is idle), and what it said with it.
  AgentActivity? _lastActivity;
  List<LogLine> _lastAnswer = const [];

  /// A terminal tab is in front and the agent works (or just finished): its
  /// status is one line at the rail ([AgentStatusBar]), not the blob.
  bool _statusBar = false;
  Timer? _statusBarTimer;

  /// How long a finished run stays on the status bar in a terminal tab.
  static const statusBarDoneHold = Duration(seconds: 4);

  /// What `phone show` put in the viewer blob: the agent's canvas, which
  /// each show appends to while it is open.
  CanvasDoc? _viewing;
  int _viewingRevision = 0;
  int? _viewingFocus;
  CanvasHistoryStore? _canvasStore;
  List<CanvasHistoryEntry> _canvasHistory = const [];
  List<String> _canvasEvents = const [];

  /// The viewer shows a canvas reopened from history (a new show starts afresh).
  bool _viewingFromHistory = false;

  /// What the over-app card's history list showed, by row (a tap names one).
  List<HistoryItem> _pillItems = const [];

  /// The agent answered while the launcher was behind another app and the
  /// answer wasn't shown there: back home, it opens in full (as it does
  /// when it arrives on home).
  bool _unseenReply = false;

  /// The run whose answer was already handled while away (shown over the
  /// app, or kept for home).
  int _awayRun = -1;

  /// History or the viewer is open: other blobs (a notice, the agent's) wait.
  bool get _blobPinned =>
      (_blob == _Blob.history ||
          _blob == _Blob.viewer ||
          _blob == _Blob.full) &&
      _blobOpen;

  /// The full message open in the viewer: a command entry (its command line
  /// finds it again as it grows), or null for the agent's current/last answer.
  FeedEntry? _fullEntry;

  /// Key for the history blob navigator (scroll preservation, swipe-right & system back).
  final _historyKey = GlobalKey<HistoryBlobNavigatorState>();
  bool _historyDetailOpen = false;

  /// Measured height of the compact home blob's body, so HomeSurface reserves
  /// space above the rail and pinned icons never overlap it (round 9 item 2).
  double _compactBlobHeight = 64.0;

  bool get _reserveCompactBlobSpace =>
      _activeSession == null &&
      _blobOpen &&
      (_blob == _Blob.agent || _blob == _Blob.command) &&
      !_searchActive;

  void _onCompactBlobHeight(double h) {
    if (!mounted || h <= 0 || (h - _compactBlobHeight).abs() < 1.0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (h - _compactBlobHeight).abs() >= 1.0) {
        setState(() => _compactBlobHeight = h);
      }
    });
  }

  /// Opens the full message of [entry] (or of the agent's answer) in the
  /// viewer, out of the same blob.
  void _openFull({FeedEntry? entry}) {
    if (!mounted) return;
    _fullEntry = entry;
    _showBlob(_Blob.full);
  }

  /// Dismisses the expanded full-message blob: on home for the agent's reply,
  /// returns to the compact one-line state on the rail (round 9 item 1b);
  /// otherwise closes the blob completely.
  void _dismissFull() {
    if (_blob == _Blob.full &&
        _blobOpen &&
        _fullEntry == null &&
        _activeSession == null) {
      if (!_agent.activity.value.state.working) _autoExpandedRun = _agentRuns;
      _showBlob(_Blob.agent, byTap: false);
      return;
    }
    _closeBlob();
  }

  /// Stops a running agent turn (or active activity) and shows "stopped".
  void _stopRunning() {
    _agent.stopTurn();
  }

  /// A tap on the blob itself.
  /// Round 9 item 1: tapping the agent blob in ANY non-idle state (working,
  /// done, needs you, failed, stopped, or reopened last activity) opens the
  /// full message right there. A running or cut-off command blob opens its
  /// full output; a short finished command closes on tap.
  void _tapBlob() {
    switch (_blob) {
      case _Blob.agent:
        final current = _agent.activity.value;
        final a = current.state != ActivityState.idle
            ? current
            : _lastActivity ?? AgentActivity.idle;
        if (a.state != ActivityState.idle) {
          _openFull();
          return;
        }
      case _Blob.command:
        final entry = _notice != null
            ? FeedEntry(null, [_notice!])
            : feedEntries(_lines).lastOrNull;
        if (entry != null && (_cutOff(entry) || entry.output.length > 2)) {
          _openFull(entry: entry);
          return;
        }
      default:
    }
    _closeBlob();
  }

  /// The command blob shows the command in one row and one output line in
  /// at most two: longer ones are cut.
  static bool _cutOff(FeedEntry e) =>
      (e.command?.text.length ?? 0) > 34 ||
      (e.output.length == 1 &&
          (e.output.single.text.contains('\n') ||
              e.output.single.text.length > 70));

  /// The viewer's content for [_Blob.full], from the log as it is now.
  Widget _fullContent(BuildContext context) {
    final entries = feedEntries(_lines);
    final saved = _fullEntry;
    if (saved == null) {
      // The agent's answer: the run's entry (the last one), live.
      final current = _agent.activity.value;
      final a = current.state != ActivityState.idle
          ? current
          : _lastActivity ?? AgentActivity.idle;
      final run = _runCommand;
      final entry = run == null
          ? entries.lastOrNull
          : entries.where((e) => identical(e.command, run)).lastOrNull;
      final entryLines = entry?.output ?? const <LogLine>[];
      final text = entry == null ? '' : entryText(entry);
      final hasText = text.trim().isNotEmpty;
      final display = hasText
          ? text
          : (a.detail.isEmpty ? (a.title.isEmpty ? '…' : a.title) : a.detail);
      final title = a.state.working && a.detail.isNotEmpty
          ? '${a.title} · ${a.detail}'
          : a.title;
      return AgentViewer(
        key: const ValueKey('blob-full-agent'),
        content: AgentViewerContent.text(
          display,
          title: title,
          lines: hasText ? entryLines : null,
        ),
        leading: ActivityGlyph(a.state, size: 14),
        follow: a.state.working,
        onStop: a.state.working ? _stopRunning : null,
        // Room for the question under it.
        heightFraction: _ask == null ? AgentViewer.maxHeightFraction : 0.38,
        selectionEnabled: _viewerSelectionEnabled,
      );
    }
    final cmd = saved.command;
    final entry = cmd == null
        ? saved
        : entries.lastWhere(
            (e) => identical(e.command, cmd),
            orElse: () => saved,
          );
    final live =
        _agent.busy &&
        identical(entry.command, entries.lastOrNull?.command) &&
        cmd != null;
    final title = cmd == null
        ? 'output'
        : commandTitle(cmd.text);
    final text = entryText(entry);
    final hasText = text.trim().isNotEmpty;
    final structured = <LogLine>[
      if (cmd != null) LogLine(title, LineKind.command),
      ...entry.output,
    ];
    return AgentViewer(
      key: const ValueKey('blob-full-entry'),
      content: AgentViewerContent.text(
        hasText ? text : (live ? '…' : '(no output)'),
        title: title,
        lines: hasText ? structured : null,
      ),
      leading: ActivityGlyph(
        live
            ? ActivityState.running
            : entry.failed
            ? ActivityState.failed
            : ActivityState.done,
        size: 14,
      ),
      follow: live,
      onStop: live ? _stopRunning : null,
      selectionEnabled: _viewerSelectionEnabled,
    );
  }

  /// A line of the launcher's own (setup progress, why the phone didn't lock)
  /// shown in the command blob as its own entry; the next command clears it.
  LogLine? _notice;

  /// A `phone ask` shown under the agent's latest message (home in front);
  /// over another app it is the pill instead (Android moves it).
  InlineAsk? _ask;

  InlineAskPlatform? get _askPlatform => widget.platform is InlineAskPlatform
      ? widget.platform as InlineAskPlatform
      : null;

  void _askArrived(InlineAsk ask) {
    if (!mounted || _askPlatform == null) return;
    final fresh = _ask?.token != ask.token;
    setState(() => _ask = ask);
    _showAskBlob();
    // As the pill did: only a plain typed answer takes the keyboard at once.
    if (fresh &&
        ask.kind == InlineAskKind.text &&
        !ask.pictures &&
        _activeSession == null) {
      _focus.requestFocus();
    }
  }

  void _askEnded(String token) {
    if (!mounted || _ask?.token != token) return;
    setState(() => _ask = null);
  }

  /// The agent's blob (or its open full message) with the question under it.
  void _showAskBlob() {
    if (_blobOpen &&
        (_blob == _Blob.agent || (_blob == _Blob.full && _fullEntry == null))) {
      setState(() {});
      return;
    }
    _showBlob(_Blob.agent, byTap: true);
  }

  /// The question card for the blob, or null when none is live.
  Widget? _askCard() {
    final ask = _ask;
    final platform = _askPlatform;
    if (ask == null || platform == null) return null;
    return GestureDetector(
      // Taps on the card are the card's; they don't open the full message.
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: AgentQuestionCard(
        key: ValueKey('ask-${ask.token}'),
        ask: ask,
        platform: platform,
        description: () => _controller.text,
        onType: _activeSession == null ? null : () => _selectLauncher(),
        onAnswered: () {
          if (!mounted) return;
          setState(() {
            if (ask.pictures) _clearSearch();
            if (identical(_ask, ask)) _ask = null;
          });
        },
      ),
    );
  }

  /// A line typed in the prompt while a question waits: its answer, when it answers it.
  bool _answerAskTyped(String line) {
    final ask = _ask;
    final platform = _askPlatform;
    if (ask == null || platform == null) return false;
    final answer = ask.typedAnswer(line);
    if (answer == null) return false;
    unawaited(platform.answerInlineAsk(ask.token, answer));
    setState(() {
      _ask = null;
      _clearSearch();
    });
    return true;
  }

  /// Logs [line] (the history keeps it) and shows it in the command blob;
  /// [replace] redraws the last line in place (a progress bar).
  void _showNotice(LogLine line, {bool replace = false, Duration? hold}) {
    if (!mounted) return;
    setState(() {
      _lines = [
        ...(replace && _lines.isNotEmpty && !isRunStart(_lines.last)
            ? _lines.take(_lines.length - 1)
            : _lines),
        line,
      ].toList();
      _notice = line;
    });
    if (!_blobPinned) _showBlob(_Blob.command, hold: hold);
  }

  /// Shows [kind] over the rail; [hold] closes it again after that long
  /// (done, a short command answer); without one it stays until tapped.
  void _showBlob(_Blob kind, {Duration? hold, bool byTap = false}) {
    _blobTimer?.cancel();
    _blobTimer = null;
    if (!mounted) return;
    setState(() {
      _blob = kind;
      _blobOpen = true;
      _blobByTap = byTap;
    });
    if (hold != null) _blobTimer = Timer(hold, _closeBlob);
  }

  void _closeBlob() {
    _blobTimer?.cancel();
    _blobTimer = null;
    if (!mounted || !_blobOpen) return;
    setState(() => _blobOpen = false);
  }

  void _blobClosed() {
    if (!mounted || _blobOpen) return;
    final was = _blob;
    final wasLiveAnswer = was == _Blob.full && _fullEntry == null;
    setState(() {
      _blob = _Blob.none;
      _notice = null;
      _viewing = null;
      _fullEntry = null;
      _historyDetailOpen = false;
    });
    // A finished agent run, once seen, doesn't come back (the rail still
    // shows it as the last activity). Closed by a move to a terminal tab, it
    // stays on the status bar there.
    if ((was == _Blob.agent || wasLiveAnswer) &&
        !_agent.activity.value.state.working) {
      if (_blobByTap) _hideStatusBar();
      if (!_statusBar) _agent.clearActivity();
    }
    // The viewer covered a run still going: it comes back as it would have
    // (the blob on home, the status bar in a terminal tab).
    if (was == _Blob.viewer && _agent.activity.value.state.working)
      _activityChanged();
  }

  /// The agent's lines for this run: what it said, without its tool lines.
  List<LogLine> _agentAnswer() {
    final entries = feedEntries(_lines);
    if (entries.isEmpty) return const [];
    return entries.last.output
        .where((l) => l.kind != LineKind.command)
        .toList();
  }

  /// The last command's output in the command blob: a short answer shrinks
  /// back by itself; errors and long output wait for a tap.
  void _showCommandOutput() {
    if (_blobPinned) {
      setState(() {});
      return;
    }
    final entry = feedEntries(_lines).lastOrNull;
    if (entry == null) return;
    final failed = entry.failed;
    _showBlob(
      _Blob.command,
      hold: failed || entry.output.length > 2
          ? null
          : const Duration(milliseconds: 2500),
    );
  }

  /// Counts agent runs (activity leaving idle), so a command can tell whether
  /// the agent answered it (its own blob) or only printed lines.
  int _agentRuns = 0;

  /// The run that already auto-expanded to [_Blob.full] on home (item 1b), so
  /// collapsing it back to compact stays compact for the rest of that run.
  int _autoExpandedRun = -1;

  /// The typed line the agent's current (or last) run answers.
  LogLine? _runCommand;
  ActivityState _lastState = ActivityState.idle;

  void _activityChanged() {
    if (!mounted) return;
    _pillLiveChanged();
    final a = _agent.activity.value;
    final newRun =
        (_lastState == ActivityState.idle && a.state != ActivityState.idle) ||
        (a.state.working && !_lastState.working);
    if (newRun) {
      _agentRuns++;
      _runCommand = feedEntries(_lines).lastOrNull?.command;
    }
    _lastState = a.state;
    if (a.state == ActivityState.idle) {
      if (_lastActivity?.state == ActivityState.done)
        _lastAnswer = _agentAnswer();
      if (_blob == _Blob.agent && !_blobByTap && _ask == null) _closeBlob();
      _hideStatusBar();
      return;
    }
    _lastActivity = a;
    if (a.state == ActivityState.done) _lastAnswer = _agentAnswer();
    final answered =
        (a.state == ActivityState.done ||
            a.state == ActivityState.needsYou ||
            a.state == ActivityState.failed) &&
        a.title != 'stopped';
    // Answered while another app is in front: over it (voice on), or in
    // full once home again.
    if (answered && !_launcherResumed && _awayRun != _agentRuns) {
      _awayRun = _agentRuns;
      unawaited(_replyArrivedAway());
    }
    if (_blob == _Blob.history || _blob == _Blob.viewer) {
      setState(() {});
      return;
    }
    // Keep an already-open full message updating during the same run; a brand
    // new turn starting while an old finished reply is open folds back to the
    // new turn's compact status until the new reply arrives.
    if (_blob == _Blob.full && _blobOpen) {
      if (newRun &&
          a.state.working &&
          _fullEntry == null &&
          _activeSession == null) {
        _showBlob(_Blob.agent);
      } else {
        setState(() {});
      }
      return;
    }
    // A terminal tab in front: one line at the rail, no blob springing over
    // the terminal (round 5); the blob the owner opened follows the agent.
    if (_activeSession != null) {
      if (_blob == _Blob.agent && _blobOpen) {
        setState(() {});
      } else {
        _showStatusBar(
          hold: a.state == ActivityState.done ? statusBarDoneHold : null,
        );
      }
      return;
    }
    // Round 9 item 1b: when the agent's reply arrives on home (done, needs you,
    // or failed, not manually stopped), open straight to the full scrollable
    // message with no auto-collapse timer.
    final finishedReply =
        (a.state == ActivityState.done ||
            a.state == ActivityState.needsYou ||
            a.state == ActivityState.failed) &&
        a.title != 'stopped';
    if (finishedReply && _autoExpandedRun != _agentRuns) {
      _autoExpandedRun = _agentRuns;
      _openFull();
      return;
    }
    _showBlob(_Blob.agent);
  }

  void _showStatusBar({Duration? hold}) {
    _statusBarTimer?.cancel();
    _statusBarTimer = null;
    if (!mounted) return;
    setState(() => _statusBar = true);
    if (hold != null) _statusBarTimer = Timer(hold, _hideStatusBar);
  }

  void _hideStatusBar() {
    _statusBarTimer?.cancel();
    _statusBarTimer = null;
    if (!mounted || !_statusBar) return;
    setState(() => _statusBar = false);
  }

  /// The status bar shows over the rail now (a terminal tab, nothing open).
  bool get _statusBarShown =>
      _statusBar &&
      _activeSession != null &&
      _lastActivity != null &&
      !(_blob != _Blob.none && _blobOpen);

  /// Home and a terminal tab swapped: home springs the agent's blob open by
  /// itself; a terminal tab folds it into the status bar.
  void _agentViewChanged(bool home) {
    if (!mounted) return;
    final s = _agent.activity.value.state;
    final live = s.working || s.sticky;
    if (home) {
      _hideStatusBar();
      if (live && !_blobOpen) _showBlob(_Blob.agent);
    } else {
      if (live) _showStatusBar();
      if (_blob == _Blob.agent && _blobOpen && !_blobByTap && _ask == null)
        _closeBlob();
    }
  }

  /// A tap on the rail (or the status bar): the agent's blob with what it is
  /// doing now, or the last thing it did when idle. With a blob out, the tap
  /// closes it. Never a jump to a tab (tabs change by swiping).
  void _tapRail() {
    if (_blob != _Blob.none && _blobOpen) {
      _closeBlob();
      return;
    }
    // Seen: a finished, needs-you or failed line doesn't come back.
    if (!_agent.activity.value.state.working) _hideStatusBar();
    _showBlob(_Blob.agent, byTap: true);
  }

  void _toggleHistory() {
    if (_blob == _Blob.history && _blobOpen) {
      _closeBlob();
    } else {
      _showBlob(_Blob.history);
    }
  }

  /// Opens the history blob explicitly (used when returning from the over-app pill).
  void _openHistory() {
    if (!mounted) return;
    if (_settingsSheetOpen) {
      _settingsSheetOpen = false;
      uiNavigatorOf(context, rootNavigator: true).pop();
    }
    _leaveEditMode();
    _showBlob(_Blob.history);
  }

  /// `phone show`: the viewer opens out of the rail tab (home or a terminal tab).
  void _showViewer(String event) {
    if (!mounted) return;
    final update = CanvasUpdate.fromEvent(event);
    if (update == null) return;
    if (_settingsSheetOpen) {
      _settingsSheetOpen = false;
      uiNavigatorOf(context, rootNavigator: true).pop();
    }
    _leaveEditMode();
    final open =
        _blob == _Blob.viewer &&
        _blobOpen &&
        _viewing != null &&
        !_viewingFromHistory;
    _viewingFromHistory = false;
    final doc = open ? _viewing! : CanvasDoc();
    _viewingFocus = doc.apply(update, open: open);
    _viewingRevision++;
    _viewing = doc;
    final title = update.title.isNotEmpty
        ? update.title
        : (doc.title.isNotEmpty ? doc.title : 'canvas');
    final appends = !(update.fresh || !open);
    _canvasEvents = appends ? [..._canvasEvents, event] : [event];
    // One row per canvas: a show that adds to the open one updates its row.
    final head = _canvasHistory.firstOrNull;
    _canvasHistory = appends && head != null && !head.overApp
        ? [
            head.withEvents(_canvasEvents, title: title),
            ..._canvasHistory.skip(1),
          ]
        : [
            CanvasHistoryEntry(
              events: _canvasEvents,
              title: title,
              time: DateTime.now(),
              after: _lastCommandLine(),
              afterTime: logLineTime(_lastCommandLine()),
            ),
            ..._canvasHistory,
          ].take(CanvasHistoryStore.maxEntries).toList();
    _saveCanvasHistory();
    if (open) {
      setState(() {});
    } else {
      _showBlob(_Blob.viewer);
    }
  }

  void _openCanvasHistory(CanvasHistoryEntry entry) {
    final doc = CanvasDoc();
    for (final event in entry.events) {
      final update = CanvasUpdate.fromEvent(event);
      if (update != null) doc.apply(update, open: doc.blocks.isNotEmpty);
    }
    if (doc.blocks.isEmpty) return;
    setState(() {
      _viewing = doc;
      _viewingFocus = 0;
      _viewingRevision++;
      _viewingFromHistory = true;
    });
    _showBlob(_Blob.viewer);
  }

  /// The latest typed line now (a canvas shown now is listed after its entry).
  LogLine? _lastCommandLine() => feedEntries(_lines)
      .lastWhere(
        (e) => e.command != null,
        orElse: () => FeedEntry(null, const []),
      )
      .command;

  void _saveCanvasHistory() {
    final store = _canvasStore;
    if (store != null) unawaited(store.save(_canvasHistory));
  }

  /// A `phone show` over another app ([raw]: its event, `+` first when it
  /// added to the canvas open there): into the history like one on home.
  void _recordCanvas(String raw) {
    final added = raw.startsWith('+');
    final event = added ? raw.substring(1) : raw;
    final update = CanvasUpdate.fromEvent(event);
    if (update == null || !mounted) return;
    final head = _canvasHistory.firstOrNull;
    setState(() {
      _canvasHistory = added && head != null && head.overApp
          ? [
              head.withEvents([
                ...head.events,
                event,
              ], title: update.title.isNotEmpty ? update.title : head.title),
              ..._canvasHistory.skip(1),
            ]
          : [
              CanvasHistoryEntry(
                events: [event],
                title: update.title.isNotEmpty ? update.title : 'canvas',
                time: DateTime.now(),
                after: _lastCommandLine(),
                afterTime: logLineTime(_lastCommandLine()),
                overApp: true,
              ),
              ..._canvasHistory,
            ].take(CanvasHistoryStore.maxEntries).toList();
    });
    _saveCanvasHistory();
  }

  OverAppPillPlatform? get _pillPlatform {
    final p = widget.platform;
    return p is OverAppPillPlatform ? p as OverAppPillPlatform : null;
  }

  /// Long press on the pill over another app: history in a card out of the
  /// pill there (the rows the home history lists, in the same order).
  Future<void> _pillHistory() async {
    final p = _pillPlatform;
    if (p == null) {
      _openHistory();
      return;
    }
    final shown = await p.pillHistory(_pillRows());
    // The launcher came to the front meanwhile: its own history.
    if (!shown && mounted && _launcherResumed) _openHistory();
  }

  /// The rows the home history lists, in the same order, for the over-app
  /// list (and the items they open, kept in [_pillItems]).
  List<Map<String, Object?>> _pillRows() {
    final entries = feedEntries(_lines);
    final items = historyItems(entries, _canvasHistory);
    final entryCount = items.whereType<HistoryEntryItem>().length;
    _pillItems = items;
    return [
      for (final item in items)
        switch (item) {
          HistoryCanvasItem(:final canvas) => {
            'kind': 'canvas',
            'title': canvas.title,
            'subtitle': canvasHistorySubtitle(canvas, _now),
          },
          HistoryEntryItem(:final entry, :final index) => {
            'kind': 'entry',
            'title': historyEntryTitle(entry),
            'subtitle': [
              ?historyEntryTime(entry, _now),
              if (entry.summary.isNotEmpty) entry.summary,
            ].join(' · '),
            'state': _agent.busy && index == entryCount - 1
                ? 'running'
                : entry.failed
                ? 'failed'
                : 'done',
          },
        },
    ];
  }

  /// A row of the over-app history list tapped: it opens in the card, as a
  /// row opens in the home history.
  Future<void> _pillHistoryOpen(int? index) async {
    final p = _pillPlatform;
    if (p == null || index == null || index < 0 || index >= _pillItems.length)
      return;
    switch (_pillItems[index]) {
      case HistoryCanvasItem(:final canvas):
        await p.pillShowCanvas(canvas.events, canvas.title);
      case HistoryEntryItem(entry: final saved):
        final (title, text, live) = _pillEntry(saved);
        _pillLive = null;
        final shown = await p.pillShowText(
          title: title,
          text: text,
          detail: true,
          live: live,
        );
        // Still running: it grows there as it does in the home history.
        if (shown && live) _pillLive = saved;
    }
  }

  /// A history entry as the card shows it, from the log as it is now: its
  /// title, text, and whether it is still running (as home's history detail).
  (String, String, bool) _pillEntry(FeedEntry saved) {
    final cmd = saved.command;
    final entries = feedEntries(_lines);
    final entry = cmd == null
        ? saved
        : entries.lastWhere(
            (e) => identical(e.command, cmd),
            orElse: () => saved,
          );
    final live =
        _agent.busy &&
        cmd != null &&
        identical(entry.command, entries.lastOrNull?.command);
    final title = cmd == null
        ? 'output'
        : commandTitle(cmd.text);
    final text = entryText(entry);
    return (title, text.trim().isEmpty && live ? '…' : text, live);
  }

  /// A running entry opened from the over-app history: its text goes to the
  /// card again as the log grows, until it finishes or the card shows
  /// something else.
  FeedEntry? _pillLive;
  Timer? _pillLiveTimer;

  void _pillLiveChanged() {
    if (_pillLive == null || _pillLiveTimer != null) return;
    _pillLiveTimer = Timer(const Duration(milliseconds: 250), () {
      _pillLiveTimer = null;
      unawaited(_pushPillLive());
    });
  }

  Future<void> _pushPillLive() async {
    final saved = _pillLive;
    final p = _pillPlatform;
    if (saved == null || p == null || !mounted) return;
    final (title, text, live) = _pillEntry(saved);
    final still = await p.pillUpdateText(title: title, text: text, live: live);
    if ((!still || !live) && identical(_pillLive, saved)) _pillLive = null;
    // It finished: the list behind it no longer shows it running.
    if (still && !live && mounted) await p.pillHistoryRows(_pillRows());
  }

  /// The agent's current (or last) message as the full view shows it: its
  /// title and text.
  (String, String) _agentFullText() {
    final current = _agent.activity.value;
    final a = current.state != ActivityState.idle
        ? current
        : _lastActivity ?? AgentActivity.idle;
    final entries = feedEntries(_lines);
    final run = _runCommand;
    final entry = run == null
        ? entries.lastOrNull
        : entries.where((e) => identical(e.command, run)).lastOrNull;
    final text = entry == null ? '' : entryText(entry);
    final display = text.trim().isNotEmpty
        ? text
        : (a.detail.isEmpty ? (a.title.isEmpty ? '…' : a.title) : a.detail);
    final title = a.state.working && a.detail.isNotEmpty
        ? '${a.title} · ${a.detail}'
        : a.title;
    return (title, display);
  }

  /// A tap on the open over-app card: the agent's message in full, out of
  /// the pill there (as a tap on the home blob opens it).
  Future<void> _pillFull() async {
    final p = _pillPlatform;
    if (p == null) return;
    final (title, text) = _agentFullText();
    if (!await p.pillShowText(title: title, text: text)) return;
    _unseenReply = false;
    _awayAnswerShown = true;
  }

  /// The side button's long press with the screen on and unlocked, and the
  /// ready pill it brings up over another app (voice off): a request typed
  /// there goes to the home agent as one typed in the home bar; its mic turns
  /// voice on (the platform presses the voice button, so this only stops
  /// being ready); put away, it goes.
  void _readyPillEvent(String event) {
    final pill = _pill;
    if (event == 'assistReady') pill?.summon();
    if (event == 'assistReady:home') _assistAtHome();
    if (event == 'voicePill:dismiss') pill?.putAway();
    if (event == 'screenOff') pill?.dismissReady();
    if (event == 'voicePill:cardClosed') _awayCardClosed();
    // Unlocked: an answer that came meanwhile shows over the app in front
    // (unless it is home, which starts first).
    if (event == 'screenOn' && (pill?.answering ?? false)) {
      Timer(const Duration(milliseconds: 700), () => unawaited(_showAwayAnswer()));
    }
    if (event.startsWith(_historyAtPrefix)) {
      _openAnswerEntry(int.tryParse(event.substring(_historyAtPrefix.length)));
    }
    if (event == 'voiceTrigger') pill?.readyGivesWayToVoice();
    if (event.startsWith(_pillSendPrefix)) {
      final text = event.substring(_pillSendPrefix.length).trim();
      if (text.isNotEmpty) unawaited(_submit(text, false, true));
    }
  }

  static const _pillSendPrefix = 'voicePill:send:';
  static const _historyAtPrefix = 'voicePill:historyAt:';

  /// Runs [body], a request typed at home with voice off (or a photo sent
  /// from there): while it runs the pill comes up over any app that takes the
  /// front, and its answer opens there (see [VoicePillSync.auto]).
  Future<String?> _homeRun(Future<String?> Function() body) async {
    final pill = _pill;
    // One is running already: this one is turned away ("still answering").
    if (pill == null || pill.running || _agent.voiceOn) return body();
    final runs = _agentRuns;
    pill.runStarted();
    var answered = false;
    String? reply;
    try {
      reply = await body();
      final a = _agent.activity.value;
      answered =
          _agentRuns != runs &&
          (a.state == ActivityState.done || a.state == ActivityState.failed) &&
          a.title != 'stopped';
      return reply;
    } finally {
      if (mounted &&
          pill.runEnded(away: !_launcherResumed, answered: answered)) {
        final (title, text) = _agentFullText();
        final command = _runCommand;
        _awayAnswer = (
          title: title,
          text: text,
          // The card shows the whole turn; a notification only what was said.
          reply: (reply ?? '').trim().isNotEmpty
              ? reply!.trim()
              : _agent.activity.value.detail,
          request: command?.text ?? '',
          at: command == null ? null : stampLogLine(command),
        );
        _awayAnswerShown = false;
        unawaited(_showAwayAnswer());
      }
    }
  }

  /// The last typed request's answer that came with the launcher away.
  ({String title, String text, String reply, String request, DateTime? at})?
  _awayAnswer;

  /// It (or the agent's full message) opened over the app in front.
  bool _awayAnswerShown = false;
  bool _awayAnswerCall = false;
  bool _awayAnswerAgain = false;

  /// Brings [_awayAnswer] over the app in front; asked again when a card
  /// there closes, the phone is unlocked or the launcher goes behind.
  Future<void> _showAwayAnswer() async {
    final pill = _pill;
    final platform = widget.platform;
    final answer = _awayAnswer;
    if (!mounted ||
        pill == null ||
        !pill.answering ||
        _awayAnswerShown ||
        answer == null) {
      return;
    }
    if (platform is! AutoPillPlatform) {
      pill.answerSeen();
      return;
    }
    if (_awayAnswerCall) {
      _awayAnswerAgain = true;
      return;
    }
    _awayAnswerCall = true;
    _awayAnswerAgain = false;
    final outcome = await (platform as AutoPillPlatform).pillAnswer(
      title: answer.title,
      text: answer.text,
      reply: answer.reply,
      request: answer.request,
      at: answer.at,
    );
    _awayAnswerCall = false;
    // A newer request took over meanwhile.
    if (!mounted) return;
    if (!identical(answer, _awayAnswer)) {
      if (_awayAnswerAgain) unawaited(_showAwayAnswer());
      return;
    }
    switch (outcome) {
      case 'shown':
        _awayAnswerShown = true;
        if (!_launcherResumed) _unseenReply = false;
      case 'notified':
        // Not seen yet: home still opens it.
        pill.answerSeen();
      default:
        if (_awayAnswerAgain) unawaited(_showAwayAnswer());
    }
  }

  /// The card over the app in front closed: the answer was seen and the pill
  /// goes, or it waited for that card.
  void _awayCardClosed() {
    if (!(_pill?.answering ?? false)) return;
    if (_awayAnswerShown) {
      _pill?.answerSeen();
    } else {
      unawaited(_showAwayAnswer());
    }
  }

  /// The answer's notification tapped: the history opens on its request,
  /// logged at [at] (microseconds).
  void _openAnswerEntry(int? at) {
    if (!mounted) return;
    _unseenReply = false;
    if (_activeTerminal != null) _selectLauncher(focus: false);
    final entry = feedEntries(_lines).reversed
        .where((e) => logLineTime(e.command)?.microsecondsSinceEpoch == at)
        .firstOrNull;
    if (entry == null) {
      _openHistory();
    } else {
      _openHistoryAt(entry);
    }
  }

  /// The side button with the launcher in front: the home bar takes the
  /// request, focused with the keyboard up (its mic is right there).
  void _assistAtHome() {
    if (!mounted) return;
    if (_editMode) _leaveEditMode();
    _selectLauncher();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
    });
  }

  /// The agent answered while another app is in front. With voice on (or the
  /// ready pill up), the answer opens in full out of the pill over that app,
  /// as on home; otherwise (or when that can't show) it waits for home.
  Future<void> _replyArrivedAway() async {
    _unseenReply = true;
    final p = _pillPlatform;
    if (p == null || !(_agent.voiceOn || (_pill?.ready ?? false))) return;
    final (title, text) = _agentFullText();
    final shown = await p.pillShowText(title: title, text: text, reply: true);
    if (shown && !_launcherResumed) _unseenReply = false;
  }

  /// Back home with an answer not seen yet: it opens in full, as when it
  /// arrives on home (not over history or a canvas the user opened).
  void _showUnseenReply() {
    if (!mounted || _activeSession != null) return;
    if (_blobOpen && (_blob == _Blob.history || _blob == _Blob.viewer)) return;
    _fullEntry = null;
    _showBlob(_Blob.full);
  }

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
    // A given store is there from the start (the default one's place is
    // known only once the terminals' store is).
    final home = widget.homeHistoryStore;
    if (home != null) {
      _homeStore = home;
      unawaited(_loadHomeHistory(home));
    }
    final canvases = widget.canvasHistoryStore;
    if (canvases != null) {
      _canvasStore = canvases;
      unawaited(_loadCanvasHistory(canvases));
    }
    _notices.addListener(_noticesChanged);
    widget.shell.notices = _notices;
    if (widget.homeNoticeStore case final notices?) {
      _notices.store = notices;
      unawaited(_loadNotices());
    }
    widget.updates?.available.addListener(_updatesChanged);
    _controller.addListener(() {
      if (_controller.text == _promptNow) return;
      _promptBefore = _promptNow;
      _promptNow = _controller.text;
    });
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTouch;
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_onFocus);
    _agent.activity.addListener(_activityChanged);
    _pill?.sync();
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
      if (!mounted) return;
      setState(() {
        // The app list may have changed (an install): redo an open search.
        if (_searchActive && _controller.text.trim().isNotEmpty) {
          _appResults = widget.shell.searchApps(_controller.text);
        }
      });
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
        if (event == 'voicePill:history') _openHistory();
        if (event == 'voicePill:historyOverApp') unawaited(_pillHistory());
        if (event.startsWith('voicePill:historyOpen:'))
          unawaited(
            _pillHistoryOpen(
              int.tryParse(event.substring('voicePill:historyOpen:'.length)),
            ),
          );
        if (event == 'voicePill:full') unawaited(_pillFull());
        _readyPillEvent(event);
        if (event.startsWith(agentShowRecordPrefix))
          _recordCanvas(event.substring(agentShowRecordPrefix.length));
        if (event.startsWith(CanvasUpdate.eventPrefix)) _showViewer(event);
        if (event.startsWith(InlineAsk.showPrefix)) {
          final ask = InlineAsk.parse(event);
          if (ask != null) _askArrived(ask);
        }
        final askEnded = InlineAsk.endToken(event);
        if (askEnded != null) _askEnded(askEnded);
        if (event == 'homePressed') {
          // Match tapping ~ only when a terminal tab is selected.
          if (_activeTerminal != null) _selectLauncher(focus: false);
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
          // In the command blob (the home log it used to print in is gone);
          // "ready" folds away, an error stays until tapped.
          _showNotice(
            line,
            replace: replace,
            hold: event == 'bootstrap:done' ? const Duration(seconds: 2) : null,
          );
        }
      });
      // Subscribed: events Android queued before the engine listened (the
      // pill's history intent, a phone show) were replayed to us above.
      if (platform is StartupEventsPlatform) {
        (platform as StartupEventsPlatform).endStartupReplay();
      }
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
    unawaited(_updateOnOpen());
  }

  bool _updateBusy = false;

  /// The launcher opened: "What's new" once after the version changed (into
  /// the canvas history like a `phone show`), then the hourly update check.
  Future<void> _updateOnOpen() async {
    final updates = widget.updates;
    if (updates == null || _updateBusy || !_launcherResumed) return;
    _updateBusy = true;
    try {
      final canvas = await updates.whatsNew();
      if (canvas != null && mounted) {
        final event = await updates.platform.markdownCanvasEvent(
          canvas.title,
          canvas.markdown,
        );
        if (event != null && mounted) _showViewer(event);
      }
      await updates.checkIfDue();
    } catch (_) {
    } finally {
      _updateBusy = false;
    }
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
    _pauseViewerSelection();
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
    _pauseViewerSelection();
    _activeTerminal = null;
    _modifier = _TerminalModifier.none;
    _promptAutofocus = focus;
    setState(() {});
    if (focus) _focus.requestFocus();
  }

  void _selectTerminal(int index, {bool focus = true}) {
    if (index < 0 || index >= _terminals.length) return;
    _pauseViewerSelection();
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
    // Past the last tab: a new one (the rail note).
    if (step == 1 && current == count - 1 && _terminals.length < 8) {
      unawaited(_openTerminal());
      return;
    }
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
    final keyboardUp =
        wasActive &&
        MediaQuery.viewInsetsOf(context).bottom > 0 &&
        _terminals[index].focus.hasFocus;
    final session = _terminals.removeAt(index);
    session.focus.removeListener(_onTerminalFocusChanged);
    session.dispose();
    _terminalsChanged();
    if (wasActive) {
      if (_terminals.isEmpty) {
        _selectLauncher(focus: true);
      } else {
        // Nearest remaining tab: left neighbour in the rail, else right (the tab that shifted into this slot).
        final next = index > 0 ? index - 1 : 0;
        _selectTerminal(next, focus: keyboardUp);
      }
      return;
    } else if (oldActive != null && index < oldActive) {
      _activeTerminal = oldActive - 1;
    }
    setState(() {});
  }

  void _setHomeCalendar(bool showCalendar) {
    if (widget.shell.settings.homeCalendar == showCalendar) return;
    unawaited(
      widget.shell.updateSettings(
        widget.shell.settings.copyWith(homeCalendar: showCalendar),
      ),
    );
  }

  void _setHomeAppPosition(String package, ({double x, double y})? pos) {
    final next = Map<String, ({double x, double y})>.of(
      widget.shell.settings.homeAppPositions,
    );
    if (pos == null) {
      if (next.remove(package) == null) return;
    } else {
      next[package] = pos;
    }
    unawaited(
      widget.shell.updateSettings(
        widget.shell.settings.copyWith(homeAppPositions: next),
      ),
    );
  }

  Future<void> _unpinHomeApp(String label) async {
    final match = widget.shell.settings.homeApps
        .map(parseHomeApp)
        .whereType<({int col, int row, String package, String label})>()
        .where((p) => p.label == label)
        .firstOrNull;
    if (match != null &&
        widget.shell.settings.homeAppPositions.containsKey(match.package)) {
      final next = Map<String, ({double x, double y})>.of(
        widget.shell.settings.homeAppPositions,
      )..remove(match.package);
      await widget.shell.updateSettings(
        widget.shell.settings.copyWith(homeAppPositions: next),
      );
    }
    _submit('home rm $label');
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
    if (_homeStore == null) {
      // First, so the history is back before the agent logs anything new.
      final slash = store.path.lastIndexOf('/');
      _homeStore = HomeHistoryStore(
        '${slash < 0 ? '.' : store.path.substring(0, slash)}/home-history/log.json',
      );
      unawaited(_loadHomeHistory(_homeStore!));
    }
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
    final parent = store.path.substring(0, store.path.lastIndexOf('/'));
    if (_notices.store == null) {
      _notices.store = HomeNoticeStore('$parent/home-notices/notices.json');
      unawaited(_loadNotices());
    }
    if (_canvasStore == null) {
      _canvasStore = CanvasHistoryStore('$parent/canvas-history/canvases.json');
      // Canvas history is UI convenience data, not startup state.  In
      // particular, do not make agent initialisation (and therefore voice)
      // wait for a filesystem read in the guest's mounted storage.
      unawaited(_loadCanvasHistory(_canvasStore!));
    }
    _saveTerminals();
    // A fresh start: whatever an earlier run left the service showing, it now
    // matches the tabs that exist.
    if (platform != null)
      unawaited(platform.setTerminalSessions(_terminals.length));
  }

  Future<void> _loadCanvasHistory(CanvasHistoryStore store) async {
    final history = await store.load();
    if (!mounted || !identical(_canvasStore, store)) return;
    // Canvases may have arrived while the file was being read (or before it
    // was known): they go on top of the saved ones, which are kept.
    final arrived = _canvasHistory.isNotEmpty;
    setState(
      () => _canvasHistory = mergeCanvasHistory(_canvasHistory, history),
    );
    if (arrived) _saveCanvasHistory();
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
      // Home in front: the ready pill over the app is done with, and an
      // answer waiting there is here.
      _pill
        ?..dismissReady()
        ..answerSeen();
      // Seen now: the answer that came while away is open in full.
      if (_unseenReply) {
        _unseenReply = false;
        _showUnseenReply();
      }
      // Back in front: the unlock event isn't sent when the screen comes back
      // within the lock's grace period, so this wakes the home chat too.
      unawaited(_agent.screenOn());
      // Re-post the "terminals running" notice: after notifications are
      // allowed (the prompt pauses the app) it shows only once posted again.
      if (_terminals.isNotEmpty)
        unawaited(widget.platform?.setTerminalSessions(_terminals.length));
      _calendarDots?.foreground = true;
      setState(() => _now = widget.clock());
      _scheduleClock();
      _refreshMusicState();
      unawaited(widget.shell.refreshApps());
      if (_ready) unawaited(_updateOnOpen());
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _launcherResumed = false;
      _calendarDots?.foreground = false;
      // Let go of the keyboard while leaving, so the frame Android shows on the
      // way back is the normal layout. Keeping it showed the keyboard layout
      // (collapsed header, raised glass cards) and then jumped: the Home flicker.
      _resetForHome();
    } else if (state == AppLifecycleState.paused) {
      _launcherResumed = false;
      // It came while the launcher was on its way behind.
      if (_pill?.answering ?? false) unawaited(_showAwayAnswer());
      // Events may change in another app meanwhile: the next visit asks again.
      _calendarDots
        ?..foreground = false
        ..markStale();
      _clock?.cancel();
      // Android may kill a paused app: save the tabs as they are now.
      _saveTerminals();
      _saveHomeHistory();
    }
  }

  /// Home state: keyboard down, no list open. Used when leaving the launcher
  /// and when Home is pressed while it is already in front.
  void _resetForHome() {
    // Coming back: nothing left out of the rail (but a waiting question, or
    // an answer that came while away, not seen yet).
    if (_unseenReply && _activeSession == null) {
      _showUnseenReply();
    } else if (_ask == null) {
      _closeBlob();
    } else {
      _showAskBlob();
    }
    if (_focus.hasFocus) _focus.unfocus();
    if (_settingsSheetOpen) {
      _settingsSheetOpen = false;
      uiNavigatorOf(context, rootNavigator: true).pop();
    }
    _leaveEditMode();
    if (!mounted) return;
    setState(() {});
    if (_pane != null ||
        _suggestions.isNotEmpty ||
        _appResults.isNotEmpty ||
        _searchActive ||
        _headerCollapsedForLog) {
      setState(() {
        _pane = null;
        _suggestions = [];
        _appResults = const [];
        _searchActive = false;
        _suggestionIndex = 0;
        _headerCollapsedForLog = false;
      });
    }
  }

  @override
  void dispose() {
    if (widget.shell.unblockGate == _unblockGate)
      widget.shell.unblockGate = null;
    if (identical(widget.shell.notices, _notices)) widget.shell.notices = null;
    _notices.removeListener(_noticesChanged);
    widget.updates?.available.removeListener(_updatesChanged);
    _musicHide?.cancel();
    _pillLiveTimer?.cancel();
    _saveTimer?.cancel();
    if (_homeSaveTimer?.isActive ?? false) _saveHomeHistory();
    WidgetsBinding.instance.removeObserver(this);
    _clock?.cancel();
    _changes?.cancel();
    _platformEvents?.cancel();
    _musicEvents?.cancel();
    _agent.removeListener(_agentChanged);
    _agent.activity.removeListener(_activityChanged);
    _pill?.dispose();
    _agent.dispose();
    _blobTimer?.cancel();
    _viewerSelectionTimer?.cancel();
    _statusBarTimer?.cancel();
    _usage.dispose();
    _calendarDots?.dispose();
    _controller.dispose();
    _focus.dispose();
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
    final hadApps = _appResults.isNotEmpty;
    setState(() => _search(value));
    // A blob out of the rail would cover the grid's lower rows.
    if (!hadApps && _appResults.isNotEmpty && _blob != _Blob.none) _closeBlob();
  }

  /// Command completions for [value] (the row above the prompt) and the apps
  /// it finds (the grid on home). Call inside setState.
  void _search(String value) {
    if (value.trim().isEmpty) {
      _searchActive = false;
      _suggestions = [];
      _appResults = const [];
      return;
    }
    _searchActive = true;
    _suggestions = [
      for (final s in widget.shell.suggest(value))
        if (s.package == null) s,
    ];
    _appResults = widget.shell.searchApps(value);
  }

  /// Clears the prompt and its completions and results (home grid back).
  void _clearSearch() {
    _controller.clear();
    _searchActive = false;
    _suggestions = [];
    _appResults = const [];
    _suggestionIndex = 0;
    _historyIndex = -1;
  }

  /// A tapped app in the search grid: open it, clear the search.
  void _launchResult(AppInfo app) {
    setState(_clearSearch);
    unawaited(widget.shell.launchPackage(app.package));
  }

  /// A long-pressed app in the search grid: pin it to home (`home add`) and
  /// say so; the search clears so the home grid shows it.
  Future<void> _pinResult(AppInfo app) async {
    final result = await widget.shell.pinApp(app.package);
    if (!mounted) return;
    setState(_clearSearch);
    if (result.lines.isNotEmpty)
      _showNotice(result.lines.first, hold: const Duration(milliseconds: 2500));
  }

  /// Runs a line from the prompt, or (with [voice]) one heard in voice mode;
  /// returns what voice mode should say about it.
  ///
  /// [fromPill]: typed into the ready pill over another app; the home bar's
  /// own text stays as it was.
  Future<String?> _submit([
    String? value,
    bool voice = false,
    bool fromPill = false,
  ]) async {
    // Trimmed before it is logged or run: a leading space (often from the
    // keyboard) made the logged line look like an agent tool line, so it got
    // no history row of its own. Only the home bar and voice come here; what
    // is typed into a terminal tab goes to its shell untouched.
    final line = (value ?? _controller.text).trim();
    if (line.trim().isEmpty && _pane != null) {
      _activateRow(_selected);
      return null;
    }
    if (line.trim().isEmpty) return null;
    // A question waiting under the agent's message: the line answers it.
    if (!voice && _answerAskTyped(line)) return null;
    // `history` on home opens the history blob (the rail itself takes no
    // gestures until the owner approves one).
    if (!voice && _activeSession == null && line.trim() == 'history') {
      setState(_clearSearch);
      _toggleHistory();
      return null;
    }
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
            ].toList();
      if (!voice && !fromPill) _controller.clear();
      _searchActive = false;
      _suggestions = [];
      _appResults = const [];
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
    _notice = null;
    if (!result.clearLog &&
        !forAgent &&
        result.lines.isNotEmpty &&
        _activeSession == null) {
      _showCommandOutput();
    } else if (result.clearLog && _blob != _Blob.none) {
      _closeBlob();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!voice && !fromPill && mounted) _focus.requestFocus();
    });
    if (agent != null) {
      if (forAgent && voice)
        return _agent.voicePrompt(agent.text, fallback: result.lines);
      // What the agent side prints for this command (`agent status`, `agent
      // stop`, "not installed", a command no agent could take) comes in
      // through [_appendLog], after this line was logged: it shows in the
      // command blob like any other output. An agent run has its own blob.
      final logged = _appended;
      final runs = _agentRuns;
      Future<String?> run() =>
          _agent.handle(agent, fallback: result.lines, voice: voice);
      final reply = await (forAgent ? _homeRun(run) : run());
      if (mounted &&
          _activeSession == null &&
          _agentRuns == runs &&
          _appended > logged &&
          !result.clearLog) {
        _showCommandOutput();
      }
      return reply;
    }
    // A known command in voice mode: say its first lines.
    return result.lines.take(2).map((l) => l.text).join('. ');
  }

  void _acceptSuggestion() {
    if (_suggestions.isEmpty) return;
    final s = _suggestions[_suggestionIndex % _suggestions.length];
    _controller.value = TextEditingValue(
      text: s.replacement,
      selection: TextSelection.collapsed(offset: s.replacement.length),
    );
    setState(() {
      _suggestionIndex = (_suggestionIndex + 1) % _suggestions.length;
      _search(_controller.text);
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
        ].toList();
        _pane = null;
        _searchActive = false;
        _suggestions = [];
        _appResults = const [];
        _notice = null;
      });
      _showBlob(_Blob.command, hold: const Duration(milliseconds: 2500));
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
      if (mounted) setState(() => _search(_controller.text));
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
    _showNotice(LogLine(message, LineKind.error));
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
      _searchActive = false;
      _suggestions = [];
      _appResults = const [];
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

  /// A tap on the page while editing (the page is shifted left and takes no
  /// touches) leaves edit mode. Closing a settings drawer comes back here, so
  /// a tap on the prompt also focuses it: the first tap after a drawer closes
  /// must open the keyboard, not only end edit mode.
  void _onEditWindowTap(TapUpDetails details) {
    final box = _promptKey.currentContext?.findRenderObject();
    final onPrompt =
        box is RenderBox &&
        box.attached &&
        box.hasSize &&
        (Offset.zero & box.size).contains(
          box.globalToLocal(details.globalPosition),
        );
    _leaveEditMode();
    if (onPrompt && _activeSession == null) _focus.requestFocus();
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

  /// The camera button by the mic: take a photo, or choose one from the
  /// gallery and caption it. Either goes to the agent the same way
  /// ([HomeAgent.sendPhoto]).
  Future<void> _photoForAgent() async {
    _focus.unfocus();
    final source = await showPhotoSourceMenu(context);
    if (!mounted || source == null) return;
    if (source == PhotoSource.camera) {
      await _agent.takePhoto(
        send: (shot) => _homeRun(() => _agent.sendPhoto(shot)),
      );
      return;
    }
    final shot = await _agent.pickGalleryPhoto();
    if (!mounted || shot == null) return;
    final caption = await showPhotoCaption(context, imagePath: shot.file);
    if (!mounted || caption == null) return;
    await _homeRun(() => _agent.sendPhoto(shot.withCaption(caption)));
  }

  void _openSettingsSheet(SettingsCategory category) {
    if (_settingsSheetOpen) return;
    final name = category.name;
    _focus.unfocus();
    setState(() => _settingsSheetOpen = true);
    // A drawer from the right (the design), beside the tile column.
    final opened = showUiDrawer<void>(
      context: context,
      title: '[$name]',
      side: UiDrawerSide.right,
      glass: false,
      bodyBuilder: (context, controller) => StreamBuilder<void>(
        stream: widget.shell.changes,
        builder: (context, _) => ListenableBuilder(
          listenable: _agent,
          builder: (context, _) => UiTheme(
            data: launcherTheme(widget.shell.settings, solid: true),
            child: SettingsSheet(
              category: category,
              shell: widget.shell,
              platform: widget.platform,
              controller: controller,
              agent: _agent,
              clock: widget.clock,
              onExitToHome: () {
                Navigator.of(context).maybePop();
                _leaveEditMode();
              },
            ),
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
        if (_blob == _Blob.history &&
            _blobOpen &&
            _historyKey.currentState?.showingDetail == true) {
          _historyKey.currentState!.back();
        } else if (_blob == _Blob.full && _blobOpen) {
          _dismissFull();
        } else if (_blob != _Blob.none && _blobOpen) {
          _closeBlob();
        } else if (_editMode) {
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
                onTapUp: _editMode ? _onEditWindowTap : null,
                child: AbsorbPointer(
                  absorbing: _editMode,
                  // Edit mode slides the page left to make room for the
                  // tile column (a transform only), its corners rounded.
                  child: TweenAnimationBuilder<double>(
                    key: const ValueKey('edit-window'),
                    tween: Tween(end: _editMode ? 1 : 0),
                    duration: context.uiAnimate
                        ? context.ui.motionSlow
                        : Duration.zero,
                    curve: Curves.easeOutCubic,
                    // The same widgets at every value (only their numbers
                    // change), so nothing under them is rebuilt from scratch.
                    builder: (context, t, child) => Transform.translate(
                      offset: Offset(-editPageShift * t, 0),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(18 * t),
                        clipBehavior: t == 0 ? Clip.none : Clip.antiAlias,
                        child: child,
                      ),
                    ),
                    child: KeyedSubtree(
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
                top: 0,
                right: 0,
                bottom: 0,
                width: editPageShift,
                child: AnimatedSwitcher(
                  duration: context.uiAnimate
                      ? context.ui.motionSlow
                      : Duration.zero,
                  layoutBuilder: uniqueKeySwitcherLayout(),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeOutCubic,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(1, 0),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: _editMode
                      ? UiTheme(
                          key: const ValueKey('edit-categories'),
                          data: launcherTheme(settings, solid: true),
                          child: ColoredBox(
                            color: LauncherPalette.of(settings.theme).bg,
                            child: SafeArea(
                              child: _EditCategories(onTap: _openEditCategory),
                            ),
                          ),
                        )
                      : const SizedBox(key: ValueKey('edit-categories-empty')),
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
        duration: tabFlight,
      );
    }
    if (_builtLauncher != null && _builtLauncher != launcherNow) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _agentViewChanged(launcherNow),
      );
    }
    _builtLauncher = launcherNow;
    return Stack(
      key: _shellStackKey,
      fit: StackFit.expand,
      children: [
        _buildBody(context),
        if (_statusBarShown) _statusBarLayer(context),
        if (_blobPinned || (_blobByTap && _blobOpen))
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('blob-dismiss'),
              behavior: HitTestBehavior.opaque,
              onTap: _blob == _Blob.full ? _dismissFull : _closeBlob,
              child: ColoredBox(
                color: _blobPinned
                    ? const Color(0x52000000)
                    : const Color(0x00000000),
              ),
            ),
          ),
        if (_blob != _Blob.none) _blobLayer(context),
        if (_noticeFlight case final f?)
          Positioned.fill(
            child: NoticeFlight(
              key: ValueKey('notice-flight-${f.notice.id}'),
              from: f.from,
              to: f.to,
              onDone: () {
                if (!mounted) return;
                setState(() => _noticeFlight = null);
                _openNotice(f.notice);
              },
              child: NoticeRow(notice: f.notice, now: _now),
            ),
          ),
        Positioned.fill(
          child: _FlightLayer(
            key: _flightLayer,
            registry: _flights,
            rail: _railTab(context),
            banner: widget.shell.settings.banner,
            clock24: widget.shell.settings.clock24,
            clock: widget.clock,
          ),
        ),
      ],
    );
  }

  /// Seconds left while the mic is held to end voice (shown on the rail).
  int? _endingIn;

  /// Voice mode's agent is running tools (the line turns amber).
  bool get _voiceWorking => voiceWorking(_agent);

  /// The pill of dots: home, then one per tab; voice mode's line while voice is on.
  Widget _railTab(BuildContext context, {bool merged = false}) => RailTab(
    tabs: _terminals.length,
    active: _activeTerminal,
    merged: merged,
    voice: _agent.voiceOn
        ? VoiceRailLine(
            phase: _agent.voicePhase,
            muted: _agent.voiceMuted,
            working: _voiceWorking,
          )
        : null,
    voiceTone: _agent.voiceMuted
        ? VoiceColours.end
        : voiceWavePalette(_agent.voicePhase, working: _voiceWorking).primary,
  );

  /// The rail: stats either side, the tab in the middle (blobs grow out of it).
  Widget _rail(BuildContext context) {
    _usage.active =
        _launcherResumed &&
        !_editMode &&
        !_settingsSheetOpen &&
        widget.platform != null;
    return KeyedSubtree(
      // A new anchor per view, so the flight can tell where the rail was.
      key: ValueKey(_activeSession == null ? 'rail-launcher' : 'rail-terminal'),
      child: _FlightAnchor.wrap(
        _flights,
        _activeSession == null ? 'launcher/rail' : 'terminal/rail',
        DotRail(
          usage: _usage,
          tab: CompositedTransformTarget(
            link: _railLink,
            // Keyed on the launcher only (where notices fly to it): a key
            // kept across views would carry the tab's width animation over.
            child: KeyedSubtree(
              key: _activeSession == null ? _railTabKey : null,
              child: _railTab(context),
            ),
          ),
          dots: _terminals.length + 1,
          rightNote: _endingIn == null
              ? null
              : VoiceEndingChip(seconds: _endingIn!),
          onTap: _tapRail,
          onLongPress: _toggleHistory,
        ),
      ),
    );
  }

  /// The agent's one-line status, just above the rail tab (covering one
  /// terminal line at most). A tap opens the full blob; a long press, history.
  Widget _statusBarLayer(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: CompositedTransformFollower(
      link: _railLink,
      showWhenUnlinked: false,
      targetAnchor: Alignment.topCenter,
      followerAnchor: Alignment.bottomCenter,
      child: GestureDetector(
        key: const ValueKey('agent-status-bar'),
        behavior: HitTestBehavior.opaque,
        onTap: _tapRail,
        onLongPress: _toggleHistory,
        child: SizedBox(
          width: math.min(360, MediaQuery.sizeOf(context).width - 16),
          child: AgentStatusBar(activity: _lastActivity!),
        ),
      ),
    ),
  );

  Widget _blobLayer(BuildContext context) {
    final current = _agent.activity.value;
    // Idle: the last thing the agent did (or "no agent activity yet").
    final a = current.state != ActivityState.idle
        ? current
        : _lastActivity ?? AgentActivity.idle;
    final answer = a.state != ActivityState.done
        ? const <LogLine>[]
        : current.state == ActivityState.done
        ? _agentAnswer()
        : _lastAnswer;
    final entries = feedEntries(_lines);
    var (Widget child, double width, Color? tone) = switch (_blob) {
      _Blob.history => (
        HistoryBlobNavigator(
          key: _historyKey,
          entries: entries,
          canvases: _canvasHistory,
          onOpenCanvas: _openCanvasHistory,
          runningLast: _agent.busy,
          onStop: _agent.busy ? _stopRunning : null,
          onDetailChanged: (d) {
            if (mounted && d != _historyDetailOpen)
              setState(() => _historyDetailOpen = d);
          },
        ),
        _historyDetailOpen ? 480.0 : 340.0,
        null,
      ),
      _Blob.viewer when _viewing != null => (
        AgentCanvas(
          doc: _viewing!,
          revision: _viewingRevision,
          focus: _viewingFocus,
          media: widget.platform is CanvasMediaPlatform
              ? widget.platform as CanvasMediaPlatform
              : null,
          snapshotPlatform: widget.platform is CanvasSnapshotPlatform
              ? widget.platform as CanvasSnapshotPlatform
              : null,
          onOpenLink: widget.platform?.openUrl,
          onClose: _closeBlob,
          selectionEnabled: _viewerSelectionEnabled,
        ),
        480.0,
        null,
      ),
      _Blob.full => (_fullContent(context), 480.0, null),
      _Blob.command => switch (_notice != null
          ? FeedEntry(null, [_notice!])
          : entries.lastOrNull) {
        final entry? => (
          _MeasureHeight(
            onHeight: _onCompactBlobHeight,
            child: CommandBlobContent(entry: entry),
          ),
          300.0,
          entry.failed ? activityTone(context, ActivityState.failed) : null,
        ),
        null => (const SizedBox(height: 40), 300.0, null),
      },
      _ => (
        _MeasureHeight(
          onHeight: _onCompactBlobHeight,
          child: AgentBlobContent(activity: a, answer: answer),
        ),
        300.0,
        a.state.sticky ? activityTone(context, a.state) : null,
      ),
    };
    // A waiting question sits right under the agent's latest message.
    final askCard =
        _blob == _Blob.agent || (_blob == _Blob.full && _fullEntry == null)
        ? _askCard()
        : null;
    if (askCard != null) {
      child = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [child, askCard],
      );
    }
    final stemWidth = railStemWidth(_terminals.length + 1);
    final viewer = _blob == _Blob.viewer || _blob == _Blob.full;
    return RailBlob(
      key: const ValueKey('rail-blob-layer'),
      link: _railLink,
      open: _blobOpen,
      width: width,
      pinContentVisible: viewer,
      pillWidth: _agent.voiceOn
          ? math.max(RailTab.voiceWidth, stemWidth)
          : stemWidth,
      pill: _railTab(context, merged: true),
      tone: tone,
      // Viewers own their vertical drags (scroll, pan, and selection). They
      // close only from the close affordance, the rail foot, or a tap outside.
      // History rows handle their own taps; otherwise tapping the compact blob
      // opens the full message.
      onTap: viewer || _blob == _Blob.history ? null : _tapBlob,
      onPillTap: _blob == _Blob.full
          ? _dismissFull
          : (viewer ? _closeBlob : _tapRail),
      onLongPress: viewer ? null : _toggleHistory,
      onPillLongPress: viewer ? _toggleHistory : null,
      onSwipeDown: viewer
          ? null
          : (_blob == _Blob.full ? _dismissFull : _closeBlob),
      onClosed: _blobClosed,
      child: AnimatedSize(
        duration: context.uiAnimate ? context.ui.motionFast : Duration.zero,
        alignment: Alignment.bottomCenter,
        child: KeyedSubtree(key: ValueKey(_blob), child: child),
      ),
    );
  }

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
                  duration: context.uiAnimate ? tabFlight : Duration.zero,
                  // Each view at most once, however fast the switching: two
                  // copies of a terminal view would build its GlobalKeyed
                  // TerminalView twice, and in release Flutter leaks one copy
                  // under a LayoutBuilder that is later unmounted (black
                  // screen on the next MediaQuery or theme change).
                  layoutBuilder: uniqueKeySwitcherLayout(),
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
                                    maxHeight: box.maxHeight,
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
                                                  _searchActive ||
                                                  _pane != null)),
                                      glitch: widget.shell.settings.glitch,
                                      active: !_editMode && !_settingsSheetOpen,
                                      clock24: widget.shell.settings.clock24,
                                      clock: widget.clock,
                                      homeCalendar:
                                          widget.shell.settings.homeCalendar,
                                      onHomeCalendarChanged: _setHomeCalendar,
                                      instantCollapse: _headerCollapsedForLog,
                                      flights: _flights,
                                      onSettings: _enterEditMode,
                                      onNewTab: _terminals.length < 8
                                          ? () => unawaited(_openTerminal())
                                          : null,
                                      onClock: () => widget.platform
                                          ?.openDefaultApp('clock'),
                                      onCalendar: () => widget.platform
                                          ?.openDefaultApp('calendar'),
                                      calendarDots: _calendarDots,
                                    ),
                                  ),
                                ),
                                // New notices, under the calendar (under
                                // the clock line while typing); the app
                                // search's results have the space instead.
                                if (!_searchActive) _noticeStrip(),
                                Expanded(
                                  child: HomeSearchStage(
                                    searching: _searchActive,
                                    results: HomeSearchResults(
                                      apps: _appResults,
                                      iconFor: widget.shell.iconFor,
                                      iconColour: context.ui.primary,
                                      colourIcons:
                                          widget.shell.settings.colourIcons,
                                      onLaunch: _launchResult,
                                      onPin: (app) =>
                                          unawaited(_pinResult(app)),
                                    ),
                                    home: HomeSurface(
                                      apps: widget.shell.settings.homeApps,
                                      positions: widget
                                          .shell
                                          .settings
                                          .homeAppPositions,
                                      iconFor: widget.shell.iconFor,
                                      iconColour: context.ui.primary,
                                      colourIcons:
                                          widget.shell.settings.colourIcons,
                                      showLabels:
                                          widget.shell.settings.showAppLabels,
                                      onLaunch: (package) => unawaited(
                                        widget.shell.launchPackage(package),
                                      ),
                                      onUnpin: (label) =>
                                          unawaited(_unpinHomeApp(label)),
                                      onPositionChanged: _setHomeAppPosition,
                                      onPullDown: () => widget.platform
                                          ?.expandNotifications(),
                                      onDoubleTap: _lockScreen,
                                      onLongPress: _enterEditMode,
                                    ),
                                  ),
                                ),
                                AnimatedContainer(
                                  key: const ValueKey('home-blob-space'),
                                  duration: context.uiAnimate
                                      ? context.ui.motionFast
                                      : Duration.zero,
                                  curve: Curves.easeOutCubic,
                                  height: _reserveCompactBlobSpace
                                      ? (_compactBlobHeight + 8.0).clamp(
                                          64.0,
                                          160.0,
                                        )
                                      : 0.0,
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
                            flights: _flights,
                            onClose: () => _closeTerminal(_activeTerminal!),
                            onPaste: _pasteInto,
                            onLink: _openFromTerminal,
                          ),
                  ),
                ),
              ),
            ),
            // The rail and prompt sit on the wallpaper (the design); only the
            // key bar has the see-through near-black of the keyboard behind it.
            KeyedSubtree(
              key: const ValueKey('bottom-strip'),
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
                    // While searching the completion row keeps its height even
                    // with no completions: the results fill up from just above
                    // it and must not jump a row as completions come and go.
                    if (_activeSession == null &&
                        _searchActive &&
                        _suggestions.isEmpty)
                      const SizedBox(
                        key: ValueKey('suggestions-space'),
                        height: 40,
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
                    _rail(context),
                    if (_activeSession == null)
                      _Prompt(
                        key: _promptKey,
                        dir: widget.shell.promptDir,
                        controller: _controller,
                        focus: _focus,
                        autofocus: _promptAutofocus,
                        onChanged: _changed,
                        onSubmitted: (_) => _submit(),
                        voicePhase: _agent.voicePhase,
                        voiceMuted: _agent.voiceMuted,
                        voiceWorking: _voiceWorking,
                        agentBusy: _agent.busy,
                        // Off: tap starts voice. On: tap mutes / unmutes, hold ends it.
                        onVoice: widget.platform == null
                            ? null
                            : () => _agent.voiceOn
                                  ? _agent.setMuted(!_agent.voiceMuted)
                                  : _agent.setVoice(true),
                        onVoiceEnd: () => _agent.setVoice(false),
                        onVoiceCountdown: (n) {
                          if (mounted && n != _endingIn)
                            setState(() => _endingIn = n);
                        },
                        onStop: _stopRunning,
                        onCamera: _agent.canTakePhoto
                            ? () => unawaited(_photoForAgent())
                            : null,
                      ),
                    // The key bar belongs to typing: it comes up with the phone
                    // keyboard and goes away with it.
                    _KeyBarReveal(
                      visible: keyboardOpen,
                      child: ColoredBox(
                        key: const ValueKey('key-strip'),
                        color: keyStripColour,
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
        b.writeCharCode(cp == 0 ? 0x20 : CellContent.base(cp));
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
                // The title the program sets (Claude Code's topic, fish's command),
                // where the tab strip used to show it.
                if (active < sessions.length && sessions[active].title != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 180),
                      child: Text(
                        '${active + 1} ${sessions[active].title}',
                        key: const ValueKey('tab-title'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        softWrap: false,
                        style: context.uiText.code.copyWith(
                          fontSize: 11,
                          color: context.ui.textMuted,
                        ),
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
              child: _CloseCircle(
                key: const ValueKey('terminal-close'),
                semanticLabel: 'close this terminal',
                onTap: onClose!,
              ),
            ),
        ],
      ),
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
    this.homeCalendar = false,
    this.onHomeCalendarChanged,
    this.instantCollapse = false,
    this.flights,
    this.onClock,
    this.onCalendar,
    this.onSettings,
    this.onNewTab,
    this.calendarDots,
  });
  final _FlightRegistry? flights;
  final VoidCallback? onClock;
  final VoidCallback? onCalendar;
  final _CalendarDots? calendarDots;

  /// The gear (edit mode) and terminal (new tab) buttons right of the banner.
  final VoidCallback? onSettings;
  final VoidCallback? onNewTab;
  final bool clock24;
  final DateTime Function() clock;
  final bool homeCalendar;
  final ValueChanged<bool>? onHomeCalendarChanged;
  final DateTime now;
  final WeekStart weekStart;
  final String banner;
  final bool collapsed;
  final bool glitch;
  final bool active;
  final bool instantCollapse;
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
            // The keyboard can fold and unfold the header several times
            // inside one animation; each key is kept once (see the helper).
            layoutBuilder: uniqueKeySwitcherLayout(
              alignment: Alignment.topCenter,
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
    return _HomeWidgets(
      now: now,
      weekStart: weekStart,
      banner: banner,
      glitch: glitch,
      active: active,
      clock24: clock24,
      clock: clock,
      homeCalendar: homeCalendar,
      onHomeCalendarChanged: onHomeCalendarChanged,
      flights: flights,
      onClock: onClock,
      onCalendar: onCalendar,
      onSettings: onSettings,
      onNewTab: onNewTab,
      calendarDots: calendarDots,
      dateLine: (
        weekday: _weekday(now.weekday),
        date: '${now.day} ${_month(now.month)} ${now.year}',
      ),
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

class _Calendar extends StatelessWidget {
  const _Calendar({
    required this.now,
    required this.weekStart,
    this.events = const {},
  });
  final DateTime now;
  final WeekStart weekStart;

  /// Days of this month with calendar events: a dot under each.
  final Set<int> events;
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
                            event: events.contains(cells[week * 7 + day]),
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
  const _CalendarCell({
    required this.day,
    required this.today,
    this.event = false,
  });
  final int? day;
  final int today;
  final bool event;
  @override
  Widget build(BuildContext c) {
    final label = _label(c);
    if (!event) return Center(child: label);
    // The dot hangs just under the number, so event days keep the same
    // baseline as the rest of the row.
    return Center(
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          label,
          Positioned(
            bottom: -_dot,
            child: SizedBox.square(
              key: ValueKey('calendar-dot-$day'),
              dimension: _dot,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.ui.primary,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static const _dot = 3.5;

  Widget _label(BuildContext c) => day == today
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
      : Text(day?.toString() ?? '', style: c.uiText.caption);
}

/// Days with calendar events, per month, for the home calendar's dots.
/// [request] asks the platform once per month (the calendar page calls it when
/// it is shown); after [markStale] the next request asks again, keeping the
/// old dots until the answer comes. Nothing is asked while not [foreground].
class _CalendarDots extends ChangeNotifier {
  _CalendarDots(this._load);
  final Future<List<int>> Function(int year, int month) _load;
  final _days = <int, Set<int>>{};
  final _loading = <int>{};
  final _stale = <int>{};
  bool _disposed = false;

  /// The launcher is in front (set from the app lifecycle).
  bool foreground = true;

  static int _key(int year, int month) => year * 12 + month - 1;

  Set<int> daysOf(int year, int month) => _days[_key(year, month)] ?? const {};

  void request(int year, int month) {
    final key = _key(year, month);
    if (!foreground || _loading.contains(key)) return;
    if (_days.containsKey(key) && !_stale.contains(key)) return;
    _loading.add(key);
    _load(year, month).then(
      (days) => _store(key, days.toSet()),
      onError: (Object _) => _store(key, _days[key] ?? const <int>{}),
    );
  }

  void _store(int key, Set<int> days) {
    _loading.remove(key);
    _stale.remove(key);
    if (_disposed) return;
    final old = _days[key];
    _days[key] = days;
    if (old == null ? days.isNotEmpty : !setEquals(old, days))
      notifyListeners();
  }

  void markStale() => _stale.addAll(_days.keys);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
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
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: c.ui.surfaceRaised.withValues(alpha: .62),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.ui.primary.withValues(alpha: .34)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 9, 10, 8),
        child: Column(
          children: [
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.ui.primary.withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: c.ui.primary.withValues(alpha: .38),
                      ),
                    ),
                    child: widget.state.artwork?.isNotEmpty != true
                        ? UiIcon(
                            HugeIcons.strokeRoundedMusicNote01,
                            size: 20,
                            color: c.ui.primary,
                          )
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.memory(
                              widget.state.artwork!,
                              width: 38,
                              height: 38,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                            ),
                          ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'NOW PLAYING',
                          style: c.uiText.caption.copyWith(
                            fontSize: 9,
                            letterSpacing: 1.1,
                            color: c.ui.primary,
                          ),
                        ),
                        Text(
                          widget.state.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: c.uiText.code.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: c.ui.text,
                          ),
                        ),
                        Text(
                          widget.state.artist.trim().isEmpty
                              ? (widget.state.appLabel.isEmpty
                                    ? widget.state.package
                                    : widget.state.appLabel)
                              : widget.state.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: c.uiText.code.copyWith(
                            fontSize: 10,
                            color: c.ui.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    widget.state.durationMs <= 0 || !widget.state.canSeek
                        ? 'LIVE'
                        : widget.state.appLabel,
                    style: c.uiText.caption.copyWith(
                      fontSize: 9,
                      letterSpacing: .8,
                      color:
                          widget.state.durationMs <= 0 || !widget.state.canSeek
                          ? c.ui.primary
                          : c.ui.textMuted,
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
                    onTap: () => widget.onControl(
                      widget.state.playing ? 'pause' : 'play',
                    ),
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
      ),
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
    width: 40,
    height: 36,
    child: UiInteractive(
      padTouchTarget: false,
      enabled: enabled,
      semanticLabel: semanticLabel,
      onTap: enabled ? onTap : null,
      builder: (_, state) => DecoratedBox(
        decoration: BoxDecoration(
          color: c.ui.surface,
          shape: BoxShape.circle,
          border: Border.all(color: state.pressed ? c.ui.primary : c.ui.border),
        ),
        child: Center(
          child: Text(
            label,
            style: c.uiText.code.copyWith(
              color: enabled ? c.ui.primary : c.ui.textMuted,
            ),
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
              key: ValueKey('suggestion-chip-${items[i].display}'),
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

/// The shell's home agent, for tests that drive what it is doing.
@visibleForTesting
HomeAgent homeAgentOf(State<TerminalShell> state) =>
    (state as _TerminalShellState)._agent;

/// The home chat's kept-running agent: off with the screen, back (on the same
/// conversation) when the user is back on the phone.
@visibleForTesting
void screenEvent(String event, HomeAgent agent) {
  if (event == 'screenOff') agent.sleep();
  if (event == 'screenOn') unawaited(agent.screenOn());
  if (event == 'voiceTrigger') unawaited(agent.voiceTrigger());
  // The voice pill over other apps: its mute button, stop button and hold-to-end.
  if (event == 'voicePill:mute') unawaited(agent.setMuted(!agent.voiceMuted));
  if (event == 'voicePill:stop') agent.stopTurn();
  if (event == 'voicePill:end' && agent.voiceOn)
    unawaited(agent.setVoice(false));
  // Its camera button: a photo for the voice agent (the image task).
  if (event == 'voicePill:camera') unawaited(agent.takePhoto(voice: true));
  // The listen hears the user start and stop speaking (the rail line and pill show it).
  if (event == 'voiceSpeech:start') agent.userSpeech(true);
  if (event == 'voiceSpeech:end') agent.userSpeech(false);
}

class _Prompt extends StatelessWidget {
  const _Prompt({
    super.key,
    required this.dir,
    required this.controller,
    required this.focus,
    required this.onChanged,
    required this.onSubmitted,
    this.autofocus = true,
    this.voicePhase = VoicePhase.off,
    this.voiceMuted = false,
    this.voiceWorking = false,
    this.agentBusy = false,
    this.onVoice,
    this.onVoiceEnd,
    this.onVoiceCountdown,
    this.onStop,
    this.onCamera,
  });
  final VoicePhase voicePhase;
  final bool voiceMuted;
  final bool voiceWorking;
  final bool agentBusy;

  /// The mic: voice on (off), or mute / unmute (on); null hides it.
  final VoidCallback? onVoice;

  /// Holding the mic for 3 s ends voice.
  final VoidCallback? onVoiceEnd;
  final ValueChanged<int?>? onVoiceCountdown;

  /// Ends the agent's answer (shown while it works).
  final VoidCallback? onStop;

  /// The camera, next to the mic: a photo for the agent (the image task);
  /// null hides it.
  final VoidCallback? onCamera;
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
            if (onCamera != null)
              _promptButton(
                c,
                key: const ValueKey('agent-camera'),
                icon: HugeIcons.strokeRoundedCamera01,
                semantic: 'Photo for the agent: take one or choose from gallery',
                on: false,
                onTap: onCamera!,
              ),
            if (onVoice != null)
              VoiceMicButton(
                phase: voicePhase,
                muted: voiceMuted,
                working: voiceWorking,
                onTap: onVoice!,
                onEnd: onVoiceEnd ?? () {},
                onCountdown: onVoiceCountdown,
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
    // One column down the right edge, the ten settings evenly spaced.
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        for (final item in _items)
          // Just the icon and name: no box behind them. A press dims them.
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
                    UiIcon(item.icon, size: 22, color: context.ui.primary),
                    const SizedBox(height: 6),
                    // Long names shrink to fit instead of being cut off.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        item.name,
                        maxLines: 1,
                        style: context.uiText.code.copyWith(
                          fontSize: 10,
                          color: context.ui.textSecondary,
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
/// How far edit mode slides the page left: the tile column's width.
const editPageShift = 116.0;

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
  final p = LauncherPalette.of(settings.theme);
  final base = UiThemeData(
    name: UiThemeName.cocoaDark,
    config: UiConfig(
      radius: true,
      glass: !solid,
      density: UiDensity.compact,
      fontFamily: _launcherFont(settings.font),
      // zouriel_ui names the family with its package prefix, and only
      // JetBrains Mono is bundled there: the app's own Space Mono, Plex,
      // Fira and VT323 come next, else they fell to the Arabic font.
      fontFamilyFallback: [_launcherFont(settings.font), 'IBM Plex Sans Arabic'],
    ),
  );
  final a = Color(settings.accent);
  final tokens = base.tokens.copyWith(
    // Home is see-through to the wallpaper; sheets and drawers are the theme's own.
    bg: solid ? p.bg : const Color(0x00000000),
    surface: p.surface,
    surfaceRaised: p.raised,
    border: p.border,
    borderStrong: p.strong,
    text: p.text,
    textSecondary: p.text2,
    textMuted: p.muted,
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
    name: UiThemeName.cocoaDark,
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
    required this.rail,
  });
  final _FlightRegistry registry;

  /// The rail tab as it is now, flown from where the rail was to where it is.
  final Widget rail;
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
    final from = toTerminal ? 'launcher' : 'terminal';
    final to = toTerminal ? 'terminal' : 'launcher';
    // The rail is one widget that moves, so where it was is read now, before
    // this frame lays it out in its new place.
    final before = context.findRenderObject();
    final railFrom = before is RenderBox && before.hasSize
        ? widget.registry.rectOf('$from/rail', before)
        : null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final layer = context.findRenderObject();
      if (layer is! RenderBox || !layer.hasSize) return;
      final flights = <_Flight>[];
      final railTo = widget.registry.rectOf('$to/rail', layer);
      if (railFrom != null && railTo != null && railFrom != railTo) {
        // Only the tab flies; the stats fade with the views.
        Rect tabOf(Rect r) => Rect.fromCenter(
          center: r.center,
          width: railTabWidth(1),
          height: railTabHeight,
        );
        flights.add(_Flight('rail', tabOf(railFrom), tabOf(railTo)));
      }
      for (final piece in const ['banner', 'time']) {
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
                  key: ValueKey('flight-${f.piece}'),
                  rect: Rect.lerp(f.from, f.to, t)!,
                  child: switch (f.piece) {
                    'banner' => _AsciiBanner(
                      text: widget.banner,
                      glitch: false,
                      active: false,
                    ),
                    'rail' => OverflowBox(
                      maxWidth: double.infinity,
                      child: widget.rail,
                    ),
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

/// The tab switch flight (home <-> terminal), as the design's sequence times it.
const tabFlight = Duration(milliseconds: 480);

enum _Blob { none, agent, command, history, viewer, full }

/// The terminal's close button: a 32 px circle, raised, with a hairline border.
class _CloseCircle extends StatelessWidget {
  const _CloseCircle({
    super.key,
    required this.semanticLabel,
    required this.onTap,
  });
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 44,
    child: UiInteractive(
      onTap: onTap,
      semanticLabel: semanticLabel,
      builder: (_, state) => Center(
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: state.pressed ? context.ui.border : context.ui.surfaceRaised,
            border: Border.all(color: context.ui.border),
          ),
          child: Center(
            child: UiIcon(
              HugeIcons.strokeRoundedCancel01,
              size: 14,
              color: context.ui.text,
            ),
          ),
        ),
      ),
    ),
  );
}

/// The design's top of home: the banner row (banner left; gear and new-tab
/// buttons right) and the clock widget, which swipes over to a month calendar
/// while the time flies up next to the buttons. Only transforms move.
class _HomeWidgets extends StatefulWidget {
  const _HomeWidgets({
    required this.now,
    required this.weekStart,
    required this.banner,
    required this.glitch,
    required this.active,
    required this.clock24,
    required this.clock,
    required this.dateLine,
    this.homeCalendar = false,
    this.onHomeCalendarChanged,
    this.flights,
    this.onClock,
    this.onCalendar,
    this.onSettings,
    this.onNewTab,
    this.calendarDots,
  });
  final DateTime now;
  final WeekStart weekStart;
  final String banner;
  final bool glitch;
  final bool active;
  final bool clock24;
  final DateTime Function() clock;
  final ({String weekday, String date}) dateLine;
  final bool homeCalendar;
  final ValueChanged<bool>? onHomeCalendarChanged;
  final _FlightRegistry? flights;
  final VoidCallback? onClock;
  final VoidCallback? onCalendar;
  final VoidCallback? onSettings;
  final VoidCallback? onNewTab;
  final _CalendarDots? calendarDots;

  static const rowHeight = 46.0;
  static const pagerHeight = 135.0;

  @override
  State<_HomeWidgets> createState() => _HomeWidgetsState();
}

class _HomeWidgetsState extends State<_HomeWidgets> {
  late final _pages = PageController(initialPage: widget.homeCalendar ? 1 : 0);
  late bool _shownCalendar = widget.homeCalendar;

  @override
  void initState() {
    super.initState();
    _pages.addListener(_loadDots);
    _loadDots();
  }

  @override
  void didUpdateWidget(_HomeWidgets old) {
    super.didUpdateWidget(old);
    if (widget.homeCalendar != old.homeCalendar &&
        widget.homeCalendar != _shownCalendar) {
      _shownCalendar = widget.homeCalendar;
      if (_pages.hasClients) {
        final target = widget.homeCalendar ? 1 : 0;
        if (_pages.page?.round() != target) _pages.jumpToPage(target);
      }
    }
    // A new month (or back in front after a stale mark) while on the calendar.
    _loadDots();
  }

  /// Asks for this month's event days once the calendar page is (mostly) in
  /// view; a map lookup when they are already known.
  void _loadDots() {
    final dots = widget.calendarDots;
    if (dots == null || _page < .5) return;
    dots.request(widget.now.year, widget.now.month);
  }

  @override
  void dispose() {
    _pages.removeListener(_loadDots);
    _pages.dispose();
    super.dispose();
  }

  double get _page => _pagerPosition(_pages);

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final bannerColumns = bannerColumnsFor(widget.banner.length.clamp(1, 8));
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        return SizedBox(
          height: _HomeWidgets.rowHeight + _HomeWidgets.pagerHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                key: const ValueKey('banner-row'),
                left: 16,
                right: 16,
                top: 0,
                height: _HomeWidgets.rowHeight,
                child: Row(
                  children: [
                    SizedBox(
                      // Seven letters' cells at 4.4 px: the design's 22 px banner.
                      width: 4.4 * math.max(bannerColumns, bannerColumnsFor(7)),
                      child: _FlightAnchor.wrap(
                        widget.flights,
                        'launcher/banner',
                        _AsciiBanner(
                          text: widget.banner,
                          glitch: widget.glitch,
                          active: widget.active,
                        ),
                      ),
                    ),
                    const Spacer(),
                    _RoundGlassButton(
                      key: const ValueKey('home-settings'),
                      icon: HugeIcons.strokeRoundedSettings01,
                      semanticLabel: 'settings',
                      onTap: widget.onSettings,
                    ),
                    const SizedBox(width: 8),
                    _RoundGlassButton(
                      key: const ValueKey('home-new-tab'),
                      icon: HugeIcons.strokeRoundedComputerTerminal01,
                      semanticLabel: 'new terminal tab',
                      onTap: widget.onNewTab,
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: _HomeWidgets.rowHeight,
                height: _HomeWidgets.pagerHeight,
                child: PageView(
                  key: const ValueKey('home-widget-pager'),
                  controller: _pages,
                  clipBehavior: Clip.none,
                  onPageChanged: (page) {
                    final showCalendar = page == 1;
                    _shownCalendar = showCalendar;
                    widget.onHomeCalendarChanged?.call(showCalendar);
                  },
                  children: [
                    _ClockPage(
                      pages: _pages,
                      dateLine: widget.dateLine,
                      onTap: widget.onClock,
                    ),
                    _CalendarPage(
                      now: widget.now,
                      weekStart: widget.weekStart,
                      dots: widget.calendarDots,
                      onTap: widget.onCalendar,
                    ),
                  ],
                ),
              ),
              // The time, outside the pager so it stays when the calendar is in.
              // On the clock page it is centred under the banner row; as the
              // calendar slides in it flies up beside the buttons, shrinking.
              _FlyingTime(
                pages: _pages,
                width: w,
                child: RepaintBoundary(
                  child: _FlightAnchor.wrap(
                    widget.flights,
                    'launcher/time',
                    _LiveClock(
                      clock: widget.clock,
                      clock24: widget.clock24,
                      active: widget.active,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: _HomeWidgets.rowHeight + _HomeWidgets.pagerHeight - 8,
                height: 5,
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _pages,
                    builder: (context, _) => CustomPaint(
                      painter: _PageDotsPainter(
                        page: _page,
                        on: t.primary,
                        off: LauncherPalette.cocoa.dim,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PageDotsPainter extends CustomPainter {
  const _PageDotsPainter({
    required this.page,
    required this.on,
    required this.off,
  });
  final double page;
  final Color on;
  final Color off;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.width / 2;
    canvas.drawCircle(
      Offset(c - 5.5, 2.5),
      2.5,
      Paint()..color = Color.lerp(on, off, page)!,
    );
    canvas.drawCircle(
      Offset(c + 5.5, 2.5),
      2.5,
      Paint()..color = Color.lerp(off, on, page)!,
    );
  }

  @override
  bool shouldRepaint(_PageDotsPainter old) =>
      old.page != page || old.on != on || old.off != off;
}

/// Where the pager is: 0 on the clock, 1 on the calendar.
double _pagerPosition(PageController pages) =>
    pages.hasClients && pages.position.hasContentDimensions
    ? (pages.page ?? pages.initialPage.toDouble()).clamp(0.0, 1.0)
    : pages.initialPage.toDouble();

/// The time on home: big and centred under the banner row on the clock page;
/// as the calendar slides in it flies up into the banner row, left of the two
/// buttons, at about a quarter of its size. A transform only.
class _FlyingTime extends StatelessWidget {
  const _FlyingTime({
    required this.pages,
    required this.width,
    required this.child,
  });
  final PageController pages;
  final double width;
  final Widget child;

  static const height = 79.0;
  static const top = _HomeWidgets.rowHeight + 20;
  static const _small = .3;

  @override
  Widget build(BuildContext context) {
    final boxWidth = math.min(width - 32, 360.0);
    return Positioned(
      left: (width - boxWidth) / 2,
      top: top,
      width: boxWidth,
      height: height,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: pages,
          child: child,
          builder: (context, child) {
            final p = _pagerPosition(pages);
            if (p == 0) return child!;
            final e = Curves.easeInOutCubic.transform(p);
            // Rests right of centre, ending 10 px left of the buttons
            // (16 + 40 + 8 + 40 from the right edge), in the banner row.
            final restCentreX = width - 104 - 10 - boxWidth * _small / 2;
            final dx = (restCentreX - width / 2) * e;
            final dy = (_HomeWidgets.rowHeight / 2 - (top + height / 2)) * e;
            final scale = 1 + (_small - 1) * e;
            return Transform(
              transform: Matrix4.translationValues(dx, dy, 0)
                ..scaleByDouble(scale, scale, 1, 1),
              alignment: Alignment.center,
              child: child,
            );
          },
        ),
      ),
    );
  }
}

/// The clock page: room for the time (drawn above the pager) and the date,
/// which fades as the calendar comes in. Tap opens the clock app.
class _ClockPage extends StatelessWidget {
  const _ClockPage({required this.pages, required this.dateLine, this.onTap});
  final PageController pages;
  final ({String weekday, String date}) dateLine;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return GestureDetector(
      key: const ValueKey('clock-pane'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        children: [
          const SizedBox(height: 20 + _FlyingTime.height + 2),
          AnimatedBuilder(
            animation: pages,
            builder: (context, child) => Opacity(
              opacity: (1 - _pagerPosition(pages) * 2).clamp(0.0, 1.0),
              child: child,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  dateLine.weekday,
                  style: context.uiText.code.copyWith(
                    fontSize: 14,
                    color: t.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  dateLine.date,
                  style: context.uiText.code.copyWith(
                    fontSize: 12,
                    color: t.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The calendar page: today large on the left, the month on the right.
class _CalendarPage extends StatelessWidget {
  const _CalendarPage({
    required this.now,
    required this.weekStart,
    this.dots,
    this.onTap,
  });
  final DateTime now;
  final WeekStart weekStart;
  final _CalendarDots? dots;
  final VoidCallback? onTap;

  static const _days = [
    '',
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
  ];
  static const _months = [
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
  ];

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final code = context.uiText.code;
    return GestureDetector(
      key: const ValueKey('calendar-pane'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(48, 10, 40, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 8),
                Text(
                  _days[now.weekday],
                  style: code.copyWith(fontSize: 12, color: t.primary),
                ),
                Text(
                  '${now.day}',
                  style: code.copyWith(
                    fontSize: 56,
                    height: 1.2,
                    color: t.text,
                  ),
                ),
                Text(
                  '${_months[now.month]} ${now.year}',
                  style: code.copyWith(fontSize: 12, color: t.textMuted),
                ),
              ],
            ),
            const SizedBox(width: 24),
            Expanded(
              child: dots == null
                  ? _Calendar(now: now, weekStart: weekStart)
                  : ListenableBuilder(
                      listenable: dots!,
                      builder: (context, _) => _Calendar(
                        now: now,
                        weekStart: weekStart,
                        events: dots!.daysOf(now.year, now.month),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A 34 px round button on the wallpaper: the theme's glass (surface at
/// 72%), its icon in the accent.
class _RoundGlassButton extends StatelessWidget {
  const _RoundGlassButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    this.onTap,
  });
  final UiIconData icon;
  final String semanticLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 40,
    child: UiInteractive(
      onTap: onTap,
      semanticLabel: semanticLabel,
      builder: (_, state) => Center(
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: (state.pressed ? context.ui.border : context.ui.surface)
                .withValues(alpha: .72),
          ),
          child: Center(
            child: UiIcon(
              icon,
              size: 18,
              color: onTap == null ? context.ui.textMuted : context.ui.primary,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Reports its child's laid-out height whenever it changes (used to reserve
/// exact space above the rail for compact home blobs so pinned icons never
/// overlap them).
class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasureHeight renderObject,
  ) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (_last != h) {
      _last = h;
      onHeight(h);
    }
  }
}
