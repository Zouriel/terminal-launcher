import 'dart:math' as math;
import 'dart:ui' show GestureSettings;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;
import 'fake_shell.dart';

/// Round 7: every home command's output shows in the command blob (the
/// agent-side commands printed nothing on the phone), and every blob opens
/// its full message.

final _cmdBlob = find.byKey(const ValueKey('blob-command'));
final _agentBlob = find.byKey(const ValueKey('blob-agent'));
final _fullAgent = find.byKey(const ValueKey('blob-full-agent'));
final _fullEntry = find.byKey(const ValueKey('blob-full-entry'));
final _history = find.byKey(const ValueKey('blob-history'));

Future<void> _frames(WidgetTester tester, [int ms = 900]) async {
  await tester.pump();
  for (var t = 0; t < ms; t += 100) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _setup(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  tester.view.gestureSettings = GestureSettings(physicalTouchSlop: 8 * tester.view.devicePixelRatio);
  addTearDown(tester.view.resetGestureSettings);
}

Future<void> _type(WidgetTester tester, String line) async {
  await tester.enterText(find.byType(EditableText).first, line);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _frames(tester, 600);
}

String _blobText(WidgetTester tester, Finder of) => find
    .descendant(of: of, matching: find.byType(Text))
    .evaluate()
    .map((e) => (e.widget as Text).data ?? (e.widget as Text).textSpan?.toPlainText() ?? '')
    .join('\n');

/// Taps [target]'s centre after checking nothing covers it.
Future<void> _tapOn(WidgetTester tester, Finder target) async {
  final at = tester.getCenter(target.first);
  expect(tester.hitTestOnBinding(at).path.map((e) => e.target), contains(tester.renderObject(target.first)));
  await tester.tapAt(at);
  await _frames(tester);
}

void main() {
  group('home commands show their output in the command blob (real shell)', () {
    Future<void> pumpReal(WidgetTester tester) async {
      await _setup(tester);
      final p = FakePlatform();
      final shell = Shell(platform: p, store: MemoryFileStore());
      await tester.pumpWidget(UiApp(theme: UiThemeName.dark, home: TerminalShell(shell: shell, platform: p)));
      await _frames(tester, 500);
    }

    for (final (cmd, expected) in [
      ('agent status', 'the agent runs in Linux'),
      ('agent', 'the agent runs in Linux'),
      ('agent stop', 'nothing is running'),
      ('xyzzy', 'command not found: xyzzy'),
      ('help', 'help'),
    ]) {
      testWidgets('`$cmd`', (tester) async {
        await pumpReal(tester);
        await _type(tester, cmd);
        expect(_cmdBlob, findsOneWidget, reason: '`$cmd` printed something: it shows');
        final text = _blobText(tester, _cmdBlob);
        expect(text, contains('\$ $cmd'));
        expect(text, contains(expected));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      });
    }

    testWidgets('a full log (500 lines) still shows the next command\'s output', (tester) async {
      await pumpReal(tester);
      final agent = homeAgentOf(tester.state<State<TerminalShell>>(find.byType(TerminalShell)));
      agent.log([for (var i = 0; i < 600; i++) LogLine('old line $i')]);
      await _frames(tester, 300);
      await _type(tester, 'agent stop');
      expect(_cmdBlob, findsOneWidget);
      expect(_blobText(tester, _cmdBlob), contains('nothing is running'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('an error stays until tapped; a short answer folds away by itself', (tester) async {
      await pumpReal(tester);
      await _type(tester, 'agent status');
      await _frames(tester, 4000);
      expect(_cmdBlob, findsOneWidget, reason: 'errors stay');
      await _type(tester, 'agent stop');
      expect(_blobText(tester, _cmdBlob), contains('nothing is running'));
      await _frames(tester, 3500);
      expect(_cmdBlob, findsNothing, reason: 'a one-line answer shrinks back after 2.5 s');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('full messages', () {
    Future<(HomeAgent, FakeShell)> pumpFake(WidgetTester tester) async {
      await _setup(tester);
      final shell = FakeShell();
      addTearDown(shell.dispose);
      await tester.pumpWidget(
        UiApp(theme: UiThemeName.dark, home: TerminalShell(shell: shell, clock: () => DateTime(2026, 12, 10, 9, 41))),
      );
      await tester.pump();
      return (homeAgentOf(tester.state<State<TerminalShell>>(find.byType(TerminalShell))), shell);
    }

    final longLine = 'The build failed because ${'the generated file is stale and ' * 6}needs a rebuild.';

    testWidgets('tapping the working agent blob opens the full answer, which streams as it grows', (tester) async {
      final (agent, _) = await pumpFake(tester);
      agent.log([const LogLine('why did the build fail', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking', detail: 'reading the log');
      await _frames(tester);
      expect(_agentBlob, findsOneWidget);

      await _tapOn(tester, _agentBlob);
      expect(_fullAgent, findsOneWidget, reason: 'a tap opens the full text');
      expect(find.descendant(of: _fullAgent, matching: find.byType(SelectableRegion)), findsOneWidget, reason: 'selectable');
      expect(find.descendant(of: _fullAgent, matching: find.byType(Scrollable)), findsOneWidget, reason: 'scrolls');

      // Streams: more of the answer arrives and shows without reopening.
      agent.log([LogLine(longLine)]);
      agent.activity.value = const AgentActivity(ActivityState.running, title: 'answering', detail: 'The build failed because…');
      await _frames(tester, 300);
      expect(find.textContaining(longLine, findRichText: true), findsWidgets);
      agent.log([const LogLine('Run the generator again, then rebuild.')]);
      await _frames(tester, 300);
      expect(find.textContaining('Run the generator again', findRichText: true), findsWidgets);
      expect(_fullAgent, findsOneWidget, reason: 'stays open while the agent works');

      // Done: still open; a tap outside returns to compact, pill tap closes.
      agent.activity.value = const AgentActivity(ActivityState.done, title: 'done');
      await _frames(tester);
      expect(_fullAgent, findsOneWidget);
      await tester.tapAt(const Offset(195, 120));
      await _frames(tester);
      expect(_fullAgent, findsNothing);
      expect(_agentBlob, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    String show(String title) =>
        'agentShow:{"v":2,"title":"$title","blocks":[{"id":"a","type":"text","nodes":[{"t":"p","runs":[{"text":"A canvas."}]}]}]}';
    final canvas = find.byKey(const ValueKey('agent-canvas'));
    final barrier = find.byKey(const ValueKey('blob-dismiss'));

    Future<(HomeAgent, FakePlatform)> pumpWithPlatform(WidgetTester tester) async {
      await _setup(tester);
      final shell = FakeShell();
      addTearDown(shell.dispose);
      final p = FakePlatform();
      addTearDown(p.eventsController.close);
      await tester.pumpWidget(UiApp(theme: UiThemeName.dark, home: TerminalShell(shell: shell, platform: p)));
      await _frames(tester, 300);
      return (homeAgentOf(tester.state<State<TerminalShell>>(find.byType(TerminalShell))), p);
    }

    testWidgets('home after a canvas is free at once: the words that end the run do not cover it', (tester) async {
      final (agent, p) = await pumpWithPlatform(tester);
      agent.log([const LogLine('show me the plan', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking');
      await _frames(tester, 300);
      p.eventsController.add(show('plan'));
      await _frames(tester);
      expect(canvas, findsOneWidget);
      p.eventsController.add('homePressed');
      await _frames(tester);
      expect(canvas, findsNothing);
      agent.log([const LogLine('Here is the plan.')]);
      agent.activity.value = const AgentActivity(ActivityState.done, title: 'done', detail: 'Here is the plan.');
      await _frames(tester);
      expect(_fullAgent, findsNothing);
      expect(barrier, findsNothing, reason: 'swipes and long presses reach home');
      expect(_agentBlob, findsOneWidget, reason: 'said small');
      await _frames(tester, 5000);
      expect(_agentBlob, findsNothing);
      // The next answer, without a canvas, opens in full as ever.
      agent.log([const LogLine('and the cost?', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking');
      await _frames(tester, 300);
      agent.log([const LogLine('About 40.')]);
      agent.activity.value = const AgentActivity(ActivityState.done, title: 'done', detail: 'About 40.');
      await _frames(tester);
      expect(_fullAgent, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a canvas that came as the launcher was leaving is closed by the Home press back', (tester) async {
      final (_, p) = await pumpWithPlatform(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      p.eventsController.add(show('late'));
      await tester.pump();
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      p.eventsController.add('homeReturned');
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await _frames(tester);
      expect(canvas, findsNothing);
      expect(barrier, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a request handed to a helper is a small note that goes by itself', (tester) async {
      final (agent, _) = await pumpWithPlatform(tester);
      agent.log([const LogLine('build it', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.running, title: 'make');
      await _frames(tester, 300);
      agent.activity.value = const AgentActivity(ActivityState.done, title: HomeAgent.handedOverTitle, detail: HomeAgent.handedOver);
      await _frames(tester);
      expect(_agentBlob, findsOneWidget);
      expect(barrier, findsNothing);
      await _frames(tester, 5000);
      expect(_agentBlob, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a reply that came while another app was in front opens in full back home', (tester) async {
      final (agent, _) = await pumpFake(tester);
      agent.log([const LogLine('what time is it in Tokyo', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking');
      await _frames(tester);
      // The user goes to another app; the launcher draws no frames there.
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      agent.log([const LogLine('It is 9 in the evening in Tokyo.')]);
      agent.activity.value = const AgentActivity(ActivityState.done, title: 'done');
      // Back home.
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await _frames(tester);
      expect(_fullAgent, findsOneWidget, reason: 'the unseen reply opens as when it arrives on home');
      expect(find.textContaining('9 in the evening', findRichText: true), findsWidgets);
      // Leaving and coming back again doesn't reopen a reply already seen.
      await tester.tapAt(const Offset(195, 120));
      await _frames(tester);
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await _frames(tester);
      expect(_fullAgent, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a history row opens that entry\'s full message, with a way back to the list', (tester) async {
      final (agent, _) = await pumpFake(tester);
      agent.log([const LogLine('agent status', LineKind.command), LogLine(longLine), const LogLine('second line of output'), for (var i = 0; i < 60; i++) LogLine('row $i')]);
      agent.log([const LogLine('pwd', LineKind.command), const LogLine('~')]);
      await _type(tester, 'history');
      expect(_history, findsOneWidget);

      await _tapOn(tester, find.byKey(const ValueKey('history-row-0')));
      expect(_fullEntry, findsOneWidget);
      final text = _blobText(tester, _fullEntry);
      expect(text, contains(r'$ agent status'));
      expect(text, contains(longLine));
      expect(text, contains('second line of output'));

      // Scrolled down, it keeps its place when the screen around it redraws.
      agent.log([const LogLine('more', LineKind.command), for (var i = 0; i < 3; i++) LogLine('x$i')]);
      await _frames(tester, 300);
      final scrollable = find.descendant(of: _fullEntry, matching: find.byType(Scrollable));
      final position = tester.state<ScrollableState>(scrollable).position;
      position.jumpTo(math.min(40, position.maxScrollExtent));
      final kept = position.pixels;
      agent.log([const LogLine('a line from elsewhere')]);
      await _frames(tester, 300);
      expect(tester.state<ScrollableState>(scrollable).position.pixels, kept, reason: 'no jump to the top');

      await _tapOn(tester, find.byKey(const ValueKey('agent-viewer-back')));
      expect(_history, findsOneWidget, reason: 'back to the list');
      expect(_fullEntry, findsNothing);

      await _tapOn(tester, find.byKey(const ValueKey('history-row-1')));
      expect(_blobText(tester, _fullEntry), contains(r'$ pwd'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('tapping a command blob opens its full output', (tester) async {
      await pumpFake(tester);
      // A short answer: a tap just closes it.
      await _type(tester, 'bg black');
      expect(_cmdBlob, findsOneWidget);
      await _tapOn(tester, _cmdBlob);
      expect(_fullEntry, findsNothing);
      expect(_cmdBlob, findsNothing);
      // A cut-off line (a failed command stays until tapped): the tap opens it all.
      await _type(tester, 'banner $longLine');
      expect(_cmdBlob, findsOneWidget);
      await _tapOn(tester, _cmdBlob);
      expect(_fullEntry, findsOneWidget, reason: 'a tap opens the full output');
      expect(_blobText(tester, _fullEntry), contains(longLine));
      expect(find.byKey(const ValueKey('agent-viewer-back')), findsNothing, reason: 'not from history: no back');
      await _frames(tester, 4000);
      expect(_fullEntry, findsOneWidget, reason: 'open until closed, no timer');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
