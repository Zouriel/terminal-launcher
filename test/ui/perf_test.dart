// Frame cost and leak checks for the Figma UI's animations. These run in the
// test harness (debug JIT, no GPU), so the times are the framework's own
// work per frame (build, layout, paint recording), not raster time on a
// phone; they catch whole-tree rebuilds and work that never stops.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/home_surface.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:terminal_launcher/ui/voice_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;
import 'fake_shell.dart';

/// Pumps [frames] frames 16 ms apart; the median and 90th percentile frame
/// time (the first frame, which includes debug-mode compiling, is dropped).
Future<String> _slowest(WidgetTester tester, int frames) async {
  final times = <int>[];
  for (var i = 0; i < frames; i++) {
    final w = Stopwatch()..start();
    await tester.pump(const Duration(milliseconds: 16));
    w.stop();
    if (i > 0) times.add(w.elapsedMicroseconds);
  }
  times.sort();
  return 'median ${times[times.length ~/ 2]} us, p90 ${times[(times.length * .9).floor()]} us';
}

final _report = <String>[];

void main() {
  tearDownAll(() {
    final out = Platform.environment['TL_PERF_OUT'];
    if (out != null) File(out).writeAsStringSync('${_report.join('\n')}\n');
  });

  testWidgets('animations settle: blob, history, edit mode, drawer; nothing animates after', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 892));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final shell = FakeShell();
    await tester.pumpWidget(UiApp(theme: UiThemeName.cocoaDark, home: TerminalShell(shell: shell)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    // A command's blob springs out and folds back (2.5 s hold).
    await tester.enterText(find.byType(EditableText), 'help');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    _report.add('blob open (command): ${(await _slowest(tester, 40))}');
    _report.add('blob close: ${(await _slowest(tester, 200))}');

    // History opens and closes 50 times: no tickers or frames left behind.
    for (var i = 0; i < 50; i++) {
      await tester.enterText(find.byType(EditableText), 'history');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tapAt(const Offset(206, 300));
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('rail-blob')), findsNothing);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 600));

    // Edit mode in and out, 20 times.
    for (var i = 0; i < 20; i++) {
      await tester.tap(find.byKey(const ValueKey('home-settings')));
      final inWorst = await _slowest(tester, 30);
      if (i == 0) _report.add('edit mode slide in: $inWorst');
      await tester.tap(find.byKey(const ValueKey('edit-window-tap-target')));
      await _slowest(tester, 30);
    }

    // A settings drawer.
    await tester.tap(find.byKey(const ValueKey('home-settings')));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byKey(const ValueKey('edit-tile-clock')));
    await tester.pump();
    _report.add('drawer open: ${(await _slowest(tester, 30))}');
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 1));
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 1));

    // Once everything settled only the home clock's once-a-second tick is
    // left: no animation keeps frames coming.
    await tester.pump(const Duration(seconds: 2));
    expect(tester.binding.transientCallbackCount, 0, reason: 'nothing animating at rest');
    shell.dispose();
  });

  testWidgets('search flight: typing and clearing stay cheap per frame; nothing animates once settled', (tester) async {
    // The phone's size for layout and MediaQuery alike: on a short window the
    // header folds as a search starts, which is its own (older) animation.
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(412 * 2.625, 892 * 2.625);
    addTearDown(tester.view.reset);
    final platform = FakePlatform(apps: [for (var i = 0; i < 20; i++) AppInfo(label: 'App $i', package: 'com.example.app$i')]);
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.cocoaDark,
      home: TerminalShell(shell: shell, clock: () => DateTime(2026, 1, 1, 12, 0, 30)),
    ));
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await shell.pinApp('com.example.app$i');
    }
    await tester.pump(const Duration(seconds: 1));

    final type = <String>[];
    final change = <String>[];
    final clear = <String>[];
    for (var round = 0; round < 10; round++) {
      // Pinned icons fly away, 12 results fly in.
      await tester.enterText(find.byType(EditableText).first, 'app');
      await tester.pump();
      type.add(await _slowest(tester, 30));
      // Narrowed: most results fly out, the rest move.
      await tester.enterText(find.byType(EditableText).first, 'app 1');
      await tester.pump();
      change.add(await _slowest(tester, 30));
      // Cleared: results fly out, pinned icons fly back.
      await tester.enterText(find.byType(EditableText).first, '');
      await tester.pump();
      clear.add(await _slowest(tester, 30));
    }
    _report.add('search type (fly in): ${type.first} .. last round ${type.last}');
    _report.add('search narrow (move/out): ${change.first} .. last round ${change.last}');
    _report.add('search clear (fly back): ${clear.first} .. last round ${clear.last}');
    // Each phase settles within its 30 frames (~480 ms).
    expect(find.byKey(const ValueKey('home-search-grid')), findsNothing);
    expect(find.byKey(const ValueKey('home-app-com.example.app0')), findsOneWidget);

    // Settled: no ticker runs under the stage, and no frame callback is
    // pending (the focused prompt's cursor animates, so unfocus first, as
    // above), frame by frame so anything chained also finishes.
    FocusManager.instance.primaryFocus?.unfocus();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final stage = find.byType(HomeSearchStage);
    for (final e in [stage.evaluate().single, ...find.descendant(of: stage, matching: find.byWidgetPredicate((_) => true)).evaluate()]) {
      if (e is StatefulElement) expect('${e.state}', isNot(contains('ticker active')), reason: '${e.widget}');
    }
    expect(tester.binding.transientCallbackCount, 0, reason: 'nothing animating at rest');
    // Same while a search is shown and settled.
    await tester.enterText(find.byType(EditableText).first, 'app');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    FocusManager.instance.primaryFocus?.unfocus();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('home-search-com.example.app0')), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0, reason: 'nothing animating with results at rest');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('voice line: one painter repaints per frame; muted costs nothing', (tester) async {
    await tester.pumpWidget(const UiApp(
      theme: UiThemeName.cocoaDark,
      home: Center(child: SizedBox(width: 94, height: 16, child: VoiceRailLine(phase: VoicePhase.speaking))),
    ));
    _report.add('voice line frame: ${(await _slowest(tester, 60))}');
    await tester.pumpWidget(const UiApp(
      theme: UiThemeName.cocoaDark,
      home: Center(child: SizedBox(width: 94, height: 16, child: VoiceRailLine(phase: VoicePhase.speaking, muted: true))),
    ));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.transientCallbackCount, 0);
    // Tickers off (the launcher in the background, the screen off): still.
    await tester.pumpWidget(const UiApp(
      theme: UiThemeName.cocoaDark,
      home: TickerMode(
        enabled: false,
        child: Center(child: SizedBox(width: 94, height: 16, child: VoiceRailLine(phase: VoicePhase.speaking))),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.transientCallbackCount, 0);
  });
}
