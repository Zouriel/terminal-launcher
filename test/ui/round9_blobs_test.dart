import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show GestureSettings;

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/agent/process_kill.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;
import 'fake_shell.dart';

final _agentBlob = find.byKey(const ValueKey('blob-agent'));
final _fullAgent = find.byKey(const ValueKey('blob-full-agent'));
final _fullEntry = find.byKey(const ValueKey('blob-full-entry'));
final _history = find.byKey(const ValueKey('blob-history'));
final _railBlob = find.byKey(const ValueKey('rail-blob'));
final _stopButton = find.byKey(const ValueKey('blob-stop-button'));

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

Future<void> _setup(WidgetTester tester, {Size size = const Size(390, 844)}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  tester.view.gestureSettings = GestureSettings(physicalTouchSlop: 8 * tester.view.devicePixelRatio);
  addTearDown(tester.view.resetGestureSettings);
}

Future<void> _tapOn(WidgetTester tester, Finder target) async {
  final at = tester.getCenter(target.first);
  expect(
    tester.hitTestOnBinding(at).path.map((e) => e.target),
    contains(tester.renderObject(target.first)),
    reason: 'target should be hit-testable at $at',
  );
  await tester.tapAt(at);
  await _frames(tester);
}

Future<void> _type(WidgetTester tester, String line) async {
  await tester.enterText(find.byType(EditableText).first, line);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _frames(tester, 600);
}

