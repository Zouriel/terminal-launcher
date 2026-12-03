import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/engine/puzzles.dart';
import 'package:terminal_launcher/ui/unblock_puzzle.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

/// Records every puzzle handed out so the test knows the answer on screen.
class _Recording extends PuzzleGenerator {
  _Recording() : super(math.Random(11));
  final given = <Puzzle>[];
  @override
  Puzzle next() => _add(super.next());
  Puzzle _add(Puzzle p) {
    given.add(p);
    return p;
  }
}

void main() {
  Future<({Future<bool> result, _Recording gen})> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    final gen = _Recording()..given.add(const Puzzle(question: '', answer: ''));
    late Future<bool> result;
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: Builder(
        builder: (context) => UiButton(
          label: 'open',
          onPressed: () => result = showUnblockPuzzle(context, 'instagram', generator: gen),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return (result: result, gen: gen);
  }

  Future<void> answer(WidgetTester tester, String text) async {
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('puzzle-answer')), matching: find.byType(EditableText)), text);
    await tester.tap(find.byKey(const ValueKey('puzzle-check')));
    await tester.pumpAndSettle();
  }

  String progress(WidgetTester tester) =>
      tester.widget<UiText>(find.byKey(const ValueKey('puzzle-progress'))).text;

  testWidgets('three right answers in a row unblock', (tester) async {
    final o = await open(tester);
    expect(find.text('Unblock reels'), findsOneWidget);
    expect(find.textContaining('instagram'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      final shown = o.gen.given.last;
      expect(tester.widget<UiText>(find.byKey(const ValueKey('puzzle-question'))).text, shown.question);
      await answer(tester, shown.answer);
      expect(progress(tester), '${i + 1} of 3 solved');
    }
    await answer(tester, o.gen.given.last.answer);
    expect(find.text('Unblock reels'), findsNothing);
    expect(await o.result, isTrue);
  });

  testWidgets('a wrong answer starts again with a new puzzle', (tester) async {
    final o = await open(tester);
    await answer(tester, o.gen.given.last.answer);
    await answer(tester, o.gen.given.last.answer);
    expect(progress(tester), '2 of 3 solved');
    final before = o.gen.given.length;
    await answer(tester, '${o.gen.given.last.answer}7');
    expect(progress(tester), contains('back to 0'));
    expect(o.gen.given.length, before + 1);
    // Still needs three more.
    await answer(tester, o.gen.given.last.answer);
    await answer(tester, o.gen.given.last.answer);
    expect(find.text('Unblock reels'), findsOneWidget);
    await answer(tester, o.gen.given.last.answer);
    expect(await o.result, isTrue);
  });

  testWidgets('keep blocked, the close button and the back button all keep the block', (tester) async {
    var o = await open(tester);
    await tester.tap(find.byKey(const ValueKey('puzzle-keep')));
    await tester.pumpAndSettle();
    expect(await o.result, isFalse);

    o = await open(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('close', caseSensitive: false)).first);
    await tester.pumpAndSettle();
    expect(await o.result, isFalse);

    o = await open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await o.result, isFalse);
  });

  testWidgets('tapping outside does not close it', (tester) async {
    final o = await open(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Unblock reels'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('puzzle-keep')));
    await tester.pumpAndSettle();
    expect(await o.result, isFalse);
  });
}
