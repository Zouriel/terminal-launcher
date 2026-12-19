import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show GestureSettings;

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

/// Owner-reported (1.10.57): open the history, open an entry, go back, and
/// the list no longer scrolls: any drag on it slid the last opened entry back
/// in. An animated back ended the slide with `animateTo(0)`, whose status is
/// "completed", not "dismissed", so the open entry was never let go; the
/// detail's swipe-back recognizer stayed armed over the list and its cancel
/// (any touch that wasn't a sideways drag) slid that entry in again.

final _fullEntry = find.byKey(const ValueKey('blob-full-entry'));
final _history = find.byKey(const ValueKey('blob-history'));
final _viewerBack = find.byKey(const ValueKey('agent-viewer-back'));

class _FakePty implements TerminalPty {
  final _out = StreamController<Uint8List>.broadcast();
  final _exit = Completer<int>();
  @override
  Stream<Uint8List> get output => _out.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  bool kill() {
    if (!_exit.isCompleted) _exit.complete(0);
    return true;
  }

  @override
  void resize(int rows, int columns) {}
  @override
  void write(Uint8List data) {}
}

TerminalPty _fakePtyFactory({
  required String home,
  required int rows,
  required int columns,
  required TerminalPtySpec spec,
}) => _FakePty();

Future<void> _frames(WidgetTester tester, [int ms = 700]) async {
  await tester.pump();
  for (var t = 0; t < ms; t += 100) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<HomeAgent> _pump(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  tester.view.gestureSettings = GestureSettings(
    physicalTouchSlop: 8 * tester.view.devicePixelRatio,
  );
  addTearDown(tester.view.resetGestureSettings);
  final shell = FakeShell();
  await shell.updateSettings(const Settings());
  addTearDown(shell.dispose);
  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.dark,
      home: TerminalShell(
        shell: shell,
        ptyFactory: _fakePtyFactory,
        clock: () => DateTime(2026, 12, 11, 9, 41),
      ),
    ),
  );
  await _frames(tester, 300);
  final agent = homeAgentOf(
    tester.state<State<TerminalShell>>(find.byType(TerminalShell)),
  );
  for (var i = 0; i < 30; i++) {
    agent.log([LogLine('echo item$i', LineKind.command), LogLine('item$i')]);
  }
  await tester.enterText(find.byType(EditableText).first, 'history');
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _frames(tester, 600);
  expect(_history, findsOneWidget);
  return agent;
}

ScrollPosition _listPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _history, matching: find.byType(Scrollable)),
    )
    .position;

/// The row on screen nearest the list's middle (whatever the scroll).
Finder _middleRow(WidgetTester tester) {
  final list = tester.getRect(
    find.descendant(of: _history, matching: find.byType(Scrollable)),
  );
  Finder? best;
  var bestDist = double.infinity;
  for (var i = 0; i < 100; i++) {
    final row = find.byKey(ValueKey('history-row-$i'));
    if (row.evaluate().isEmpty) continue;
    final r = tester.getRect(row);
    // Wholly inside the list's viewport.
    if (r.top < list.top || r.bottom > list.bottom) continue;
    final d = (r.center.dy - list.center.dy).abs();
    if (d < bestDist) {
      bestDist = d;
      best = row;
    }
  }
  if (best == null) fail('no row inside the list');
  return best;
}

String _openTitle(WidgetTester tester) => find
    .descendant(of: _fullEntry, matching: find.byType(Text))
    .evaluate()
    .map((e) => (e.widget as Text).data ?? '')
    .firstWhere((t) => t.startsWith(r'$ '), orElse: () => '');

enum _Back { system, arrow, swipe }

Future<void> _goBack(WidgetTester tester, _Back how) async {
  switch (how) {
    case _Back.system:
      await tester.binding.handlePopRoute();
    case _Back.arrow:
      await tester.tap(_viewerBack);
    case _Back.swipe:
      await tester.fling(_fullEntry, const Offset(240, 0), 900);
  }
  await _frames(tester);
  expect(_fullEntry, findsNothing, reason: 'back ($how) shows the list');
  expect(_history, findsOneWidget);
}

/// A slow vertical drag that starts on a row (as a finger scrolling does).
Future<void> _dragOnRow(WidgetTester tester, Offset by) async {
  final start = tester.getCenter(_middleRow(tester));
  await tester.timedDragFrom(start, by, const Duration(milliseconds: 400));
  await _frames(tester);
}

void main() {
  for (final how in _Back.values) {
    testWidgets('after open and back ($how), a drag on a row scrolls the list '
        'and opens nothing, 5 times over', (tester) async {
      await _pump(tester);
      var down = true;
      for (var cycle = 0; cycle < 5; cycle++) {
        // A tap opens the row it lands on.
        final row = _middleRow(tester);
        final key = (row.evaluate().single.widget.key as ValueKey<String>).value;
        final index = int.parse(key.substring('history-row-'.length));
        await tester.tap(row);
        await _frames(tester);
        expect(_fullEntry, findsOneWidget, reason: 'cycle $cycle: tap opens');
        expect(_openTitle(tester), '\$ echo item$index');

        await _goBack(tester, how);

        // Scroll: down (older) first, then back up, alternating.
        final before = _listPosition(tester).pixels;
        await _dragOnRow(tester, Offset(0, down ? 160 : -160));
        expect(
          _fullEntry,
          findsNothing,
          reason: 'cycle $cycle: a drag after back ($how) must not open an entry',
        );
        expect(_history, findsOneWidget);
        expect(
          (_listPosition(tester).pixels - before).abs(),
          greaterThan(60),
          reason: 'cycle $cycle: the drag scrolled the list ($before -> '
              '${_listPosition(tester).pixels})',
        );
        down = !down;

        // A plain tap on empty-of-rows header space doesn't open one either.
        await tester.tapAt(
          tester.getTopLeft(_history) + const Offset(30, 6),
        );
        await _frames(tester);
        expect(_fullEntry, findsNothing, reason: 'cycle $cycle: header tap');
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  }
}
