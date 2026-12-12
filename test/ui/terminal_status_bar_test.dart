import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show GestureSettings;

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

/// Round 5 items 1-2: in a terminal tab the agent's status is one line at the
/// rail (no blob springing over the terminal); a tap on the rail shows what
/// the agent is doing (or did last), a long press the history.

class _FakePty implements TerminalPty {
  final outputController = StreamController<Uint8List>.broadcast();
  final exit = Completer<int>();

  @override
  Stream<Uint8List> get output => outputController.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  bool kill() {
    if (!exit.isCompleted) exit.complete(-15);
    return true;
  }

  @override
  void resize(int rows, int columns) {}
  @override
  void write(Uint8List data) {}

  void dispose() {
    outputController.close();
    if (!exit.isCompleted) exit.complete(0);
  }
}

final _ptys = <_FakePty>[];

TerminalPty _ptyFactory({required String home, required int rows, required int columns, required TerminalPtySpec spec}) {
  final pty = _FakePty();
  _ptys.add(pty);
  return pty;
}

final _bar = find.byKey(const ValueKey('agent-status-bar'));
final _agentBlob = find.byKey(const ValueKey('blob-agent'));
final _history = find.byKey(const ValueKey('blob-history'));
final _blob = find.byKey(const ValueKey('rail-blob'));

Future<void> _frames(WidgetTester tester, [int ms = 900]) async {
  await tester.pump();
  for (var t = 0; t < ms; t += 100) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<HomeAgent> _pump(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  tester.view.gestureSettings = GestureSettings(physicalTouchSlop: 8 * tester.view.devicePixelRatio);
  addTearDown(tester.view.resetGestureSettings);
  final shell = FakeShell();
  addTearDown(shell.dispose);
  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.cocoaDark,
      home: TerminalShell(shell: shell, ptyFactory: _ptyFactory, clock: () => DateTime(2026, 12, 10, 9, 41)),
    ),
  );
  await tester.pump();
  addTearDown(() {
    for (final p in _ptys) {
      p.dispose();
    }
    _ptys.clear();
  });
  return homeAgentOf(tester.state<State<TerminalShell>>(find.byType(TerminalShell)));
}

/// The page the rail shows: 0 home, 1.. the terminal tabs.
int _railPage(WidgetTester tester) {
  final label = tester
      .widgetList<Semantics>(find.byType(Semantics))
      .map((s) => s.properties.label ?? '')
      .firstWhere((l) => l.startsWith('home, ') || l.startsWith('terminal tab '));
  final m = RegExp(r'^terminal tab (\d+) of').firstMatch(label);
  return m == null ? 0 : int.parse(m.group(1)!);
}

Future<void> _openTab(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await _frames(tester, 600);
  await tester.tap(find.byKey(const ValueKey('home-new-tab')));
  await _frames(tester, 1300);
  FocusManager.instance.primaryFocus?.unfocus();
  await _frames(tester, 300);
  expect(_railPage(tester), 1);
}

/// One sideways swipe (the only way to change tabs).
Future<void> _swipe(WidgetTester tester, int step) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  final g = await tester.startGesture(const Offset(195, 300));
  for (var i = 0; i < 4; i++) {
    await g.moveBy(Offset(step > 0 ? -50 : 50, 0));
  }
  await g.up();
  await _frames(tester, 1300);
}

String _barText(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('agent-status-bar-text'))).textSpan!.toPlainText();

/// Taps whatever is on top at [target]'s centre, after checking that it is [owner].
Future<void> _tapOn(WidgetTester tester, Finder target, {Finder? owner}) async {
  final at = tester.getCenter(target.first);
  if (owner != null) {
    expect(tester.hitTestOnBinding(at).path.map((e) => e.target), contains(tester.renderObject(owner.first)));
  }
  await tester.tapAt(at);
  await _frames(tester);
}