Future<void> _cleanup(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  Future<(HomeAgent, FakeShell)> pumpFake(
    WidgetTester tester, {
    Settings settings = const Settings(),
    List<AppInfo> apps = const [],
  }) async {
    await _setup(tester);
    final shell = FakeShell();
    await shell.updateSettings(settings);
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
    return (homeAgentOf(tester.state<State<TerminalShell>>(find.byType(TerminalShell))), shell);
  }

  final longReply = 'Here is the complete explanation: ${'every single detail matters and should never be cut off ' * 4}at the end.';

  group('Round 9 item 1: tapping agent blob in any state opens the full message', () {
    for (final activity in [
      const AgentActivity(ActivityState.thinking, title: 'thinking', detail: 'claude'),
      const AgentActivity(ActivityState.running, title: r'$ flutter test', detail: 'bash'),
      const AgentActivity(ActivityState.reading, title: 'reading', detail: 'lib/ui/rail.dart'),
      const AgentActivity(ActivityState.editing, title: 'editing', detail: 'lib/ui/rail.dart'),
      const AgentActivity(ActivityState.needsYou, title: 'needs you', detail: 'Should I proceed?'),
      AgentActivity(ActivityState.done, title: 'done', detail: longReply),
      const AgentActivity(ActivityState.failed, title: 'failed', detail: 'connection timed out after 30 seconds'),
    ]) {
      testWidgets('tapping compact blob in state ${activity.state.name} opens full message', (tester) async {
        final (agent, _) = await pumpFake(tester);
        agent.log([
          const LogLine('check the build', LineKind.command),
          const LogLine('  › bash: flutter test', LineKind.command),
          if (!activity.state.working) LogLine(activity.detail),
        ]);
        agent.activity.value = activity;
        await _frames(tester);

        // If item 1b auto-opened the full message on a finished state, collapse
        // back to the compact blob first so we explicitly test tapping the compact blob.
        if (_fullAgent.evaluate().isNotEmpty) {
          await tester.tapAt(const Offset(195, 100));
          await _frames(tester);
        }

        expect(_agentBlob, findsOneWidget, reason: '${activity.state.name} should show compact agent blob');
        await _tapOn(tester, _agentBlob);
        expect(_fullAgent, findsOneWidget, reason: 'tapping ${activity.state.name} blob must open full message');
        expect(find.descendant(of: _fullAgent, matching: find.byType(SelectableRegion)), findsOneWidget);
        expect(find.descendant(of: _fullAgent, matching: find.byType(Scrollable)), findsOneWidget);
        if (activity.detail.isNotEmpty) {
          expect(find.textContaining(activity.detail, findRichText: true), findsWidgets);
        }
        await _cleanup(tester);
      });
    }
  });

  group('Round 9 item 1b: reply opens straight to full message, outside tap returns to compact rail state', () {
    testWidgets('agent reply opens straight to full message, stays open, outside tap returns to compact', (tester) async {
      final (agent, _) = await pumpFake(tester);
      agent.log([const LogLine('explain the error', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking', detail: 'claude');
      await _frames(tester);
      expect(_agentBlob, findsOneWidget, reason: 'thinking starts compact');
      expect(_fullAgent, findsNothing);

      // Reply arrives: opens straight to full message without truncation.
      agent.log([LogLine(longReply)]);
      agent.activity.value = AgentActivity(ActivityState.done, title: 'done', detail: longReply);
      await _frames(tester);
      expect(_fullAgent, findsOneWidget, reason: 'reply opens straight to full message');
      expect(find.textContaining(longReply, findRichText: true), findsWidgets);

      // Stays open past 4 seconds (no auto-collapse timer).
      await _frames(tester, 4000);
      expect(_fullAgent, findsOneWidget, reason: 'full reply stays open until dismissed');

      // Tap outside: returns to the compact one-line state on the rail.
      await tester.tapAt(const Offset(195, 100));
      await _frames(tester);
      expect(_fullAgent, findsNothing);
      expect(_agentBlob, findsOneWidget, reason: 'returns to compact one-line state on the rail');

      // Tapping that compact done blob opens the full message right back up.
      await _tapOn(tester, _agentBlob);
      expect(_fullAgent, findsOneWidget);

      // Swiping down on the full message does not dismiss it.
      await tester.fling(_fullAgent, const Offset(0, 220), 800);
      await _frames(tester);
      expect(_fullAgent, findsOneWidget, reason: 'downward swipe keeps full message open');

      // Tap outside: returns to the compact one-line state on the rail.
      await tester.tapAt(const Offset(195, 100));
      await _frames(tester);
      expect(_fullAgent, findsNothing);
      expect(_agentBlob, findsOneWidget, reason: 'outside tap returns to compact one-line state');
      await _cleanup(tester);
    });

    testWidgets('short reply also opens whole straight away; terminal tab keeps compact bar', (tester) async {
      final (agent, _) = await pumpFake(tester);
      agent.log([const LogLine('ping', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking', detail: 'claude');
      await _frames(tester);
      agent.log([const LogLine('Pong.')]);
      agent.activity.value = const AgentActivity(ActivityState.done, title: 'done', detail: 'Pong.');
      await _frames(tester);
      expect(_fullAgent, findsOneWidget, reason: 'short reply opens whole');
      expect(find.textContaining('Pong.', findRichText: true), findsWidgets);

      // Dismiss full -> compact -> close.
      await tester.tapAt(const Offset(195, 100));
      await _frames(tester);
      await tester.fling(_agentBlob, const Offset(0, 200), 800);
      await _frames(tester);

      // Open a terminal tab: agent reply stays as compact status bar, not expanded blob.
      await _tapOn(tester, find.byKey(const ValueKey('home-new-tab')));
      await _frames(tester, 600);
      agent.log([const LogLine('ping from tab', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking', detail: 'claude');
      await _frames(tester);
      agent.log([const LogLine('Tab reply text.')]);
      agent.activity.value = const AgentActivity(ActivityState.done, title: 'done', detail: 'Tab reply text.');
      await _frames(tester);
      expect(_fullAgent, findsNothing, reason: 'terminal tab keeps compact bar unless tapped');
      expect(find.byKey(const ValueKey('agent-status-bar')), findsOneWidget);
      await _cleanup(tester);
    });
  });

  group('Round 9 item 2: home blob does not cover pinned icons', () {
    testWidgets('compact blob and pinned icons share space with zero overlap', (tester) async {
      const apps = [
        AppInfo(label: 'App0', package: 'com.example.a0'),
        AppInfo(label: 'App1', package: 'com.example.a1'),
        AppInfo(label: 'App2', package: 'com.example.a2'),
        AppInfo(label: 'App3', package: 'com.example.a3'),
        AppInfo(label: 'App4', package: 'com.example.a4'),
        AppInfo(label: 'App5', package: 'com.example.a5'),
        AppInfo(label: 'App6', package: 'com.example.a6'),
        AppInfo(label: 'App7', package: 'com.example.a7'),
        AppInfo(label: 'App8', package: 'com.example.a8'),
        AppInfo(label: 'App9', package: 'com.example.a9'),
        AppInfo(label: 'BottomPin', package: 'com.example.bottom'),
      ];
      final homeApps = [
        for (var i = 0; i < 10; i++) homeAppEntry(i % 4, i ~/ 4, 'com.example.a$i', 'app$i'),
        homeAppEntry(0, 3, 'com.example.bottom', 'bottompin'),
      ];
      final settings = Settings(
        homeApps: homeApps,
        // Place one icon right at the bottom-left where the blob used to cover it!
        homeAppPositions: const {'com.example.bottom': (x: 0.15, y: 0.98)},
      );

      final (agent, _) = await pumpFake(tester, settings: settings, apps: apps);
      final bottomIconFinder = find.byKey(const ValueKey('home-app-com.example.bottom'));
      expect(bottomIconFinder, findsOneWidget);
      final restingRect = tester.getRect(bottomIconFinder);

      // Show compact working blob on home.
      agent.activity.value = const AgentActivity(ActivityState.thinking, title: 'thinking', detail: 'claude');
      await _frames(tester, 800);
      expect(_agentBlob, findsOneWidget);

      final blobRect = tester.getRect(_railBlob);
      for (final app in apps) {
        final f = find.byKey(ValueKey('home-app-${app.package}'));
        expect(f, findsOneWidget, reason: '${app.package} stays visible');
        final iconRect = tester.getRect(f);
        expect(
          iconRect.overlaps(blobRect),
          isFalse,
          reason: '${app.package} ($iconRect) must not overlap compact blob ($blobRect)',
        );
      }

      // Close compact blob: free-placed icon returns untouched to its saved spot.
      agent.activity.value = AgentActivity.idle;
      await _frames(tester, 800);
      expect(_railBlob, findsNothing);
      final restoredRect = tester.getRect(bottomIconFinder);
      expect((restoredRect.top - restingRect.top).abs(), lessThan(1.5));
      expect((restoredRect.left - restingRect.left).abs(), lessThan(1.5));
      await _cleanup(tester);
    });
  });

  group('Round 9 item 4 (UI): STOP button in expanded running blob', () {
    testWidgets('tapping compact working blob opens full view with STOP button that shows stopped', (tester) async {
      final (agent, _) = await pumpFake(tester);
      agent.log([const LogLine('sleep 60', LineKind.command)]);
      agent.activity.value = const AgentActivity(ActivityState.running, title: r'$ sleep 60', detail: 'bash');
      await _frames(tester);

      await _tapOn(tester, _agentBlob);
      expect(_fullAgent, findsOneWidget);
      expect(_stopButton, findsOneWidget, reason: 'running blob must show STOP button');

      await _tapOn(tester, _stopButton);
      expect(find.textContaining('stopped', findRichText: true), findsWidgets);
      expect(_stopButton, findsNothing, reason: 'STOP button disappears once stopped');
      await _cleanup(tester);
    });
  });

  group('Round 9 item 5: readability of full message across themes', () {
    for (final themeName in ['cocoa', 'midnight', 'graphite']) {
      testWidgets('tool/command lines dimmed mono smaller, agent reply clear larger ($themeName)', (tester) async {
        final (agent, _) = await pumpFake(tester, settings: Settings(theme: themeName));
        agent.log([
          const LogLine('check files', LineKind.command),
          const LogLine('  › bash: ls -la', LineKind.command),
          const LogLine('All 12 tests passed cleanly.'),
        ]);
        agent.activity.value = const AgentActivity(ActivityState.done, title: 'done', detail: 'All 12 tests passed cleanly.');
        await _frames(tester);

        expect(_fullAgent, findsOneWidget);
        final richTexts = find
            .descendant(of: find.byKey(const ValueKey('agent-viewer-text')), matching: find.byType(RichText))
            .evaluate()
            .map((e) => e.widget as RichText)
            .toList();
        expect(richTexts, isNotEmpty);

        TextStyle? toolStyle;
        TextStyle? replyStyle;
        void visit(InlineSpan span) {
          if (span is TextSpan) {
            final txt = span.text ?? '';
            if (txt.contains('› bash: ls -la')) toolStyle = span.style;
            if (txt.contains('All 12 tests passed cleanly.')) replyStyle = span.style;
            span.children?.forEach(visit);
          }
        }

        for (final rt in richTexts) {
          visit(rt.text);
        }

        expect(toolStyle, isNotNull, reason: 'found tool span in $themeName');
        expect(replyStyle, isNotNull, reason: 'found reply span in $themeName');
        expect(replyStyle!.fontSize!, greaterThan(toolStyle!.fontSize!), reason: 'reply larger than tool line');
        expect(replyStyle!.fontSize!, greaterThanOrEqualTo(13.5), reason: 'comfortable reply size');
        expect(replyStyle!.height!, greaterThanOrEqualTo(1.4), reason: 'comfortable reply line height');
        expect(toolStyle!.color, isNot(equals(replyStyle!.color)), reason: 'tool dimmed differently from reply');
        await _cleanup(tester);
      });
    }
  });

  group('Round 9 item 6: history swipe-right, system back, scroll restore, swipe-down closes', () {
    testWidgets('horizontal swipe right and system back return to history at same scroll position; swipe down closes', (tester) async {
      final (agent, _) = await pumpFake(tester);
      for (var i = 0; i < 16; i++) {
        agent.log([
          LogLine('cmd-$i', LineKind.command),
          LogLine('  › bash: echo $i', LineKind.command),
          LogLine('output line for item $i'),
        ]);
      }
      await _type(tester, 'history');
      expect(_history, findsOneWidget);

      final historyScrollFinder = find.descendant(of: _history, matching: find.byType(Scrollable));
      final scrollPos = tester.state<ScrollableState>(historyScrollFinder).position;
      expect(scrollPos.maxScrollExtent, greaterThan(60), reason: 'history list must be scrollable');
      const targetOffset = 90.0;
      scrollPos.jumpTo(targetOffset);
      await _frames(tester, 200);
      expect(tester.state<ScrollableState>(historyScrollFinder).position.pixels, closeTo(targetOffset, 1.0));

      // Tap a visible row to open its full message.
      final visibleRow = find.byKey(const ValueKey('history-row-10'));
      await _tapOn(tester, visibleRow);
      expect(_fullEntry, findsOneWidget);
      expect(_history, findsNothing);

      // Horizontal swipe right returns to history list at the SAME scroll offset!
      await tester.fling(_fullEntry, const Offset(240, 0), 900);
      await _frames(tester);
      expect(_history, findsOneWidget, reason: 'swipe right returns to history list');
      expect(_fullEntry, findsNothing);
      final afterSwipeOffset = tester.state<ScrollableState>(
        find.descendant(of: _history, matching: find.byType(Scrollable)),
      ).position.pixels;
      expect(afterSwipeOffset, closeTo(targetOffset, 1.5), reason: 'scroll position preserved after swipe right');

      // Open entry again, then trigger Android system back.
      await _tapOn(tester, find.byKey(const ValueKey('history-row-10')));
      expect(_fullEntry, findsOneWidget);
      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(_history, findsOneWidget, reason: 'system back returns to history list');
      expect(_fullEntry, findsNothing);
      final afterBackOffset = tester.state<ScrollableState>(
        find.descendant(of: _history, matching: find.byType(Scrollable)),
      ).position.pixels;
      expect(afterBackOffset, closeTo(targetOffset, 1.5), reason: 'scroll position preserved after system back');

      // Open entry again, then swipe down -> closes the blob completely!
      await _tapOn(tester, find.byKey(const ValueKey('history-row-10')));
      expect(_fullEntry, findsOneWidget);
      await tester.fling(_fullEntry, const Offset(0, 260), 900);
      await _frames(tester);
      expect(_fullEntry, findsNothing);
      expect(_history, findsNothing);
      expect(_railBlob, findsNothing, reason: 'swipe down closes the blob');

      await _cleanup(tester);
    });

    testWidgets('widget tree: tapping compact blob and pressing STOP kills real sleep process and shows stopped', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final root = Directory.systemTemp.createTempSync('tl-stop-widget');
      addTearDown(() => root.deleteSync(recursive: true));
      final pidFile = File('${root.path}/widget-sleep.pid');
      final platform = _RealExecPlatform(root);
      final shell = Shell(platform: platform, store: MemoryFileStore());
      await shell.init();
      await shell.updateSettings(
        Settings(
          agentBackend: 'sleeper',
          customAgents: [
            CustomAgent(
              name: 'sleeper',
              command: 'sleep 60 & echo \$! > ${pidFile.path}; wait',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(
            shell: shell,
            platform: platform,
            clock: () => DateTime(2026, 12, 11, 9, 41),
          ),
        ),
      );
      for (var i = 0; i < 40 && !platform.ready; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(platform.ready, isTrue, reason: 'HomeAgent finished init and probed userlandExec');

      await tester.enterText(find.byType(EditableText).first, 'please wait a moment');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      int? sleepPid;
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 50));
        if (pidFile.existsSync()) {
          sleepPid = int.tryParse(pidFile.readAsStringSync().trim());
          if (sleepPid != null && isPidAlive(sleepPid)) break;
        }
      }
      expect(sleepPid, isNotNull, reason: 'home agent spawned real sleep');
      expect(isPidAlive(sleepPid!), isTrue);

      // Compact blob is shown; tap it to open full message with STOP button.
      expect(_agentBlob, findsOneWidget);
      await _tapOn(tester, _agentBlob);
      expect(_stopButton, findsOneWidget);

      // Tap STOP in the real widget tree.
      await _tapOn(tester, _stopButton);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 50));
        if (!isPidAlive(sleepPid)) break;
      }
      expect(isPidAlive(sleepPid), isFalse, reason: 'real sleep process killed from widget STOP button');
      expect(find.textContaining('stopped', findRichText: true), findsWidgets);
      expect(_stopButton, findsNothing);

      await _cleanup(tester);
    });
  });
}

class _RealExecPlatform extends FakePlatform implements AgentPlatform {
  _RealExecPlatform(this.root);
  final Directory root;
  bool ready = false;

  @override
  Future<bool> bootstrapInstalled() async => true;

  @override
  Future<String> privateDir() async => root.path;

  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async {
    if (argv.length == 1 && argv.first == 'true') ready = true;
    return AslCommand(
      executable: argv.first,
      arguments: argv.skip(1).toList(),
      environment: Platform.environment,
      workingDirectory: root.path,
    );
  }

  @override
  Future<bool> screenInteractive() async => true;

  @override
  Future<({bool ok, String text})> speech(List<String> args) async => (ok: true, text: '');

  @override
  Future<void> speechStop() async {}

  @override
  Future<bool> agyAudio(bool on) async => false;

  @override
  Future<void> agyAudioMute(bool muted) async {}

  @override
  Future<void> voiceReadyTone() async {}
}
