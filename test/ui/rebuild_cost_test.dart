// How much of the tree an unrelated change rebuilds. The launcher's shell
// rebuilds for every streamed line, key and focus change; what must not
// happen is every widget that reads the theme rebuilding with it.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

int _rebuilt = 0;

/// Runs [change], pumps one frame: the widgets rebuilt, and the time it took.
Future<({int widgets, int us})> _cost(
  WidgetTester tester,
  VoidCallback change,
) async {
  _rebuilt = 0;
  debugOnRebuildDirtyWidget = (_, _) => _rebuilt++;
  change();
  final w = Stopwatch()..start();
  await tester.pump();
  w.stop();
  debugOnRebuildDirtyWidget = null;
  return (widgets: _rebuilt, us: w.elapsedMicroseconds);
}

Future<void> openHistory(WidgetTester tester) async {
  await tester.enterText(find.byType(EditableText).first, 'history');
  await tester.testTextInput.receiveAction(TextInputAction.done);
}

int _median(List<int> v) => (v..sort())[v.length ~/ 2];

void main() {
  final report = <String>[];
  tearDownAll(() {
    final out = Platform.environment['TL_PERF_OUT'];
    if (out != null) File(out).writeAsStringSync('${report.join('\n')}\n');
  });

  Future<FakeShell> pumpShell(WidgetTester tester) async {
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(412 * 2.625, 892 * 2.625);
    addTearDown(tester.view.reset);
    final shell = FakeShell();
    addTearDown(shell.dispose);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.cocoaDark,
        home: TerminalShell(
          shell: shell,
          clock: () => DateTime(2026, 1, 1, 12, 0, 30),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return shell;
  }

  testWidgets('a line logged on home', (tester) async {
    await pumpShell(tester);
    final agent = homeAgentOf(tester.state(find.byType(TerminalShell)));
    final widgets = <int>[], us = <int>[];
    for (var i = 0; i < 30; i++) {
      final c = await _cost(tester, () => agent.log([LogLine('line $i')]));
      widgets.add(c.widgets);
      us.add(c.us);
    }
    report.add('log line: ${_median(widgets)} widgets, ${_median(us)} us');
    // No blob shows the log: nothing on home has a reason to rebuild.
    expect(widgets, everyElement(0));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('a reply streaming under the open full message', (tester) async {
    await pumpShell(tester);
    final agent = homeAgentOf(tester.state(find.byType(TerminalShell)));
    agent.log([
      const LogLine('write a long story', LineKind.command),
      for (var i = 0; i < 1500; i++)
        LogLine('reply line $i with some words in it to lay out'),
    ]);
    await tester.pump();
    await openHistory(tester);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('history-row-0')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('blob-full-entry')), findsOneWidget);
    // The first paragraph's text, laid out once and left alone after.
    final first = find
        .descendant(
          of: find.byKey(const ValueKey('agent-viewer-text')),
          matching: find.byType(RichText),
        )
        .first;
    final before = tester.widget(first);
    final widgets = <int>[], us = <int>[];
    for (var i = 0; i < 20; i++) {
      final c = await _cost(tester, () => agent.log([LogLine('streamed $i')]));
      widgets.add(c.widgets);
      us.add(c.us);
    }
    expect(tester.widget(first), same(before));
    expect(find.textContaining('streamed 19', findRichText: true), findsOneWidget);
    report.add('streamed line (1500 shown): ${_median(widgets)} widgets, ${_median(us)} us');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('history of 100 entries', (tester) async {
    await pumpShell(tester);
    final agent = homeAgentOf(tester.state(find.byType(TerminalShell)));
    agent.log([
      for (var i = 0; i < 100; i++) ...[
        LogLine('command $i', LineKind.command),
        LogLine('output of $i'),
      ],
    ]);
    await tester.pump();
    await openHistory(tester);
    final first = await _cost(tester, () {});
    await tester.pump(const Duration(seconds: 1));
    final c = await _cost(tester, () => agent.log([const LogLine('more')]));
    // The rows on screen (and just past it), not all hundred.
    expect(find.byKey(const ValueKey('history-row-99')), findsOneWidget);
    expect(find.byKey(const ValueKey('history-row-0'), skipOffstage: false), findsNothing);
    expect(c.widgets, lessThan(900));
    report.add('history: open ${first.widgets} widgets, ${first.us} us; '
        'a line while open: ${c.widgets} widgets, ${c.us} us');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