void main() {
  testWidgets('a terminal tab: a working agent shows the one-line status bar, not the blob; a tap opens the blob', (tester) async {
    final agent = await _pump(tester);
    await _openTab(tester);

    agent.activity.value = const AgentActivity(ActivityState.running, title: r'$ flutter test', detail: 'Bash');
    await _frames(tester);
    expect(_bar, findsOneWidget, reason: 'the status is a bar at the rail');
    expect(_blob, findsNothing, reason: 'no blob springs over the terminal');
    expect(_barText(tester), contains(r'$ flutter test'));

    // One line, sitting on the rail: it covers one terminal line at most.
    final bar = tester.getRect(_bar);
    final rail = tester.getRect(find.byKey(const ValueKey('dot-rail')));
    expect(bar.height, lessThanOrEqualTo(18));
    expect(bar.bottom, inInclusiveRange(rail.top - 1, rail.top + 5));
    expect(bar.top, greaterThan(rail.top - 20));
    expect(tester.getSize(find.byKey(const ValueKey('agent-status-bar-text'))).height, lessThanOrEqualTo(16), reason: 'one line');

    // The bar follows the agent, still without a blob.
    agent.activity.value = const AgentActivity(ActivityState.reading, title: 'reading', detail: 'lib/main.dart');
    await _frames(tester, 2500);
    expect(_barText(tester), 'reading  lib/main.dart');
    expect(_blob, findsNothing);

    // A tap on the bar springs the full blob open (the bar steps aside).
    await _tapOn(tester, find.byKey(const ValueKey('agent-status-bar-text')), owner: _bar);
    expect(_agentBlob, findsOneWidget);
    expect(find.descendant(of: _agentBlob, matching: find.text('reading')), findsOneWidget);
    expect(_bar, findsNothing);
    // Opened by the owner, it follows the agent and stays.
    agent.activity.value = const AgentActivity(ActivityState.editing, title: 'editing', detail: 'lib/app.dart');
    await _frames(tester, 2500);
    expect(find.descendant(of: _agentBlob, matching: find.text('editing')), findsOneWidget);

    // Tapping the rail again closes it; the bar is back while the agent works.
    await _tapOn(tester, find.byKey(const ValueKey('rail-blob-pill')));
    expect(_blob, findsNothing);
    expect(_bar, findsOneWidget);

    // A tap on the rail itself opens it too; a tap outside closes it.
    await _tapOn(tester, find.byKey(const ValueKey('rail-stats-left')), owner: find.byKey(const ValueKey('dot-rail-tap')));
    expect(_agentBlob, findsOneWidget);
    await tester.tapAt(const Offset(4, 300));
    await _frames(tester);
    expect(_blob, findsNothing);
    expect(_railPage(tester), 1, reason: 'no tap ever changes the tab');

    // Done: a short while on the bar, then it goes; no blob at any time.
    agent.activity.value = const AgentActivity(ActivityState.done, title: 'done', detail: 'All set.');
    await _frames(tester);
    expect(_bar, findsOneWidget);
    expect(_barText(tester), 'done  All set.');
    expect(_blob, findsNothing);
    await _frames(tester, 4200);
    expect(_bar, findsNothing);
    expect(_blob, findsNothing);
  });

  testWidgets('a terminal tab: needs you and failed stay on the bar until tapped', (tester) async {
    final agent = await _pump(tester);
    await _openTab(tester);

    for (final a in const [
      AgentActivity(ActivityState.needsYou, title: 'needs you', detail: 'Send it now?'),
      AgentActivity(ActivityState.failed, title: 'failed', detail: 'boom'),
    ]) {
      agent.activity.value = a;
      await _frames(tester, 8000);
      expect(_bar, findsOneWidget, reason: '${a.state} is sticky');
      expect(_blob, findsNothing, reason: '${a.state}: no blob by itself');
      await _tapOn(tester, _bar, owner: _bar);
      expect(find.descendant(of: _agentBlob, matching: find.text(a.title)), findsOneWidget);
      // Round 9 item 1: tapping the compact blob opens the full message; tapping
      // outside closes it in a terminal tab and marks the sticky state seen.
      await _tapOn(tester, _agentBlob);
      expect(find.byKey(const ValueKey('blob-full-agent')), findsOneWidget);
      await tester.tapAt(const Offset(195, 120));
      await _frames(tester);
      expect(_blob, findsNothing);
      expect(_bar, findsNothing, reason: '${a.state}: seen, it does not come back');
      expect(agent.activity.value.state, ActivityState.idle);
    }
  });

  testWidgets('home still springs the blob by itself; a tab folds it into the bar and home springs it again', (tester) async {
    final agent = await _pump(tester);
    agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking', detail: 'claude');
    await _frames(tester);
    expect(_agentBlob, findsOneWidget, reason: 'home: the blob springs open');
    expect(_bar, findsNothing);

    await _openTab(tester);
    expect(_blob, findsNothing, reason: 'in a tab the blob folds away');
    expect(_bar, findsOneWidget);
    expect(_barText(tester), 'thinking  claude');

    await _swipe(tester, -1);
    expect(_railPage(tester), 0);
    expect(_agentBlob, findsOneWidget, reason: 'back home it springs open again');
    expect(_bar, findsNothing);
  });

  testWidgets('a rail tap shows the current activity, idle the last one (or none yet); a long press shows history', (tester) async {
    final agent = await _pump(tester);
    FocusManager.instance.primaryFocus?.unfocus();
    await _frames(tester);
    final railTap = find.byKey(const ValueKey('dot-rail-tap'));
    final stats = find.byKey(const ValueKey('rail-stats-left'));

    // Never ran: a quiet line.
    await _tapOn(tester, stats, owner: railTap);
    expect(find.byKey(const ValueKey('blob-agent-empty')), findsOneWidget);
    expect(find.text('no agent activity yet'), findsOneWidget);
    expect(_history, findsNothing, reason: 'a tap is not history any more');
    await _tapOn(tester, find.byKey(const ValueKey('rail-blob-pill')));
    expect(_blob, findsNothing, reason: 'a second tap closes it');

    // Working: what it is doing now.
    agent.activity.value = const AgentActivity(ActivityState.web, title: 'searching web', detail: 'flutter docs');
    await _frames(tester);
    await _tapOn(tester, find.byKey(const ValueKey('rail-blob-pill')));
    expect(_blob, findsNothing, reason: 'the tap closed the sprung blob');
    await _tapOn(tester, stats, owner: railTap);
    expect(find.descendant(of: _agentBlob, matching: find.text('searching web')), findsOneWidget);
    // Round 9: a tap on the working blob opens the full message; outside
    // returns it to the compact one-line state on the rail, and the rail pill closes it.
    await _tapOn(tester, _agentBlob);
    expect(find.byKey(const ValueKey('blob-full-agent')), findsOneWidget);
    await tester.tapAt(const Offset(195, 120));
    await _frames(tester);
    expect(_agentBlob, findsOneWidget);
    await _tapOn(tester, find.byKey(const ValueKey('rail-blob-pill')));
    expect(_blob, findsNothing);

    // Finished: round 9 item 1b opens straight to the full message on home;
    // tapping outside returns to compact, rail pill closes and marks seen.
    agent.activity.value = const AgentActivity(ActivityState.done, title: 'done', detail: 'All set.');
    await _frames(tester, 300);
    expect(find.byKey(const ValueKey('blob-full-agent')), findsOneWidget);
    await tester.tapAt(const Offset(195, 120));
    await _frames(tester);
    expect(_agentBlob, findsOneWidget);
    await _tapOn(tester, find.byKey(const ValueKey('rail-blob-pill')));
    expect(_blob, findsNothing);
    expect(agent.activity.value.state, ActivityState.idle);
    await _tapOn(tester, stats, owner: railTap);
    expect(find.descendant(of: _agentBlob, matching: find.text('done')), findsOneWidget);
    expect(find.descendant(of: _agentBlob, matching: find.text('All set.')), findsOneWidget);

    // A long press on the open blob's pill: history.
    await tester.longPressAt(tester.getCenter(find.byKey(const ValueKey('rail-blob-pill'))));
    await _frames(tester);
    expect(_history, findsOneWidget);
    await tester.tapAt(const Offset(4, 300));
    await _frames(tester);
    expect(_blob, findsNothing);

    // A long press on the rail: history; and in a terminal tab, idle, a tap shows the last activity.
    await tester.longPressAt(tester.getCenter(stats));
    await _frames(tester);
    expect(_history, findsOneWidget);
    await tester.tapAt(const Offset(4, 300));
    await _frames(tester);
    await _openTab(tester);
    await _tapOn(tester, find.byKey(const ValueKey('rail-stats-left')), owner: railTap);
    expect(find.descendant(of: _agentBlob, matching: find.text('All set.')), findsOneWidget);
    expect(_railPage(tester), 1);
  });
}
