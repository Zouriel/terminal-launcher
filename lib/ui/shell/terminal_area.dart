part of '../terminal_shell.dart';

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

class _TerminalArea extends StatelessWidget {
  const _TerminalArea({
    required this.now,
    required this.weekStart,
    required this.banner,
    required this.glitch,
    required this.clock24,
    required this.clock,
    required this.sessions,
    required this.sessionsChanged,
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

  /// The shell's own list. This view goes on being drawn while it fades out
  /// for home, so it follows the list itself: a tab closed meanwhile is out
  /// of the list (and disposed) before anything else rebuilds this view.
  final List<_TerminalSession> sessions;
  final Listenable sessionsChanged;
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
          child: ListenableBuilder(
            listenable: sessionsChanged,
            builder: (context, _) => Stack(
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
                              textStyle: _look(context, accent).style,
                              theme: _look(context, accent).theme,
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
      ),
    ],
  );

  /// The terminal's font and colours, one object for as long as the theme and
  /// accent stay the same: xterm compares them by identity, and a new one
  /// empties its glyph cache and lays the whole screen out again.
  static ({TerminalStyle style, TerminalTheme theme}) _look(
    BuildContext context,
    Color accent,
  ) {
    final of = (context.uiTheme, accent);
    if (_cachedLook case final cached? when cached.of == of) return cached.look;
    final look = (
      style: TerminalStyle.fromTextStyle(
        context.uiText.code.copyWith(fontSize: 14, height: 1.15),
      ),
      theme: _terminalTheme(context, accent),
    );
    _cachedLook = (of: of, look: look);
    return look;
  }

  static ({
    (UiThemeData, Color) of,
    ({TerminalStyle style, TerminalTheme theme}) look,
  })?
  _cachedLook;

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
