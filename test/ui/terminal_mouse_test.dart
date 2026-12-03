import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/ui/terminal_mouse.dart';
import 'package:xterm/xterm.dart';

void main() {
  Terminal term(String modes) {
    final t = Terminal(mouseHandler: const LauncherMouseHandler());
    t.write(modes);
    return t;
  }

  test('wheel in SGR mode (Claude Code, vim): 64 up, 65 down, as xterm sends', () {
    final t = term('\x1b[?1000h\x1b[?1006h');
    expect(LauncherMouseHandler.wheel(t, true, 4, 9), '\x1b[<64;5;10M');
    expect(LauncherMouseHandler.wheel(t, false, 4, 9), '\x1b[<65;5;10M');
  });

  test('wheel in the legacy X10 format: button 64+32, column and row +32', () {
    final t = term('\x1b[?1000h');
    expect(
      LauncherMouseHandler.wheel(t, true, 4, 9),
      '\x1b[M${String.fromCharCode(96)}${String.fromCharCode(37)}${String.fromCharCode(42)}',
    );
  });

  test('no mouse tracking: no wheel report', () {
    expect(LauncherMouseHandler.wheel(term(''), true, 0, 0), isNull);
  });

  test("xterm.dart's own wheel events are dropped (the launcher sends them); clicks go through", () {
    final t = term('\x1b[?1000h\x1b[?1006h');
    String? out;
    t.onOutput = (o) => out = o;
    expect(t.mouseInput(TerminalMouseButton.wheelUp, TerminalMouseButtonState.down, const CellOffset(1, 1)), isFalse);
    expect(out, isNull);
    t.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.down, const CellOffset(4, 9));
    expect(out, '\x1b[<0;5;10M');
  });

  group('FullScreenSwipe', () {
    late List<String> sent;
    FullScreenSwipe swipeFor(String modes) {
      sent = [];
      return FullScreenSwipe(terminal: term(modes), send: sent.add);
    }

    test('one wheel step per line moved; finger down = wheel up', () {
      final s = swipeFor('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
      s.down(100);
      s.move(110, 16, 3, 5); // past the slop: starts the swipe
      s.move(110 + 16 * 3.5, 16, 3, 5);
      expect(sent, List.filled(3, '\x1b[<64;4;6M'));
      s.move(110 + 16 * 3.5 - 16 * 5, 16, 3, 5);
      expect(sent.skip(3), List.filled(4, '\x1b[<65;4;6M'));
      s.up();
    });

    test('a tap (under the slop) sends nothing', () {
      final s = swipeFor('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
      s.down(100);
      s.move(105, 16, 0, 0);
      s.up();
      expect(sent, isEmpty);
    });

    test('full-screen without the mouse (less, man): arrow keys', () {
      final s = swipeFor('\x1b[?1049h');
      s.down(100);
      s.move(110, 16, 0, 0);
      s.move(110 + 32, 16, 0, 0);
      expect(sent, ['\x1b[A', '\x1b[A']);
    });

    test('the normal screen is left to ordinary scrolling', () {
      final s = swipeFor('\x1b[?1000h\x1b[?1006h');
      s.down(100);
      s.move(200, 16, 0, 0);
      expect(sent, isEmpty);
    });
  });
}
