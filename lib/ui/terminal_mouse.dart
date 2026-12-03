import 'package:xterm/core.dart';

/// Mouse reports for programs that track the mouse (Claude Code's full-screen
/// view, vim, htop, less...). Swipes reach them as mouse-wheel events.
///
/// xterm.dart 4.0.0 encodes the wheel as buttons 68/69 (64 + 4/5), which
/// means "wheel with Shift held"; the xterm protocol says 64 (up) and 65
/// (down). Programs then ignored the swipe (Claude Code didn't scroll). Its
/// legacy (X10) report also put the row one too low. Wheel events are
/// encoded here (see [wheel]); everything else goes to xterm.dart's handler.
class LauncherMouseHandler implements TerminalMouseHandler {
  const LauncherMouseHandler();

  static int? wheelCode(TerminalMouseButton b) => switch (b) {
    TerminalMouseButton.wheelUp => 64,
    TerminalMouseButton.wheelDown => 65,
    TerminalMouseButton.wheelLeft => 66,
    TerminalMouseButton.wheelRight => 67,
    _ => null,
  };

  @override
  String? call(TerminalMouseEvent event) {
    // Wheel events come from FullScreenSwipe (the launcher), never from
    // xterm.dart's own swipe handling: its two stacked scroll views lost most
    // swipes on the phone (only 6 of 59 reached Claude Code).
    if (wheelCode(event.button) != null) return null;
    return defaultMouseHandler(event);
  }

  /// The report for one wheel step at [col], [row] (0-based), or null when
  /// the program doesn't track the wheel.
  static String? wheel(TerminalState state, bool up, int col, int row) {
    if (!state.mouseMode.reportScroll) return null;
    final code = up ? 64 : 65;
    final x = col + 1;
    final y = row + 1;
    switch (state.mouseReportMode) {
      case MouseReportMode.sgr:
        return '\x1b[<$code;$x;${y}M';
      case MouseReportMode.urxvt:
        return '\x1b[${32 + code};$x;${y}M';
      case MouseReportMode.normal:
      case MouseReportMode.utf:
        final limit = state.mouseReportMode == MouseReportMode.normal ? 223 : 2015;
        String coord(int v) => v > limit ? '\x00' : String.fromCharCode(32 + v);
        return '\x1b[M${String.fromCharCode(32 + code)}${coord(x)}${coord(y)}';
    }
  }
}

/// Swipes in full-screen programs (alternate screen): each line of finger
/// movement is one wheel step for programs that track the mouse (Claude
/// Code, vim, htop), or one arrow key for those that don't (less, man).
/// Driven by raw pointer events, so no other gesture can take the swipe.
class FullScreenSwipe {
  FullScreenSwipe({required this.terminal, required this.send});

  final Terminal terminal;
  final void Function(String data) send;

  /// Movement before a touch counts as a swipe (a tap stays a click).
  static const slop = 8.0;

  double? _startY;
  double _lastY = 0;
  double _carry = 0;
  bool _swiping = false;

  void down(double y) {
    _startY = y;
    _lastY = y;
    _carry = 0;
    _swiping = false;
  }

  /// [lineHeight] in the same units as [y]; [col]/[row] where the finger is.
  void move(double y, double lineHeight, int col, int row) {
    final start = _startY;
    if (start == null || !terminal.isUsingAltBuffer || lineHeight <= 0) return;
    if (!_swiping) {
      if ((y - start).abs() < slop) return;
      _swiping = true;
      _lastY = y;
      return;
    }
    _carry += y - _lastY;
    _lastY = y;
    while (_carry.abs() >= lineHeight) {
      // Finger down = back through the text = wheel up.
      final up = _carry > 0;
      _carry -= up ? lineHeight : -lineHeight;
      final report = LauncherMouseHandler.wheel(terminal, up, col, row);
      send(report ?? (up ? '\x1b[A' : '\x1b[B'));
    }
  }

  void up() {
    _startY = null;
    _swiping = false;
  }
}
