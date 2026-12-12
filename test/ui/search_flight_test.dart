import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_surface.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

/// The app search on home, on the real TerminalShell tree with the real
/// engine over a fake platform: results fill from the bottom (first result
/// bottom left, just above the prompt; rows stack upward), and the pinned
/// icons and the results fly away / in / back as the search starts, changes
/// and clears, with nothing left animating and no motion at all when the
/// system asks for reduced motion.
void main() {
  const apps = [
    AppInfo(label: 'Calculator', package: 'com.example.calculator'),
    AppInfo(label: 'Calendar', package: 'com.example.calendar'),
    AppInfo(label: 'Camera', package: 'com.example.camera'),
    AppInfo(label: 'Chrome', package: 'com.example.chrome'),
    AppInfo(label: 'Clock', package: 'com.example.clock'),
    AppInfo(label: 'Maps', package: 'com.example.maps'),
  ];

  final grid = find.byKey(const ValueKey('home-search-grid'));
  final homeSurface = find.byKey(const ValueKey('home-surface'));
  final bottomStrip = find.byKey(const ValueKey('bottom-strip'));
  Finder prompt() => find.bySemanticsLabel('Command prompt');
  Finder result(String package) => find.byKey(ValueKey('home-search-$package'));
  Finder leaving(String package) => find.byKey(ValueKey('home-search-leaving-$package'));
  Finder pinned(String package) => find.byKey(ValueKey('home-app-$package'));

  Future<void> frames(WidgetTester tester, int n) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// Well past the longest flight (pinned layer 320 ms, results <= 340 ms).
  Future<void> settle(WidgetTester tester) => frames(tester, 60);

  void phone(WidgetTester tester) {
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(412 * 2.625, 892 * 2.625);
    addTearDown(tester.view.reset);
  }

  Future<(Shell, FakePlatform)> pumpHome(
    WidgetTester tester, {
    List<AppInfo> installed = apps,
    List<String> pinnedPackages = const [],
    Map<String, ({double x, double y})> positions = const {},
  }) async {
    final platform = FakePlatform(apps: installed);
    final shell = Shell(platform: platform, store: MemoryFileStore());
    phone(tester);
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: TerminalShell(shell: shell, clock: () => DateTime(2026, 1, 1, 12, 0, 30)),
    ));
    await tester.pump();
    await tester.pump();
    for (final pkg in pinnedPackages) {
      await shell.pinApp(pkg);
    }
    if (positions.isNotEmpty) {
      await shell.updateSettings(shell.settings.copyWith(homeAppPositions: positions));
    }
    await tester.pump();
    await settle(tester);
    return (shell, platform);
  }

  /// What the eye sees of [f]: the product of every fade above it.
  double opacityOf(WidgetTester tester, Finder f) {
    var o = 1.0;
    tester.element(f).visitAncestorElements((e) {
      final w = e.widget;
      if (w is FadeTransition) o *= w.opacity.value;
      if (w is Opacity) o *= w.opacity;
      return true;
    });
    return o;
  }

  /// No animation controller under the stage is running.
  void expectStageAtRest(WidgetTester tester) {
    final stage = find.byType(HomeSearchStage);
    expect(stage, findsOneWidget);
    for (final e in [stage.evaluate().single, ...find.descendant(of: stage, matching: find.byWidgetPredicate((_) => true)).evaluate()]) {
      if (e is StatefulElement) expect('${e.state}', isNot(contains('ticker active')), reason: '${e.widget}');
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('results fill from the bottom: first result bottom left above the prompt, rows stack upward', (tester) async {
    final many = [for (var i = 0; i < 20; i++) AppInfo(label: 'App $i', package: 'com.example.app$i')];
    final (shell, _) = await pumpHome(tester, installed: many);
    await tester.enterText(prompt(), 'app');
    await tester.pump();
    await settle(tester);
    final found = shell.searchApps('app');
    expect(found, hasLength(appSearchLimit));
    final area = tester.getRect(grid);
    final strip = tester.getRect(bottomStrip);
    final bar = tester.getRect(prompt());
    final cellStep = 412 / HomeSurface.columnsFor(412);
    final first = tester.getRect(result(found[0].package));
    // Bottom left, just above the prompt (and its completion row).
    expect(first.center.dx, closeTo(cellStep / 2, .5));
    expect(first.bottom, closeTo(area.bottom - HomeSearchResults.bottomPad, .5));
    expect(strip.top - first.bottom, lessThanOrEqualTo(HomeSearchResults.bottomPad + .5));
    expect(first.bottom, lessThan(bar.top));
    // Left to right along the bottom row, then one row up per five.
    for (var i = 0; i < found.length; i++) {
      final r = tester.getRect(result(found[i].package));
      expect(r.center.dx, closeTo((i % 5) * cellStep + cellStep / 2, .5), reason: 'result $i column');
      expect(r.top, closeTo(first.top - (i ~/ 5) * HomeSurface.rowHeight, .5), reason: 'result $i row');
    }
    // Fewer results: the first stays put (rows grow upward, not downward).
    await tester.enterText(prompt(), 'app 1');
    await tester.pump();
    await settle(tester);
    final fewer = shell.searchApps('app 1');
    expect(fewer, isNotEmpty);
    expect(tester.getRect(result(fewer[0].package)).bottomLeft, first.bottomLeft);
    // Pinned icons are not affected: cleared, the home grid is back top-down.
    await tester.enterText(prompt(), '');
    await tester.pump();
    await settle(tester);
    expect(grid, findsNothing);
    expect(homeSurface, findsOneWidget);
    await finish(tester);
  });

  testWidgets('typing: pinned icons fly away while results fly in (staggered); clearing reverses to saved spots', (tester) async {
    await pumpHome(
      tester,
      pinnedPackages: ['com.example.maps', 'com.example.clock'],
      // Maps was dragged to its own spot; it must fly back there.
      positions: const {'com.example.maps': (x: .7, y: .4)},
    );
    final mapsHome = tester.getRect(pinned('com.example.maps'));
    final clockHome = tester.getRect(pinned('com.example.clock'));

    await tester.enterText(prompt(), 'c');
    await tester.pump();
    await frames(tester, 6); // ~100 ms into the flight.
    // Pinned icons still there, but fading and moving out.
    expect(pinned('com.example.maps'), findsOneWidget);
    final mapsMid = opacityOf(tester, pinned('com.example.maps'));
    expect(mapsMid, inExclusiveRange(0, 1));
    expect(tester.getRect(pinned('com.example.maps')), isNot(mapsHome));
    expect(tester.getRect(pinned('com.example.clock')), isNot(clockHome));
    // Results arriving, the first ahead of the last (stagger).
    final firstIn = opacityOf(tester, result('com.example.calculator'));
    final lastIn = opacityOf(tester, result('com.example.clock'));
    expect(firstIn, greaterThan(0));
    expect(firstIn, greaterThan(lastIn));
    await settle(tester);
    // Settled: only results, opaque and on their cells.
    expect(pinned('com.example.maps'), findsNothing);
    expect(pinned('com.example.clock'), findsNothing);
    expect(homeSurface, findsNothing);
    expect(opacityOf(tester, result('com.example.calculator')), 1);
    expect(opacityOf(tester, result('com.example.clock')), 1);
    expectStageAtRest(tester);
    final calculatorAt = tester.getRect(result('com.example.calculator'));

    // The query changes: the rest fade out, Calculator stays in place.
    await tester.enterText(prompt(), 'calc');
    await tester.pump();
    await frames(tester, 5);
    expect(leaving('com.example.clock'), findsOneWidget);
    expect(opacityOf(tester, leaving('com.example.clock')), lessThan(1));
    expect(result('com.example.clock'), findsNothing, reason: 'a leaving result is not a result');
    await settle(tester);
    expect(leaving('com.example.clock'), findsNothing);
    expect(tester.getRect(result('com.example.calculator')), calculatorAt);
    expectStageAtRest(tester);

    // A result moving to a new cell glides there.
    await tester.enterText(prompt(), 'c');
    await tester.pump();
    await settle(tester);
    final clockFrom = tester.getRect(result('com.example.clock'));
    await tester.enterText(prompt(), 'clo');
    await tester.pump();
    await frames(tester, 5);
    final clockMid = tester.getRect(result('com.example.clock'));
    await settle(tester);
    final clockTo = tester.getRect(result('com.example.clock'));
    expect(clockTo, isNot(clockFrom));
    expect(clockMid.left, lessThan(clockFrom.left));
    expect(clockMid.left, greaterThan(clockTo.left));

    // Cleared: the results fly out while the pinned icons fly back.
    await tester.enterText(prompt(), '');
    await tester.pump();
    await frames(tester, 6);
    expect(leaving('com.example.clock'), findsOneWidget);
    expect(opacityOf(tester, leaving('com.example.clock')), inExclusiveRange(0, 1));
    expect(pinned('com.example.maps'), findsOneWidget);
    expect(opacityOf(tester, pinned('com.example.maps')), inExclusiveRange(0, 1));
    expect(tester.getRect(pinned('com.example.maps')), isNot(mapsHome));
    await settle(tester);
    expect(grid, findsNothing);
    expect(tester.getRect(pinned('com.example.maps')), mapsHome, reason: 'back on its saved spot');
    expect(tester.getRect(pinned('com.example.clock')), clockHome);
    expect(opacityOf(tester, pinned('com.example.maps')), 1);
    expectStageAtRest(tester);
    await finish(tester);
  });

  testWidgets('reduced motion: search and clear switch at once, nothing animates', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpHome(tester, pinnedPackages: ['com.example.maps']);
    final mapsHome = tester.getRect(pinned('com.example.maps'));

    await tester.enterText(prompt(), 'c');
    await tester.pump();
    expect(pinned('com.example.maps'), findsNothing);
    expect(opacityOf(tester, result('com.example.calculator')), 1);
    expect(opacityOf(tester, result('com.example.clock')), 1);
    expectStageAtRest(tester);
    final at = tester.getRect(result('com.example.calculator'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(result('com.example.calculator')), at);

    await tester.enterText(prompt(), 'calc');
    await tester.pump();
    expect(leaving('com.example.clock'), findsNothing);
    expect(result('com.example.clock'), findsNothing);
    expectStageAtRest(tester);

    await tester.enterText(prompt(), '');
    await tester.pump();
    expect(grid, findsNothing);
    expect(tester.getRect(pinned('com.example.maps')), mapsHome);
    expect(opacityOf(tester, pinned('com.example.maps')), 1);
    expectStageAtRest(tester);
    await finish(tester);
  });

  testWidgets('a result is tappable while still flying in; leaving results and flying pinned icons are not', (tester) async {
    final (_, platform) = await pumpHome(tester, pinnedPackages: ['com.example.maps']);
    final mapsHome = tester.getCenter(pinned('com.example.maps'));
    await tester.enterText(prompt(), 'c');
    await tester.pump();
    await frames(tester, 2);
    // The pinned icon flying away does not take the touch.
    await tester.tapAt(mapsHome);
    await tester.pump();
    expect(platform.launchedPackages, isNot(contains('com.example.maps')));
    await settle(tester);
    await tester.enterText(prompt(), 'calc');
    await tester.pump();
    await frames(tester, 2);
    // Calculator is still a result; the leaving ones ignore touches.
    await tester.tap(result('com.example.calculator'));
    await tester.pump();
    expect(platform.launchedPackages, ['com.example.calculator']);
    await settle(tester);
    await finish(tester);
  });
}
