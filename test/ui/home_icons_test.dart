import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_surface.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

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

void main() {
  const apps = [
    AppInfo(label: 'Calculator', package: 'com.example.calculator'),
    AppInfo(label: 'Calendar', package: 'com.example.calendar'),
    AppInfo(label: 'Camera', package: 'com.example.camera'),
    AppInfo(label: 'Chrome', package: 'com.example.chrome'),
    AppInfo(label: 'Clock', package: 'com.example.clock'),
    AppInfo(label: 'Maps', package: 'com.example.maps'),
  ];

  final homeSurface = find.byKey(const ValueKey('home-surface'));
  final removeTarget = find.byKey(const ValueKey('home-remove-target'));
  final iconMenu = find.byKey(const ValueKey('home-icon-menu'));
  final menuRemove = find.byKey(const ValueKey('home-icon-menu-remove'));
  final menuReset = find.byKey(const ValueKey('home-icon-menu-reset'));
  Finder pinned(String package) => find.byKey(ValueKey('home-app-$package'));

  void configurePhone(WidgetTester tester, {double width = 390, double height = 844}) {
    const dpr = 2.625;
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = Size(width * dpr, height * dpr);
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8 * dpr);
    addTearDown(tester.view.reset);
  }

  Future<(Shell, FakePlatform, MemoryFileStore)> pumpHome(
    WidgetTester tester, {
    List<String> pinnedPackages = const [],
    MemoryFileStore? store,
    double width = 390,
  }) async {
    final fileStore = store ?? MemoryFileStore();
    final platform = FakePlatform(apps: apps);
    final shell = Shell(platform: platform, store: fileStore);
    configurePhone(tester, width: width);
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.cocoaDark,
      home: TerminalShell(
        shell: shell,
        ptyFactory: _fakePtyFactory,
        clock: () => DateTime(2026, 1, 1, 12, 0, 30),
      ),
    ));
    await tester.pump();
    await tester.pump();
    for (final pkg in pinnedPackages) {
      await shell.pinApp(pkg);
    }
    if (pinnedPackages.isNotEmpty) {
      await tester.pump();
      await tester.pump();
    }
    return (shell, platform, fileStore);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  test('Settings.homeAppPositions JSON round-trip clamps and drops malformed entries', () {
    const original = Settings(
      homeAppPositions: {
        'com.example.maps': (x: 0.25, y: 0.75),
        'com.example.clock': (x: 0.0, y: 1.0),
      },
    );
    final decoded = Settings.fromJson(original.toJson());
    expect(decoded.homeAppPositions, original.homeAppPositions);

    final sanitized = Settings.fromJson({
      'homeAppPositions': {
        'com.example.clamped': [-0.5, 1.8],
        'com.example.nan': [double.nan, 0.5],
        'com.example.bad': 'not-a-list',
        'com.example.short': [0.5],
      },
    });
    expect(sanitized.homeAppPositions, {
      'com.example.clamped': (x: 0.0, y: 1.0),
    });
  });

  testWidgets('denser 5-column grid on 390 dp phone with compact cells, 22 px glyphs and tight label gap', (tester) async {
    await pumpHome(
      tester,
      width: 390,
      pinnedPackages: [
        'com.example.calculator',
        'com.example.calendar',
        'com.example.camera',
        'com.example.chrome',
        'com.example.clock',
        'com.example.maps',
      ],
    );

    expect(HomeSurface.columnsFor(390), 5);
    final rects = [
      for (final pkg in [
        'com.example.calculator',
        'com.example.calendar',
        'com.example.camera',
        'com.example.chrome',
        'com.example.clock',
      ])
        tester.getRect(pinned(pkg)),
    ];
    // First five icons fit on row 0; each tile is 60 x 64.
    for (final r in rects) {
      expect(r.size, const Size(HomeSurface.cellWidth, HomeSurface.cellHeight));
      expect(r.top, closeTo(rects.first.top, .5));
    }
    // Sixth icon wraps to row 1 directly beneath column 0.
    final sixth = tester.getRect(pinned('com.example.maps'));
    expect(sixth.left, closeTo(rects.first.left, .5));
    expect(sixth.top - rects.first.top, closeTo(HomeSurface.rowHeight, .5));

    // Glyph is 22 x 22 and label sits 2-4 px below it.
    final firstTile = pinned('com.example.calculator');
    final glyphBox = find.descendant(
      of: firstTile,
      matching: find.byWidgetPredicate((w) => w is SizedBox && w.width == HomeSurface.glyphSize && w.height == HomeSurface.glyphSize),
    );
    expect(glyphBox, findsOneWidget);
    final labelText = find.descendant(of: firstTile, matching: find.byType(Text));
    expect(labelText, findsOneWidget);
    final gap = tester.getRect(labelText).top - tester.getRect(glyphBox).bottom;
    expect(gap, inInclusiveRange(2.0, 4.0));

    await finish(tester);
  });

  testWidgets('"show app names" in the wallpaper drawer hides pinned labels and tightens the cells', (tester) async {
    final (shell, _, _) = await pumpHome(
      tester,
      pinnedPackages: [
        'com.example.calculator',
        'com.example.calendar',
        'com.example.camera',
        'com.example.chrome',
        'com.example.clock',
        'com.example.maps',
      ],
    );
    final first = pinned('com.example.calculator');
    final sixth = pinned('com.example.maps');

    // Default: labels shown on full-height cells.
    expect(shell.settings.showAppLabels, isTrue);
    expect(find.descendant(of: first, matching: find.byType(Text)), findsOneWidget);
    expect(tester.getRect(first).height, HomeSurface.cellHeight);
    final labelledRowStep = tester.getRect(sixth).top - tester.getRect(first).top;
    expect(labelledRowStep, closeTo(HomeSurface.rowHeight, .5));

    // Edit mode -> wallpaper drawer -> switch off.
    final area = tester.getRect(homeSurface);
    await tester.longPressAt(Offset(area.right - 24, area.bottom - 24));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('edit-tile-wallpaper')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final toggle = find.byKey(const ValueKey('show-app-labels'));
    expect(find.text('show app names'), findsOneWidget);
    await tester.ensureVisible(toggle);
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(shell.settings.showAppLabels, isFalse);

    // Leave edit mode: labels gone, cells and rows shorter.
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('edit-tile-wallpaper')), findsNothing);
    expect(find.descendant(of: first, matching: find.byType(Text)), findsNothing);
    expect(tester.getRect(first).height, lessThan(HomeSurface.cellHeight));
    expect(tester.getRect(first).height, HomeSurface.compactCellHeight);
    final compactRowStep = tester.getRect(sixth).top - tester.getRect(first).top;
    expect(compactRowStep, lessThan(labelledRowStep));
    expect(compactRowStep, closeTo(HomeSurface.compactRowHeight, .5));

    // Switching back on restores them.
    await shell.updateSettings(shell.settings.copyWith(showAppLabels: true));
    await tester.pump();
    await tester.pump();
    expect(find.descendant(of: first, matching: find.byType(Text)), findsOneWidget);
    expect(tester.getRect(first).height, HomeSurface.cellHeight);

    await finish(tester);
  });

  testWidgets('long-press drag moves an icon, lifts it, saves position, and survives rebuild from saved settings', (tester) async {
    final (shell, _, store) = await pumpHome(
      tester,
      pinnedPackages: ['com.example.maps', 'com.example.clock'],
    );
    final area = tester.getRect(homeSurface);
    final before = tester.getRect(pinned('com.example.maps'));

    // Start long-press on the icon (must lift and show remove target, not edit mode).
    final gesture = await tester.startGesture(before.center);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 200));

    expect(removeTarget, findsOneWidget);
    expect(find.text('wallpaper'), findsNothing, reason: 'dragging an icon must not open edit mode');
    final liftedScale = tester.widget<AnimatedScale>(
      find.descendant(of: pinned('com.example.maps'), matching: find.byType(AnimatedScale)),
    );
    expect(liftedScale.scale, closeTo(1.1, .01), reason: 'lifted icon scales up');

    // Drag to lower-right inside the home area and drop.
    final target = Offset(area.left + area.width * 0.72, area.top + area.height * 0.65);
    await gesture.moveTo(target);
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(removeTarget, findsNothing);
    expect(iconMenu, findsNothing);

    final afterDrop = tester.getRect(pinned('com.example.maps'));
    expect(afterDrop.center.dx, closeTo(target.dx, 2.0));
    expect(afterDrop.center.dy, closeTo(target.dy, 2.0));
    expect(area.contains(afterDrop.topLeft) && area.contains(afterDrop.bottomRight - const Offset(.01, .01)), isTrue);

    final saved = shell.settings.homeAppPositions['com.example.maps'];
    expect(saved, isNotNull);
    expect(saved!.x, inInclusiveRange(0.0, 1.0));
    expect(saved.y, inInclusiveRange(0.0, 1.0));

    // Unmount and pump a fresh TerminalShell reading from the same persisted store.
    await finish(tester);
    await pumpHome(tester, store: store);
    final restored = tester.getRect(pinned('com.example.maps'));
    expect(restored.left, closeTo(afterDrop.left, 1.0));
    expect(restored.top, closeTo(afterDrop.top, 1.0));

    await finish(tester);
  });

  testWidgets('dropping an icon on the remove target unpins it and clears its saved position', (tester) async {
    final (shell, _, _) = await pumpHome(
      tester,
      pinnedPackages: ['com.example.maps', 'com.example.clock'],
    );
    // Give Maps a custom position first so we verify it is cleared on unpin.
    await shell.updateSettings(
      shell.settings.copyWith(homeAppPositions: const {'com.example.maps': (x: 0.5, y: 0.6)}),
    );
    await tester.pump();

    final start = tester.getCenter(pinned('com.example.maps'));
    final gesture = await tester.startGesture(start);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    expect(removeTarget, findsOneWidget);

    await gesture.moveTo(tester.getCenter(removeTarget));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(pinned('com.example.maps'), findsNothing);
    expect(shell.settings.homeApps.map((e) => parseHomeApp(e)?.package), ['com.example.clock']);
    expect(shell.settings.homeAppPositions.containsKey('com.example.maps'), isFalse);

    await finish(tester);
  });

  testWidgets('long-press without moving opens menu instead of instant unpin; reset position and remove work', (tester) async {
    final (shell, _, _) = await pumpHome(
      tester,
      pinnedPackages: ['com.example.maps', 'com.example.clock'],
    );
    final gridRect = tester.getRect(pinned('com.example.maps'));

    // Move Maps to a custom position first.
    await shell.updateSettings(
      shell.settings.copyWith(homeAppPositions: const {'com.example.maps': (x: 0.6, y: 0.7)}),
    );
    await tester.pump();
    expect(tester.getRect(pinned('com.example.maps')).top, greaterThan(gridRect.top + 40));

    // Long-press and release in place: must NOT unpin; must open menu.
    await tester.longPress(pinned('com.example.maps'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(pinned('com.example.maps'), findsOneWidget, reason: 'long-press without move must not instant-unpin');
    expect(iconMenu, findsOneWidget);
    expect(menuRemove, findsOneWidget);
    expect(menuReset, findsOneWidget);

    // Tap "reset position": returns to grid slot.
    await tester.tap(menuReset);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(iconMenu, findsNothing);
    expect(shell.settings.homeAppPositions.containsKey('com.example.maps'), isFalse);
    expect(tester.getRect(pinned('com.example.maps')).topLeft, gridRect.topLeft);

    // Long-press and release again, then tap "remove": unpins.
    await tester.longPress(pinned('com.example.maps'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(iconMenu, findsOneWidget);

    await tester.tap(menuRemove);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(pinned('com.example.maps'), findsNothing);
    expect(shell.settings.homeApps.map((e) => parseHomeApp(e)?.package), ['com.example.clock']);

    await finish(tester);
  });

  testWidgets('empty home long-press still enters edit mode and horizontal swipe still changes tab', (tester) async {
    await pumpHome(
      tester,
      pinnedPackages: ['com.example.maps'],
    );
    final area = tester.getRect(homeSurface);
    final emptyPoint = Offset(area.right - 24, area.bottom - 24);

    // Long-press on empty home enters edit mode.
    await tester.longPressAt(emptyPoint);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('wallpaper'), findsOneWidget, reason: 'edit mode tiles should appear');

    // Tap slid home card to exit edit mode.
    await tester.tapAt(const Offset(40, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('wallpaper'), findsNothing);

    // Horizontal swipe left on empty home switches to a new terminal tab.
    expect(find.byKey(const ValueKey('launcher-view')), findsOneWidget);
    await tester.dragFrom(emptyPoint, const Offset(-220, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('terminal-view')), findsOneWidget);

    // Swipe back to home, then verify horizontal swipe starting on a pinned icon also switches tabs.
    await tester.dragFrom(const Offset(100, 400), const Offset(220, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('launcher-view')), findsOneWidget);

    await tester.dragFrom(tester.getCenter(pinned('com.example.maps')), const Offset(-220, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('terminal-view')), findsOneWidget);

    await finish(tester);
  });

  testWidgets('dragging past home bounds clamps icon inside the area between clock and chat bar', (tester) async {
    final (shell, _, _) = await pumpHome(
      tester,
      pinnedPackages: ['com.example.maps'],
    );
    final area = tester.getRect(homeSurface);
    final start = tester.getCenter(pinned('com.example.maps'));

    final gesture = await tester.startGesture(start);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    // Drag far beyond bottom-right of the home surface.
    await gesture.moveTo(Offset(area.right + 120, area.bottom + 120));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final dropped = tester.getRect(pinned('com.example.maps'));
    expect(dropped.right, lessThanOrEqualTo(area.right + .5));
    expect(dropped.bottom, lessThanOrEqualTo(area.bottom + .5));
    expect(shell.settings.homeAppPositions['com.example.maps'], (x: 1.0, y: 1.0));

    await finish(tester);
  });
}
