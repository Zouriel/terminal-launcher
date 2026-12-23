part of '../terminal_shell.dart';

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
