import 'dart:io';
import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:xterm/xterm.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

class _FakePty implements TerminalPty {
  final outputController = StreamController<Uint8List>.broadcast();
  final exit = Completer<int>();
  final writes = <int>[];
  bool killed = false;

  @override
  Stream<Uint8List> get output => outputController.stream;

  @override
  Future<int> get exitCode => exit.future;

  @override
  bool kill() {
    killed = true;
    if (!exit.isCompleted) exit.complete(-15);
    return true;
  }

  final resizes = <(int, int)>[];
  @override
  void resize(int rows, int columns) => resizes.add((rows, columns));

  @override
  void write(Uint8List data) => writes.addAll(data);

  void dispose() {
    outputController.close();
    if (!exit.isCompleted) exit.complete(0);
  }
}

class _FakePtyFactory {
  final sessions = <_FakePty>[];

  TerminalPty call({
    required String home,
    required int rows,
    required int columns,
    required TerminalPtySpec spec,
  }) {
    final pty = _FakePty();
    sessions.add(pty);
    return pty;
  }
}

Future<void> _pumpTerminal(
  WidgetTester tester,
  _FakePtyFactory factory,
) async {
  // A phone-sized screen; the keyboard comes up once the terminal has focus
  // (the key bar only shows with the keyboard).
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.dark,
      home: TerminalShell(
        shell: FakeShell(),
        ptyFactory: factory.call,
      ),
    ),
  );
  await tester.pump();
  await _openTerminalViaTab(tester);
  tester.view.viewInsets = FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
}

final _tabRow = find.byKey(const ValueKey('terminal-tabs'));
Finder _tab(String label) => find.descendant(of: _tabRow, matching: find.text(label));

