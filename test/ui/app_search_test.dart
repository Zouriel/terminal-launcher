import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

/// App search on home, on the real TerminalShell tree with the real engine
/// (Shell) over a fake platform: typing finds apps, shown as the home icon
/// grid in the home area; tap opens and clears, long press pins.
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
  Finder pinned(String package) => find.byKey(ValueKey('home-app-$package'));

  /// Frame by frame for 3 s (one long pump is a single frame, which leaves a
  /// chained animation, such as the header folding, at its start).
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The owner's phone: 412 x 892 logical (MediaQuery and layout both).
  void phone(WidgetTester tester) {
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(412 * 2.625, 892 * 2.625);
    addTearDown(tester.view.reset);
  }

  Future<(Shell, FakePlatform)> pumpHome(
    WidgetTester tester, {
    required bool keyboard,
    List<String> pinnedPackages = const [],
  }) async {
    final platform = FakePlatform(apps: apps);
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
    if (pinnedPackages.isNotEmpty) await tester.pump();
    if (keyboard) {
      await tester.showKeyboard(find.byType(EditableText).first);
      tester.view.viewInsets = FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      // The header folds into one line as the keyboard opens; let it finish.
      await settle(tester);
    }
    return (shell, platform);
  }

  /// Frame by frame through the search flight (pinned icons away or back,
  /// results in, moved or out), which takes well under 600 ms.
  Future<void> flight(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// Types [text] and lets the search flight finish.
  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(prompt(), text);
    await tester.pump();
    await flight(tester);
  }

  String promptText(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText).first).controller.text;

  /// The deepest thing hit at the icon's centre is the icon itself: nothing
  /// (the rail, a blob, the flight layer, the keyboard's space, an
  /// IgnorePointer) is over it.
  void expectHittable(WidgetTester tester, Finder icon) {
    final own = <RenderObject>{
      tester.renderObject(icon),
      for (final e in find.descendant(of: icon, matching: find.byWidgetPredicate((_) => true)).evaluate())
        if (e.renderObject != null) e.renderObject!,
    };
    final centre = tester.getCenter(icon);
    final path = tester.hitTestOnBinding(centre).path.toList();
    expect(path, isNotEmpty);
    expect(own.contains(path.first.target), isTrue,
        reason: 'something covers ${icon.describeMatch(Plurality.one)} at $centre: ${path.first.target}');
    // And it is on screen, above the keyboard.
    final screen = tester.getSize(find.byType(TerminalShell));
    final keyboardTop = screen.height - tester.view.viewInsets.bottom / tester.view.devicePixelRatio;
    expect(tester.getRect(icon).bottom, lessThanOrEqualTo(keyboardTop));
  }

  /// Nothing under the grid has a running animation, and its icons stay
  /// where they are over two seconds. (The prompt's blinking cursor is the
  /// only thing that ticks while typing, so the frame count can't be used.)
  Future<void> expectGridAtRest(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    final icons = find.descendant(of: grid, matching: find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('home-search-')));
    expect(icons, findsWidgets);
    List<Rect> rects() => [for (final e in icons.evaluate()) tester.getRect(find.byWidget(e.widget))];
    final before = rects();
    for (final e in find.descendant(of: grid, matching: find.byWidgetPredicate((_) => true)).evaluate()) {
      if (e is StatefulElement) expect('${e.state}', isNot(contains('ticker active')), reason: '${e.widget}');
    }
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(rects(), before);
  }

  /// Ends the test with the tree gone and the banner's last glitch timer run.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  for (final keyboard in [false, true]) {
    final when = keyboard ? 'keyboard up' : 'keyboard down';

    testWidgets('typing shows the matching apps as a grid in the home area ($when)', (tester) async {
      final (shell, _) = await pumpHome(
        tester,
        keyboard: keyboard,
        pinnedPackages: ['com.example.maps', 'com.example.clock'],
      );
      expect(homeSurface, findsOneWidget);
      expect(pinned('com.example.maps'), findsOneWidget);
      expect(pinned('com.example.clock'), findsOneWidget);
      final home = tester.getRect(homeSurface);
      // "c": two rows (five apps); the first icon's place is kept from here on.
      await type(tester, 'c');
      expect(pinned('com.example.maps'), findsNothing);
      expect(pinned('com.example.clock'), findsNothing);
      expect(result('com.example.clock'), findsOneWidget);
      final firstAtC = tester.getRect(result('com.example.calculator'));
      await type(tester, 'ca');
      expect(grid, findsOneWidget);
      // The grid takes the home grid's place: the home icons are gone.
      expect(homeSurface, findsNothing);
      expect(pinned('com.example.maps'), findsNothing);
      expect(pinned('com.example.clock'), findsNothing);
      final area = tester.getRect(grid);
      expect(area.top, closeTo(home.top, .5), reason: 'the grid starts where the home grid does');
      final strip = tester.getRect(bottomStrip);
      final bar = tester.getRect(prompt());
      for (final p in ['com.example.calculator', 'com.example.calendar', 'com.example.camera']) {
        expect(result(p), findsOneWidget, reason: p);
        final r = tester.getRect(result(p));
        // In the home area, above the rail and the completion row, not in a list over the bar.
        expect(area.contains(r.topLeft) && area.contains(r.bottomRight - const Offset(.01, .01)), isTrue, reason: '$p at $r in $area');
        expect(r.bottom, lessThanOrEqualTo(strip.top), reason: p);
        expect(r.bottom, lessThan(bar.top), reason: p);
        expectHittable(tester, result(p));
      }
      // Same tile as the home grid: 60 x 64 on the 5 columns (412 dp phone).
      final first = tester.getRect(result('com.example.calculator'));
      expect(first, firstAtC, reason: 'two rows to one: the grid does not move');
      expect(first.size, const Size(60, 64));
      expect(first.center.dx, closeTo(412 / 10, .5));
      expect(tester.getRect(result('com.example.calendar')).top, first.top, reason: 'one row');
      // Not a match: not shown.
      expect(result('com.example.maps'), findsNothing);
      // No app names in the row above the bar; the command completions stay there.
      expect(find.descendant(of: bottomStrip, matching: find.textContaining('start ')), findsNothing);
      expect(find.descendant(of: bottomStrip, matching: find.text('calculator')), findsNothing);
      expect(
        find.descendant(of: bottomStrip, matching: find.byWidgetPredicate((w) => w is ListView && w.scrollDirection == Axis.horizontal)),
        findsOneWidget,
        reason: 'commands that start with "ca" (call, cat) keep their row',
      );
      expect(find.descendant(of: bottomStrip, matching: find.text('call')), findsOneWidget);
      // Narrowing the search: the rows stay put (no jump per key).
      await type(tester, 'cal');
      expect(tester.getRect(grid).top, area.top);
      expect(tester.getRect(result('com.example.calculator')), first);
      expect(result('com.example.camera'), findsNothing);
      await type(tester, 'calc');
      expect(tester.getRect(result('com.example.calculator')), first);
      // At rest nothing in the grid animates or moves.
      await expectGridAtRest(tester);
      // Non-matching query or command still keeps pinned home icons hidden.
      await type(tester, 'zzzz');
      expect(grid, findsOneWidget);
      expect(homeSurface, findsNothing);
      expect(pinned('com.example.maps'), findsNothing);
      expect(pinned('com.example.clock'), findsNothing);
      await type(tester, 'ls');
      expect(grid, findsOneWidget);
      expect(homeSurface, findsNothing);
      expect(pinned('com.example.maps'), findsNothing);
      // Cleared: home grid and pinned icons back.
      await type(tester, '');
      expect(grid, findsNothing);
      expect(homeSurface, findsOneWidget);
      expect(pinned('com.example.maps'), findsOneWidget);
      expect(pinned('com.example.clock'), findsOneWidget);
      expect(shell.settings.homeApps.map((e) => parseHomeApp(e)?.package), ['com.example.maps', 'com.example.clock']);
      await finish(tester);
    });

    testWidgets('tapping a result opens the app and clears the search ($when)', (tester) async {
      final (_, platform) = await pumpHome(
        tester,
        keyboard: keyboard,
        pinnedPackages: ['com.example.maps'],
      );
      expect(pinned('com.example.maps'), findsOneWidget);
      await type(tester, 'chr');
      expect(pinned('com.example.maps'), findsNothing);
      // The engine completes "chr" to "start Chrome": not in the row above the bar.
      expect(find.descendant(of: bottomStrip, matching: find.textContaining('Chrome')), findsNothing);
      expectHittable(tester, result('com.example.chrome'));
      await tester.tap(result('com.example.chrome'));
      await tester.pump();
      await flight(tester);
      expect(platform.launchedPackages, ['com.example.chrome']);
      expect(promptText(tester), isEmpty);
      expect(grid, findsNothing);
      expect(homeSurface, findsOneWidget);
      expect(pinned('com.example.maps'), findsOneWidget);
      expect(find.descendant(of: bottomStrip, matching: find.byWidgetPredicate((w) => w is ListView && w.scrollDirection == Axis.horizontal)), findsNothing);
      await finish(tester);
    });

    testWidgets('long-pressing a result pins it to home ($when)', (tester) async {
      final (shell, platform) = await pumpHome(
        tester,
        keyboard: keyboard,
        pinnedPackages: ['com.example.maps'],
      );
      expect(pinned('com.example.maps'), findsOneWidget);
      expect(pinned('com.example.camera'), findsNothing);
      await type(tester, 'came');
      expect(pinned('com.example.maps'), findsNothing);
      expectHittable(tester, result('com.example.camera'));
      await tester.longPress(result('com.example.camera'));
      await tester.pump();
      await flight(tester);
      expect(platform.launchedPackages, isEmpty, reason: 'a long press does not open it');
      expect(shell.settings.homeApps.map((e) => parseHomeApp(e)?.package), ['com.example.maps', 'com.example.camera']);
      // Said so, and the search cleared so it shows on the home grid.
      expect(find.text('home: pinned Camera'), findsOneWidget);
      expect(promptText(tester), isEmpty);
      expect(grid, findsNothing);
      expect(pinned('com.example.maps'), findsOneWidget);
      expect(pinned('com.example.camera'), findsOneWidget);
      // Again: nothing changes, and it says so.
      await tester.pump(const Duration(seconds: 3));
      await type(tester, 'came');
      expect(pinned('com.example.maps'), findsNothing);
      expect(pinned('com.example.camera'), findsNothing);
      await tester.longPress(result('com.example.camera'));
      await tester.pump();
      await flight(tester);
      expect(shell.settings.homeApps.map((e) => parseHomeApp(e)?.package), ['com.example.maps', 'com.example.camera']);
      expect(find.text('home: Camera is already pinned'), findsOneWidget);
      expect(pinned('com.example.maps'), findsOneWidget);
      expect(pinned('com.example.camera'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await finish(tester);
    });
  }

  testWidgets('a full grid with the keyboard up: all 12 fit over the keyboard and are tappable', (tester) async {
    final many = [for (var i = 0; i < 20; i++) AppInfo(label: 'App $i', package: 'com.example.app$i')];
    final platform = FakePlatform(apps: many);
    final shell = Shell(platform: platform, store: MemoryFileStore());
    phone(tester);
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: TerminalShell(shell: shell, clock: () => DateTime(2026, 1, 1, 12, 0, 30)),
    ));
    await tester.pump();
    await tester.pump();
    await tester.showKeyboard(find.byType(EditableText).first);
    tester.view.viewInsets = FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await settle(tester);
    await type(tester, 'app');
    expect(tester.takeException(), isNull);
    // 412 x 892 with a 300 px keyboard: the header is one line, and the three
    // rows sit between it and the completion row, without scrolling.
    final area = tester.getRect(grid);
    for (var i = 0; i < appSearchLimit; i++) {
      final r = tester.getRect(result('com.example.app$i'));
      expect(r.bottom, lessThanOrEqualTo(area.bottom), reason: 'app$i in view');
      expectHittable(tester, result('com.example.app$i'));
    }
    expect(result('com.example.app12'), findsNothing, reason: 'at most $appSearchLimit');
    await tester.tap(result('com.example.app11'));
    await tester.pump();
    expect(platform.launchedPackages, ['com.example.app11']);
    expect(promptText(tester), isEmpty);
    await finish(tester);
  });
}