/// The `+` in the tab row under the banner opens a terminal.
Future<void> _openTerminalViaTab(WidgetTester tester) async {
  await tester.tap(_tab('+'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
}

void main() {
  testWidgets('tab row under the banner: + opens, tabs switch, long press or exit closes', (
    tester,
  ) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    expect(_tab('1'), findsOneWidget);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(find.bySemanticsLabel('Command prompt'), findsNothing);

    // The launcher tab: prompt back, session kept.
    await tester.tap(_tab('~'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(find.bySemanticsLabel('Command prompt'), findsOneWidget);
    expect(factory.sessions.single.killed, isFalse);

    // A second terminal; tab 1 still switches back to the first.
    await _openTerminalViaTab(tester);
    expect(factory.sessions, hasLength(2));
    await tester.tap(_tab('1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(find.byType(TerminalView), findsOneWidget);

    // `exit` in terminal 1 closes its tab; the other becomes 1.
    factory.sessions.first.exit.complete(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(_tab('2'), findsNothing);
    expect(_tab('1'), findsOneWidget);
    expect(find.bySemanticsLabel('Command prompt'), findsOneWidget);

    // Long-press a terminal tab closes it and kills its shell.
    await tester.longPress(_tab('1'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(_tab('1'), findsNothing);
    expect(factory.sessions.last.killed, isTrue);
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('swiping left and right steps through the tabs in a loop', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    await _openTerminalViaTab(tester); // tabs: ~ 1 2, on 2
    final prompt = find.bySemanticsLabel('Command prompt');
    Finder view(int i) => find.byKey(ValueKey('terminal-view-$i'));
    expect(view(1), findsOneWidget);

    Future<void> swipe(double dx) async {
      await tester.drag(find.byKey(const ValueKey('tab-swipe')), Offset(dx, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    }

    // Left from the last tab loops round to ~, then on to 1.
    await swipe(-200);
    expect(prompt, findsOneWidget);
    expect(find.byType(TerminalView), findsNothing);
    await swipe(-200);
    expect(view(0), findsOneWidget);
    expect(view(1), findsNothing);
    // Right goes back: 1 -> ~ -> 2 (looping the other way).
    await swipe(200);
    expect(prompt, findsOneWidget);
    await swipe(200);
    expect(view(1), findsOneWidget);
    expect(view(0), findsNothing);

    // A small, slow nudge is not a swipe.
    await tester.timedDrag(
      find.byKey(const ValueKey('tab-swipe')),
      const Offset(-30, 0),
      const Duration(milliseconds: 800),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(view(1), findsOneWidget);
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('a swipe with the keyboard down never brings it up', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    await _openTerminalViaTab(tester); // tabs: ~ 1 2, on 2, keyboard up
    // Android's back gesture: the keyboard goes, the terminal keeps focus.
    tester.view.resetViewInsets();
    await tester.pump();
    // Round the whole loop, through the launcher (its prompt is rebuilt) and
    // into a terminal from the launcher (its view is rebuilt).
    for (var i = 0; i < 6; i++) {
      tester.testTextInput.log.clear();
      await tester.drag(find.byKey(const ValueKey('tab-swipe')), const Offset(-200, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
      await tester.pump();
      expect(
        tester.testTextInput.log.where((c) => c.method == 'TextInput.show'),
        isEmpty,
        reason: 'swipe $i showed the keyboard',
      );
      expect(tester.testTextInput.isVisible, isFalse, reason: 'swipe $i left the keyboard up');
    }
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('a swipe with the keyboard up keeps it up on the next tab', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    await _openTerminalViaTab(tester);
    await tester.pump();
    // 2 -> ~: the prompt has focus; ~ -> 1: the terminal has it.
    for (final launcher in [true, false]) {
      await tester.drag(find.byKey(const ValueKey('tab-swipe')), const Offset(-200, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, isNotNull);
      expect(tester.testTextInput.isVisible, isTrue, reason: launcher ? 'launcher' : 'terminal 1');
      if (launcher) {
        expect(find.bySemanticsLabel('Command prompt'), findsOneWidget);
      } else {
        expect(find.byKey(const ValueKey('terminal-view-0')), findsOneWidget);
      }
    }
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('the banner shrinks up into a terminal and grows back down', (tester) async {
    final factory = _FakePtyFactory();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: FakeShell(), ptyFactory: factory.call),
      ),
    );
    await tester.pump();
    final flight = find.byKey(const ValueKey('header-flight'));
    final launcherBanner = tester.getRect(find.byKey(const ValueKey('banner-row')));
    expect(flight, findsNothing);

    Rect flying() => tester.getRect(
      find.descendant(of: flight, matching: find.byType(Positioned)).first,
    );

    await tester.tap(_tab('+'));
    await tester.pump(); // builds the terminal view
    await tester.pump(); // flight measured and started
    await tester.pump(const Duration(milliseconds: 60));
    expect(flight, findsOneWidget);
    final early = flying();
    await tester.pump(const Duration(milliseconds: 200));
    final later = flying();
    // Moving up and getting smaller.
    expect(later.top, lessThan(early.top));
    expect(later.width, lessThan(early.width));
    await tester.pump(const Duration(seconds: 1));
    expect(flight, findsNothing);
    final small = tester.getRect(
      find.descendant(of: find.byKey(const ValueKey('terminal-header')), matching: find.byType(FractionallySizedBox)),
    );
    expect(small.top, lessThan(launcherBanner.top));

    // Back to ~: down and bigger.
    tester.testTextInput.log.clear();
    await tester.tap(_tab('~'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final back1 = flying();
    await tester.pump(const Duration(milliseconds: 200));
    final back2 = flying();
    expect(back2.top, greaterThan(back1.top));
    expect(back2.width, greaterThan(back1.width));
    await tester.pump(const Duration(seconds: 1));
    expect(flight, findsNothing);
    // The resting banner is shown again once the flight lands.
    final hidden = find.byWidgetPredicate((w) => w is Opacity && w.opacity == 0);
    expect(hidden, findsNothing);
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('the × at the top right closes the tab and ends its shell', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    await _openTerminalViaTab(tester); // tabs: ~ 1 2, on 2
    final close = find.byKey(const ValueKey('terminal-close'));
    expect(close, findsOneWidget);
    // Top right, clear of the centred time.
    final rect = tester.getRect(close);
    expect(rect.right, greaterThan(390 - 16));
    expect(rect.overlaps(tester.getRect(find.byKey(const ValueKey('terminal-header-time')))), isFalse);
    await tester.tap(close);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(factory.sessions[1].killed, isTrue);
    expect(factory.sessions[0].killed, isFalse);
    expect(_tab('2'), findsNothing);
    expect(_tab('1'), findsOneWidget);
    // Back on the launcher, with the other tab still open.
    expect(find.bySemanticsLabel('Command prompt'), findsOneWidget);
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('scrolling up works while a program redraws its status line (Claude Code)', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    // A long conversation in the normal screen.
    pty.outputController.add(Uint8List.fromList(utf8.encode([for (var i = 0; i < 300; i++) 'line $i\r\n'].join())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final view = find.byType(TerminalView);
    final scrollable = find.descendant(of: view, matching: find.byType(Scrollable));
    double offset() => tester.state<ScrollableState>(scrollable.first).position.pixels;
    final bottom = offset();
    // Swipe down = scroll back up through history.
    await tester.drag(view, const Offset(0, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final scrolled = offset();
    // ignore: avoid_print
    print('bottom=$bottom scrolled=$scrolled');
    expect(scrolled, lessThan(bottom - 100), reason: 'the swipe should move up through history');
    // Claude Code keeps redrawing its spinner box: cursor up, rewrite, ~10x a second.
    for (var frame = 0; frame < 30; frame++) {
      pty.outputController.add(Uint8List.fromList(utf8.encode('\x1b[?25l\x1b[6A\r\x1b[2K* Thinking $frame\r\n\r\n\r\n\r\n\r\n\r\n\x1b[?25h')));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(offset(), closeTo(scrolled, 1), reason: 'redraws must not pull the view back down');
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('termrec records output, resizes, the finger and the scroll position', (tester) async {
    final file = File('${Directory.systemTemp.path}/terminal-recording.jsonl');
    if (file.existsSync()) file.deleteSync();
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    pty.outputController.add(Uint8List.fromList(utf8.encode('\x1b]7777;rec;30\x07')));
    await tester.pump();
    pty.outputController.add(Uint8List.fromList(utf8.encode([for (var i = 0; i < 200; i++) 'line $i\r\n'].join())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.drag(find.byType(TerminalView), const Offset(0, 300));
    await tester.pump();
    // A key from the key bar is sent to the shell.
    await tester.tap(find.text('esc').last);
    await tester.pump();
    final view = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    expect(view.buffer.getText(), contains('recording this tab for 30 s'));
    // Closing the tab ends the recording and writes the file out.
    await tester.longPress(_tab('1'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    final events = file.readAsLinesSync().map((l) => jsonDecode(l) as Map<String, Object?>).toList();
    expect(events.first['start'], isA<Map>());
    expect(events.any((e) => (e['out'] as String?)?.contains('line 199') == true), isTrue);
    expect(events.where((e) => e['ptr'] != null).map((e) => e['ptr']), containsAll(['down', 'up']));
    expect(events.any((e) => e['scroll'] != null), isTrue);
    // What the launcher sent is recorded as well.
    expect(events.any((e) => e['in'] != null), isTrue);
    for (final p in factory.sessions) {
      p.dispose();
    }
    file.deleteSync();
  });

  for (final keyboard in [true, false]) {
  testWidgets('a swipe scrolls a full-screen mouse program (Claude Code): wheel 64 up / 65 down (keyboard ${keyboard ? 'up' : 'down'})', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    if (!keyboard) {
      tester.view.resetViewInsets();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
    final pty = factory.sessions.single;
    // As recorded on the phone: alternate screen and full mouse tracking, SGR.
    pty.outputController.add(Uint8List.fromList(utf8.encode('\x1b[?1049h\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h\x1b[2J')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    pty.writes.clear();
    await tester.drag(find.byType(TerminalView), const Offset(0, 200));
    await tester.pump();
    final down = String.fromCharCodes(pty.writes);
    expect(down, contains('\x1b[<64;'), reason: 'finger down = scroll back = wheel up');
    expect(down, isNot(contains('\x1b[<68;')));
    pty.writes.clear();
    await tester.drag(find.byType(TerminalView), const Offset(0, -200));
    await tester.pump();
    expect(String.fromCharCodes(pty.writes), contains('\x1b[<65;'));
    for (final p in factory.sessions) {
      p.dispose();
    }
  });
  }

  testWidgets('the keyboard sliding in tells the shell its new size once, not every frame', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    await tester.pump(const Duration(seconds: 1));
    pty.resizes.clear();
    // The keyboard closes over 16 frames (as recorded: 22 -> 52 rows).
    for (var step = 15; step >= 0; step--) {
      tester.view.viewInsets = FakeViewPadding(bottom: step * 20 * tester.view.devicePixelRatio);
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Then the key bar slides away; frames come every 16 ms, as on a phone.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(pty.resizes, hasLength(1), reason: '${pty.resizes}');
    final term = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    expect(pty.resizes.single, (term.viewHeight, term.viewWidth));
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('terminal text is clipped below the tab row', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final clip = find.ancestor(
      of: find.byType(TerminalView),
      matching: find.byKey(const ValueKey('terminal-clip')),
    );
    expect(clip, findsOneWidget);
    expect(tester.widget(clip), isA<ClipRect>());
    expect(
      tester.getRect(clip).top,
      greaterThanOrEqualTo(tester.getRect(_tabRow).bottom),
    );
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('a terminal keeps a small centred header: time above the banner', (tester) async {
    final factory = _FakePtyFactory();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await _pumpTerminal(tester, factory);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    final time = tester.getRect(find.byKey(const ValueKey('terminal-header-time')));
    final banner = tester.getRect(find.descendant(
      of: find.byKey(const ValueKey('terminal-header')),
      matching: find.byType(CustomPaint),
    ).last);
    expect((time.center.dx - 195).abs(), lessThan(2), reason: 'time centred');
    expect((banner.center.dx - 195).abs(), lessThan(2), reason: 'banner centred');
    expect(time.bottom, lessThanOrEqualTo(banner.top + 1), reason: 'time above the banner');
    expect(tester.getRect(_tab('1')).top, greaterThanOrEqualTo(banner.bottom - 1), reason: 'tabs under it');
    await tester.binding.setSurfaceSize(null);
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('terminal asks the keyboard for plain typing (no word drafts)', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.keyboardType, TextInputType.visiblePassword);
    // And what reaches Android's keyboard: no suggestions, no autocorrect.
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 350));
    final config = tester.testTextInput.setClientArgs!;
    expect((config['inputType'] as Map)['name'], 'TextInputType.visiblePassword');
    expect(config['enableSuggestions'], isFalse);
    expect(config['autocorrect'], isFalse);
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  test('CTRL control bytes match xterm', () {
    for (var i = 0; i < 26; i++) {
      final lower = String.fromCharCode(0x61 + i), upper = String.fromCharCode(0x41 + i);
      expect(terminalControlByte(lower), i + 1, reason: 'ctrl+$lower');
      expect(terminalControlByte(upper), i + 1, reason: 'ctrl+$upper');
    }
    expect(terminalControlByte('d'), 0x04); // EOF: ends the shell / ssh session
    expect(terminalControlByte('c'), 0x03);
    expect(terminalControlByte('z'), 0x1a);
    expect(terminalControlByte('@'), 0x00);
    expect(terminalControlByte(' '), 0x00);
    expect(terminalControlByte('['), 0x1b);
    expect(terminalControlByte('\\'), 0x1c);
    expect(terminalControlByte(']'), 0x1d);
    expect(terminalControlByte('^'), 0x1e);
    expect(terminalControlByte('_'), 0x1f);
    expect(terminalControlByte('/'), 0x1f);
    expect(terminalControlByte('?'), 0x7f);
    expect(terminalControlByte('2'), 0x00);
    expect(terminalControlByte('3'), 0x1b);
    expect(terminalControlByte('8'), 0x7f);
    expect(terminalControlByte('ab'), isNull);
    expect(modifiedArrow('\x1b[A'), '\x1b[1;5A');
    expect(modifiedArrow('\x1b[D', shift: true), '\x1b[1;6D');
    expect(modifiedArrow('x'), isNull);
  });

  testWidgets('CTRL+D sends EOF; when the shell ends its tab closes', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    await tester.tap(find.text('CTRL'));
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 350));
    tester.testTextInput.enterText('d');
    await tester.pump();
    expect(pty.writes, [0x04]);
    // The shell answers EOF by exiting; the tab goes away.
    pty.exit.complete(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(_tab('1'), findsNothing);
    expect(find.bySemanticsLabel('Command prompt'), findsOneWidget);
    pty.dispose();
  });

  Future<void> armCtrlShift(WidgetTester tester) async {
    final g = await tester.startGesture(tester.getCenter(find.text('CTRL')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    await g.moveTo(tester.getCenter(find.text('SHIFT')));
    await g.up();
    await tester.pump();
  }

  testWidgets('CTRL+SHIFT+V pastes the clipboard; CTRL+SHIFT+C copies the selection', (tester) async {
    String? clipboard = 'ls -la';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;

    await armCtrlShift(tester);
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 350));
    tester.testTextInput.enterText('V');
    await tester.pump();
    await tester.pump();
    expect(String.fromCharCodes(pty.writes), 'ls -la');
    expect(pty.writes, isNot(contains(0x16)));

    // Something on screen, selected, copied.
    pty.outputController.add(Uint8List.fromList('hello world'.codeUnits));
    await tester.pump();
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    final buffer = view.terminal.buffer;
    view.controller!.setSelection(buffer.createAnchor(0, buffer.absoluteCursorY), buffer.createAnchor(5, buffer.absoluteCursorY));
    pty.writes.clear();
    // No tap on the view here: a tap clears the selection. CTRL keeps the
    // keyboard on the terminal by itself.
    await armCtrlShift(tester);
    tester.testTextInput.enterText('C');
    await tester.pump();
    expect(clipboard, 'hello');
    expect(pty.writes, isEmpty); // copying doesn't send ^C to the shell
    pty.dispose();
  });

  testWidgets('terminal tab: key bar with the keyboard only', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory); // opens a terminal, keyboard up
    final keyBar = find.byKey(const ValueKey('key-bar'));
    expect(keyBar, findsOneWidget);
    tester.view.resetViewInsets(); // keyboard dismissed (back gesture)
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(keyBar, findsNothing);
    expect(find.byType(TerminalView), findsOneWidget); // the session stays
    tester.view.viewInsets = FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(keyBar, findsOneWidget);
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('key caps never take the keyboard from the terminal', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.focusNode!.hasFocus, isTrue);
    for (final key in ['CTRL', 'esc', '↑', 'tab', '"', '|']) {
      await tester.tap(find.text(key));
      await tester.pump();
      expect(view.focusNode!.hasFocus, isTrue, reason: 'after $key');
      expect(find.text('esc'), findsOneWidget, reason: 'key bar still up after $key');
    }
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets('CTRL and CTRL+SHIFT with the arrow keys send xterm modified arrows', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    await tester.tap(find.text('CTRL'));
    await tester.pump();
    await tester.tap(find.text('↑'));
    await tester.pump();
    expect(String.fromCharCodes(pty.writes), '\x1b[1;5A');
    pty.writes.clear();
    final g = await tester.startGesture(tester.getCenter(find.text('CTRL')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    await g.moveTo(tester.getCenter(find.text('SHIFT')));
    await g.up();
    await tester.pump();
    await tester.tap(find.text('→'));
    await tester.pump();
    expect(String.fromCharCodes(pty.writes), '\x1b[1;6C');
    pty.writes.clear();
    await tester.tap(find.text('↑')); // CTRL is used up: a plain arrow again
    await tester.pump();
    expect(String.fromCharCodes(pty.writes), '\x1b[A');
    pty.dispose();
  });

  testWidgets('~ is a plain key that types ~; - pops + and types it', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    final keyBar = find.byKey(const ValueKey('key-bar'));
    await tester.tap(find.descendant(of: keyBar, matching: find.text('~')));
    await tester.pump();
    expect(pty.writes, [0x7e]);
    pty.writes.clear();
    final minus = find.descendant(of: keyBar, matching: find.text('-'));
    final g = await tester.startGesture(tester.getCenter(minus));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    await g.moveTo(tester.getCenter(find.byKey(const ValueKey('pop-+'))));
    await tester.pump();
    await g.up();
    await tester.pump();
    expect(pty.writes, [0x2b]);
    expect(factory.sessions, hasLength(1)); // typing +, not a new terminal
    pty.dispose();
  });

  testWidgets('keys with pop-ups wear the CTRL outline; plain keys do not', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    Border? border(Finder label) => (tester
            .widget<DecoratedBox>(
              find.ancestor(of: label, matching: find.byType(DecoratedBox)).first,
            )
            .decoration as BoxDecoration)
        .border as Border?;
    final keyBar = find.byKey(const ValueKey('key-bar'));
    for (final label in [':', '-']) {
      expect(border(find.descendant(of: keyBar, matching: find.text(label))), isNotNull, reason: label);
    }
    for (final label in ['esc', '~']) {
      expect(border(find.descendant(of: keyBar, matching: find.text(label))), isNull, reason: label);
    }
    for (final p in factory.sessions) {
      p.dispose();
    }
  });

  testWidgets(': pops ; and types it; letting go elsewhere types nothing', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    final colon = find.text(':').last;
    var gesture = await tester.startGesture(tester.getCenter(colon));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    await gesture.moveTo(tester.getCenter(find.byKey(const ValueKey('pop-;'))));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(pty.writes, [0x3b]);
    pty.writes.clear();
    gesture = await tester.startGesture(tester.getCenter(colon));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    await gesture.moveTo(tester.getCenter(find.text('esc')));
    await gesture.up();
    await tester.pump();
    expect(pty.writes, isEmpty);
    await tester.tap(colon);
    await tester.pump();
    expect(pty.writes, [0x3a]);
    pty.dispose();
  });

  testWidgets('terminal key caps send terminal bytes', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;

    await tester.tap(find.text('esc'));
    await tester.tap(find.text('↑'));
    await tester.tap(find.text('tab'));
    await tester.tap(find.text('"'));

    expect(pty.writes, [0x1b, 0x1b, 0x5b, 0x41, 0x09, 0x22]);
    pty.dispose();
  });

  testWidgets('CTRL is bordered, sticky, and long-press SHIFT is reachable', (
    tester,
  ) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    final pty = factory.sessions.single;
    final ctrl = find.text('CTRL');
    final border = tester.widget<DecoratedBox>(
      find.ancestor(of: ctrl, matching: find.byType(DecoratedBox)).first,
    );
    expect((border.decoration as BoxDecoration).border, isNotNull);

    await tester.tap(ctrl);
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 350));
    tester.testTextInput.enterText('c');
    await tester.pump();
    expect(pty.writes, contains(0x03));

    pty.writes.clear();
    final gesture = await tester.startGesture(tester.getCenter(ctrl));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    expect(find.text('SHIFT'), findsOneWidget);
    final shift = tester.getCenter(find.text('SHIFT'));
    await gesture.moveTo(shift);
    await gesture.up();
    await tester.pump();
    expect(find.text('SHIFT'), findsNothing);

    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 350));
    tester.testTextInput.enterText('D');
    await tester.pump();
    // Ctrl+Shift+letter sends the letter's control byte (C and V are copy and
    // paste, tested separately): Ctrl+Shift+D is EOF, 0x04.
    expect(pty.writes, contains(0x04));

    pty.writes.clear();
    final elsewhere = await tester.startGesture(tester.getCenter(ctrl));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600)); // the header flight lands
    // Up and to the side (over `/`, not the SHIFT cap above CTRL).
    await elsewhere.moveTo(tester.getCenter(find.text('/')));
    await elsewhere.up();
    await tester.pump();
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 350));
    tester.testTextInput.enterText('c');
    await tester.pump();
    expect(pty.writes, contains(0x03));
    pty.dispose();
  });

  testWidgets('idle terminal schedules no transient frames', (tester) async {
    final factory = _FakePtyFactory();
    await _pumpTerminal(tester, factory);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    factory.sessions.single.dispose();
  });

  testWidgets('the home log shows its newest line on every return to home', (tester) async {
    final factory = _FakePtyFactory();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: FakeShell(), ptyFactory: factory.call),
      ),
    );
    await tester.pump();
    // More lines than the log can show.
    for (var i = 0; i < 40; i++) {
      await tester.enterText(find.byType(EditableText), 'line-$i');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    final log = find.byKey(const ValueKey('home-log'));
    bool onScreen(String text) {
      final f = find.descendant(of: log, matching: find.text('\$ $text'));
      if (f.evaluate().isEmpty) return false;
      final r = tester.getRect(f);
      final box = tester.getRect(log);
      return r.top >= box.top && r.bottom <= box.bottom;
    }

    expect(onScreen('line-39'), isTrue);
    expect(onScreen('line-0'), isFalse);

    // Into a terminal and back: the newest line, not the top of the log.
    await _openTerminalViaTab(tester);
    await tester.tap(_tab('~'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(onScreen('line-39'), isTrue, reason: 'back from a tab');

    // Scrolled up to read: a resize (keyboard) doesn't pull it back down.
    await tester.drag(log, const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(onScreen('line-39'), isFalse);
    tester.view.viewInsets = FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.pump();
    expect(onScreen('line-39'), isFalse, reason: 'it stays where it was read');
    tester.view.resetViewInsets();

    // Leaving the launcher and coming back (Home): the newest line again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(onScreen('line-39'), isTrue, reason: 'back from another app');
    for (final p in factory.sessions) {
      p.dispose();
    }
  });
}
