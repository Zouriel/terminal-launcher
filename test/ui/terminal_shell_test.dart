import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/settings_sheet.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:terminal_launcher/ui/launcher_palette.dart';

import 'fake_shell.dart';

void main() {
  test('banner glyph table is a complete 3x5 bitmap', () {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    for (final character in chars.split('')) {
      final rows = renderBannerGlyph(character).split('\n');
      expect(rows, hasLength(5), reason: character);
      expect(rows.every((row) => row.length == 3), isTrue, reason: character);
      expect(rows.every((row) => RegExp(r'^[01]+$').hasMatch(row)), isTrue);
    }
    expect(renderBannerGlyph('O'), '010\n101\n101\n101\n010');
  });

  test('ZOURIEL banner bitmap is exact (letters, one-column gaps)', () {
    expect(bannerBitmap('zouriel'), [
      '111001001010110011101110100',
      '001010101010101001001000100',
      '010010101010110001001100100',
      '100010101010101001001000100',
      '111001000100101011101110111',
    ]);
    expect(bannerColumnsFor(7), 27);
  });

  testWidgets('the Workbook button is there while Workbook is installed', (
    tester,
  ) async {
    final platform = _CountingPlatform()..workbook = true;
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-workbook')));
    expect(platform.openedRoles, ['workbook']);
    // On the calendar page the time stands left of it.
    await tester.fling(
      find.byKey(const ValueKey('home-widget-pager')),
      const Offset(-250, 0),
      1000,
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      tester.getRect(find.byKey(const ValueKey('clock-face'))).right,
      lessThanOrEqualTo(
        tester.getRect(find.byKey(const ValueKey('home-workbook'))).left + 1,
      ),
    );
    platform.workbook = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('home-workbook')), findsNothing);
    shell.dispose();
  });

  testWidgets('banner paints inside its width for 1 to 8 letters', (
    tester,
  ) async {
    for (final text in ['A', 'ZOURIEL', 'WWWWWWWW', 'HELLO']) {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 360,
              child: TerminalBannerForTest(text: text),
            ),
          ),
        ),
      );
      final paint = tester.widget<CustomPaint>(
        find
            .descendant(
              of: find.byType(TerminalBannerForTest),
              matching: find.byType(CustomPaint),
            )
            .first,
      );
      final painter = paint.painter! as AsciiBannerPainter;
      final box = tester.getSize(find.byType(TerminalBannerForTest));
      final width = painter.rows.first.length * painter.cell;
      expect(width, lessThanOrEqualTo(box.width + .01), reason: text);
      expect(painter.cell * 5, lessThanOrEqualTo(box.height), reason: text);
      // Short banners keep the seven-letter cell size instead of growing.
      expect(painter.cell, lessThanOrEqualTo(360 / 27 + .01), reason: text);
    }
    await tester.binding.setSurfaceSize(null);
  });

  test('clock text follows the 12h / 24h setting', () {
    expect(clockText(DateTime(2026, 1, 1, 0, 5), true), '00:05');
    expect(clockText(DateTime(2026, 1, 1, 0, 5), false), '12:05 am');
    expect(clockText(DateTime(2026, 1, 1, 12, 0), false), '12:00 pm');
    expect(clockText(DateTime(2026, 1, 1, 14, 30), false), '2:30 pm');
    expect(
      clockText(DateTime(2026, 1, 1, 14, 30, 7), true, seconds: true),
      '14:30:07',
    );
    expect(
      clockText(DateTime(2026, 1, 1, 14, 30, 7), false, seconds: true),
      '2:30:07 pm',
    );
  });

  testWidgets('clock time is large and centred under the banner row', (
    tester,
  ) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    // The time with its cursor, as one centred group.
    final time = tester.getRect(find.byKey(const ValueKey('clock-face')));
    final row = tester.getRect(find.byKey(const ValueKey('banner-row')));
    // Centred on the screen, big, below the banner row; no card behind it.
    expect((time.center.dx - 195).abs(), lessThan(2));
    expect(time.height, greaterThan(40));
    expect(time.top, greaterThan(row.bottom));
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('clock-face')),
        matching: find.byType(UiCard),
      ),
      findsNothing,
    );
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets('banner row: banner left, settings and new-tab buttons right', (
    tester,
  ) async {
    final shell = FakeShell();
    await shell.updateSettings(
      const Settings(
        bgMode: BgMode.image,
        wallpapers: ['/wall/one.jpg', '/wall/two.jpg'],
        wallpaperIndex: 0,
      ),
    );
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    await tester.pump();
    // The ▲▼ wallpaper buttons are gone (`bg next` / `bg prev` remain).
    expect(find.byKey(const ValueKey('wallpaper-previous')), findsNothing);
    expect(find.byKey(const ValueKey('quick-app-1')), findsNothing);
    final banner = tester.getRect(
      find.byWidgetPredicate((w) => w.runtimeType.toString() == '_AsciiBanner'),
    );
    final settings = tester.getRect(
      find.byKey(const ValueKey('home-settings')),
    );
    final newTab = tester.getRect(find.byKey(const ValueKey('home-new-tab')));
    expect(banner.left, lessThan(24));
    expect(settings.left, greaterThan(banner.right));
    expect(newTab.left, greaterThanOrEqualTo(settings.right));
    expect(newTab.right, greaterThan(390 - 20));
    expect(
      newTab.size,
      const Size(40, 40),
      reason: 'a 34 px circle in a finger-sized target',
    );

    await shell.run('bg next');
    await tester.pump();
    expect(shell.settings.wallpaperIndex, 1);
    final backdrop = tester.widget<UiGlassBackdrop>(
      find.byType(UiGlassBackdrop),
    );
    expect((backdrop.image as FileImage).file.path, '/wall/two.jpg');

    // The gear opens edit mode.
    await tester.tap(find.byKey(const ValueKey('home-settings')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('edit-window')), findsOneWidget);
    shell.dispose();
  });

  testWidgets(
    'quick apps sheet: pick an app by typing, or go back to the defaults',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform()
        ..apps = const [
          AppInfo(label: 'Spotify', package: 'com.spotify.music'),
          AppInfo(label: 'Calculator', package: 'calc'),
        ];
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: StreamBuilder<void>(
            stream: shell.changes,
            builder: (_, _) => SettingsSheet(
              category: SettingsCategory.quick,
              shell: shell,
              platform: platform,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('camera (default)'), findsOneWidget);
      expect(find.text('assistant (default)'), findsOneWidget);
      final picker = find.descendant(
        of: find.byKey(const ValueKey('quick-picker-2')),
        matching: find.byType(EditableText),
      );
      await tester.tap(picker);
      await tester.pump();
      await tester.enterText(picker, 'spot');
      await tester.pump();
      await tester.tap(find.text('Spotify').last);
      await tester.pump();
      await tester.pump();
      expect(shell.settings.quickApps, ['@camera', 'com.spotify.music']);
      await tester.tap(find.text('reset'));
      await tester.pump();
      await tester.pump();
      expect(shell.settings.quickApps, ['@camera', '@assistant']);
      shell.dispose();
    },
  );

  testWidgets('wallpaper sheet displays, selects, and removes thumbnails', (
    tester,
  ) async {
    final shell = FakeShell();
    await shell.updateSettings(
      const Settings(
        bgMode: BgMode.image,
        wallpapers: ['/wall/one.jpg', '/wall/two.jpg'],
      ),
    );
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: SettingsSheet(category: SettingsCategory.wallpaper, shell: shell),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('wallpaper-grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallpaper-thumbnail-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallpaper-thumbnail-1')), findsOneWidget);
    expect(find.byType(Image), findsNWidgets(2));
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Image && widget.image is ResizeImage,
      ),
      findsNWidgets(2),
    );

    await tester.tap(find.byKey(const ValueKey('wallpaper-thumbnail-1')));
    await tester.pump();
    expect(shell.settings.wallpaperIndex, 1);
    await tester.tap(find.byKey(const ValueKey('wallpaper-remove-1')));
    await tester.pump();
    expect(shell.settings.wallpapers, ['/wall/one.jpg']);
    expect(find.byKey(const ValueKey('wallpaper-thumbnail-1')), findsNothing);
    shell.dispose();
  });

  testWidgets(
    'lock screen wallpaper controls use the current image or picker',
    (tester) async {
      final shell = FakeShell();
      final platform = FakePlatform()..pickedWallpaper = '/private/picked.jpg';
      await shell.updateSettings(
        const Settings(
          bgMode: BgMode.image,
          wallpapers: ['/private/current.jpg'],
        ),
      );
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: SettingsSheet(
            category: SettingsCategory.wallpaper,
            shell: shell,
            platform: platform,
          ),
        ),
      );
      await tester.pump();
      // The drawer's title bar names the category; the body has no heading.
      expect(find.text('[wallpaper]'), findsNothing);
      expect(
        find.byKey(const ValueKey('lock-screen-wallpaper')),
        findsOneWidget,
      );
      expect(find.text('same as home'), findsOneWidget);
      expect(find.text('pick photo'), findsOneWidget);
      await tester.tap(find.text('same as home'));
      await tester.pump();
      expect(platform.lockWallpaperPaths, ['/private/current.jpg']);
      await tester.tap(find.text('pick photo'));
      await tester.pump();
      expect(platform.lockWallpaperPaths, [
        '/private/current.jpg',
        '/private/picked.jpg',
      ]);
      shell.dispose();
    },
  );

  testWidgets('header clock advances when a minute passes', (tester) async {
    final shell = FakeShell();
    var now = DateTime(2026, 11, 27, 0, 59, 30);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, clock: () => now),
      ),
    );
    await tester.pump();
    String clockText() => tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .firstWhere(
          (d) => RegExp(r'^\d\d:\d\d:\d\d$').hasMatch(d),
          orElse: () => '',
        );
    expect(clockText(), '00:59:30');
    now = DateTime(2026, 11, 27, 1, 0, 0, 100);
    await tester.pump(const Duration(seconds: 31));
    expect(clockText(), '01:00:00');
    shell.dispose();
  });

  testWidgets('clock shows seconds, no cursor, and stops in the background', (
    tester,
  ) async {
    final shell = FakeShell();
    var now = DateTime(2026, 11, 27, 9, 15, 2, 0);
    var reads = 0;
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(
          shell: shell,
          clock: () {
            reads++;
            return now;
          },
        ),
      ),
    );
    await tester.pump();
    String time() =>
        tester.widget<Text>(find.byKey(const ValueKey('clock-time'))).data!;
    expect(time(), '09:15:02');
    expect(find.byKey(const ValueKey('clock-cursor')), findsNothing);
    expect(find.text('\u2588'), findsNothing);
    now = DateTime(2026, 11, 27, 9, 15, 3, 30);
    await tester.pump(const Duration(milliseconds: 1100));
    expect(time(), '09:15:03');
    // In the background nothing ticks: no timer wakes it to read the time.
    // (Frames stop while paused, so the screen can't show this; count reads.)
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    final before = reads;
    now = DateTime(2026, 11, 27, 9, 15, 9, 30);
    await tester.pump(const Duration(seconds: 6));
    expect(reads, before, reason: 'the clock woke up in the background');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(time(), '09:15:09');
    shell.dispose();
  });

  test('key bar layout: two rows of eight, ~ under tab, CTRL under esc', () {
    final k = keyBarLayout('()');
    expect(k, hasLength(16));
    expect(k[0], 'tab');
    expect(k[8], '~'); // under tab: the tab switcher
    expect(k[7], 'esc');
    expect(k[15], 'ctrl'); // under esc
    expect(k[6], '/');
    expect(k, isNot(contains('clr')));
    expect(k, isNot(contains(';'))); // lives in the : pop-up
    // Inverted T in the middle: up above down, left and right beside down.
    final up = k.indexOf('↑'), down = k.indexOf('↓');
    expect(down - up, 8);
    expect(up, 4);
    expect(k[down - 1], '←');
    expect(k[down + 1], '→');
    // Brackets keep working whatever the pair.
    expect(keyBarLayout('[]'), containsAll(['[', ']']));
  });

  testWidgets(
    'launcher: CTRL then a letter from the phone keyboard runs the shortcut',
    (tester) async {
      final shell = FakeShell();
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell),
        ),
      );
      await tester.pump();
      await _showKeyboard(tester); // the key bar only shows with the keyboard
      final prompt = find.bySemanticsLabel('Command prompt');
      await tester.enterText(prompt, 'start foo bar');
      await tester.pump();
      // CTRL, then "w" typed: deletes the last word instead of typing w.
      await tester.tap(find.text('CTRL'));
      await tester.pump();
      await tester.enterText(prompt, 'start foo barw');
      await tester.pump();
      expect(find.text('start foo '), findsOneWidget);
      expect(find.text('start foo barw'), findsNothing);
      // CTRL, then "c": clears the line.
      await tester.tap(find.text('CTRL'));
      await tester.pump();
      await tester.enterText(prompt, 'start foo c');
      await tester.pump();
      expect(find.text('start foo '), findsNothing);
      expect(find.text('start foo c'), findsNothing);
      // Without CTRL a letter just types.
      await tester.enterText(prompt, 'ab');
      await tester.pump();
      expect(find.text('ab'), findsOneWidget);
      shell.dispose();
    },
  );

  group('key bar only with the keyboard', () {
    Future<FakeShell> pumpHome(
      WidgetTester tester, {
      Size size = const Size(390, 844),
    }) async {
      final shell = FakeShell();
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      // A fixed time: with the real one, the clock's minute tick can land in
      // the "nothing keeps animating" check and fail it.
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(
            shell: shell,
            clock: () => DateTime(2026, 1, 1, 12, 0, 30),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      return shell;
    }

    final keyBar = find.byKey(const ValueKey('key-bar'));
    double keyBarShown(WidgetTester tester) {
      if (keyBar.evaluate().isEmpty) return 0;
      final align = find.ancestor(of: keyBar, matching: find.byType(Align));
      final factor = align.evaluate().isEmpty
          ? null
          : tester.widget<Align>(align.first).heightFactor;
      return factor ?? 1;
    }

    testWidgets(
      'hidden on the home screen, slides in with the keyboard, out again without it',
      (tester) async {
        final shell = await pumpHome(tester);
        expect(keyBar, findsNothing);
        expect(find.text('CTRL'), findsNothing);

        await tester.showKeyboard(find.byType(EditableText).first);
        tester.view.viewInsets = FakeViewPadding(
          bottom: 300 * tester.view.devicePixelRatio,
        );
        addTearDown(tester.view.resetViewInsets);
        await tester.pump(); // keyboard reported
        await tester.pump(const Duration(milliseconds: 60)); // part way
        final mid = keyBarShown(tester);
        expect(
          mid,
          inExclusiveRange(0.0, 1.0),
          reason: 'animates in, not a jump',
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(keyBarShown(tester), 1);
        // It sits right above the keyboard.
        expect(tester.getBottomLeft(keyBar).dy, closeTo(844 - 300, 2));

        // Keyboard goes down: slides away and isn't built any more.
        tester.view.resetViewInsets();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(keyBarShown(tester), inExclusiveRange(0.0, 1.0));
        await tester.pump(const Duration(milliseconds: 400));
        expect(keyBar, findsNothing);
        // Nothing keeps animating once it's done (the header's unfold included).
        await tester.pump(const Duration(seconds: 1));
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(tester.binding.transientCallbackCount, 0);
        shell.dispose();
      },
    );

    testWidgets('instant with animations off (no in-between frame)', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final shell = await pumpHome(tester);
      await tester.showKeyboard(find.byType(EditableText).first);
      tester.view.viewInsets = FakeViewPadding(
        bottom: 300 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      await tester.pump();
      expect(keyBar, findsOneWidget);
      expect(
        find.ancestor(of: keyBar, matching: find.byType(Opacity)),
        findsNothing,
      );
      tester.view.resetViewInsets();
      await tester.pump();
      expect(keyBar, findsNothing);
      shell.dispose();
    });

    testWidgets('Home press closes the keyboard and the key bar with it', (
      tester,
    ) async {
      final shell = await pumpHome(tester);
      await tester.showKeyboard(find.byType(EditableText).first);
      tester.view.viewInsets = FakeViewPadding(
        bottom: 300 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(keyBar, findsOneWidget);
      // Leaving drops focus; Android may still report the old keyboard for a moment.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(keyBar, findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      shell.dispose();
    });

    testWidgets('a small phone with the keyboard up has no overflow', (
      tester,
    ) async {
      final shell = await pumpHome(tester, size: const Size(360, 640));
      await tester.showKeyboard(find.byType(EditableText).first);
      tester.view.viewInsets = FakeViewPadding(
        bottom: 260 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      for (var i = 0; i < 12; i++) {
        await tester.pump(
          const Duration(milliseconds: 40),
        ); // every step of the slide
        expect(tester.takeException(), isNull, reason: 'frame $i');
      }
      expect(keyBar, findsOneWidget);
      expect(find.bySemanticsLabel('Command prompt'), findsOneWidget);
      shell.dispose();
    });
  });

  testWidgets(
    'the current wallpaper thumbnail is outlined in front of its picture',
    (tester) async {
      final shell = FakeShell();
      await shell.updateSettings(
        shell.settings.copyWith(
          bgMode: BgMode.image,
          wallpapers: ['/nonexistent/a.png', '/nonexistent/b.png'],
          wallpaperIndex: 1,
        ),
      );
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          builder: (context, child) =>
              LauncherTheme(shell: shell, child: child!),
          home: TerminalShell(shell: shell),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.longPressAt(_middle(tester));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('edit-tile-wallpaper')));
      await tester.pump(const Duration(milliseconds: 400));
      DecoratedBox frame(int i) => tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byKey(ValueKey('wallpaper-thumbnail-$i')),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is DecoratedBox &&
                    (w.decoration as BoxDecoration).border != null,
              ),
            )
            .first,
      );
      final current = frame(1), other = frame(0);
      expect(current.position, DecorationPosition.foreground);
      final ctx = tester.element(
        find.byKey(const ValueKey('wallpaper-thumbnail-1')),
      );
      expect(
        ((current.decoration as BoxDecoration).border as Border).top.color,
        ctx.ui.primary,
      );
      expect(
        ((other.decoration as BoxDecoration).border as Border).top.color,
        isNot(ctx.ui.primary),
      );
      shell.dispose();
    },
  );

  testWidgets('setup progress stays on one line in the command blob', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    for (final pct in [5, 40, 80, 100]) {
      platform.eventsController.add('bootstrap:download:$pct');
      await tester.pump();
    }
    platform.eventsController.add('bootstrap:extract');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    // In the command blob, one redrawn line.
    final blob = find.byKey(const ValueKey('blob-command'));
    expect(
      find.descendant(
        of: blob,
        matching: find.textContaining('downloading dependencies ['),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: blob, matching: find.textContaining('100%')),
      findsOneWidget,
    );
    platform.eventsController.add('bootstrap:done');
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));
    expect(blob, findsNothing, reason: '"ready" folds away by itself');
    shell.dispose();
  });

  testWidgets('short text canvas keeps open for vertical drags and a fling', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = FakePlatform();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(shell.dispose);
    addTearDown(platform.eventsController.close);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    platform.eventsController.add(
      'agentShow:${jsonEncode({
        'v': 2,
        'title': 'short canvas',
        'blocks': [
          {
            'id': 'short-text',
            'type': 'text',
            'nodes': [
              {
                't': 'p',
                'runs': [
                  {'text': 'A short text-only canvas.'},
                ],
              },
            ],
          },
        ],
      })}',
    );
    await tester.pumpAndSettle();

    final canvas = find.byKey(const ValueKey('agent-canvas'));
    final blocks = find.byKey(const ValueKey('agent-canvas-blocks'));
    expect(canvas, findsOneWidget);
    await tester.drag(blocks, const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(canvas, findsOneWidget, reason: 'dragging up must not dismiss it');
    await tester.drag(blocks, const Offset(0, 100));
    await tester.pumpAndSettle();
    expect(canvas, findsOneWidget, reason: 'dragging down must not dismiss it');
    await tester.fling(blocks, const Offset(0, -300), 1200);
    await tester.pumpAndSettle();
    expect(canvas, findsOneWidget, reason: 'flinging up must not dismiss it');
  });

  testWidgets('long text canvas scrolls and stays open', (tester) async {
    final shell = FakeShell();
    final platform = FakePlatform();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(shell.dispose);
    addTearDown(platform.eventsController.close);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    platform.eventsController.add(
      'agentShow:${jsonEncode({
        'v': 2,
        'title': 'long canvas',
        'blocks': [
          {
            'id': 'long-text',
            'type': 'text',
            'nodes': [
              for (var i = 0; i < 40; i++) {
                  't': 'p',
                  'runs': [
                    {'text': 'Canvas line $i'},
                  ],
                },
            ],
          },
        ],
      })}',
    );
    await tester.pumpAndSettle();

    final canvas = find.byKey(const ValueKey('agent-canvas'));
    final scroll = find.descendant(
      of: canvas,
      matching: find.byType(Scrollable),
    );
    expect(canvas, findsOneWidget);
    await tester.dragFrom(tester.getRect(scroll).center, const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scroll).position.pixels,
      greaterThan(0),
      reason: 'the canvas itself should receive the drag',
    );
    expect(canvas, findsOneWidget);
  });

  testWidgets('renders prompt and key bar', (tester) async {
    final shell = FakeShell();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    expect(find.text('~ \$'), findsOneWidget);
    // No keyboard, no key bar.
    expect(find.text('tab'), findsNothing);
    expect(find.text('CTRL'), findsNothing);
    // Only the prompt is a card: the clock sits on the wallpaper, the keys are caps.
    expect(find.byType(UiCard), findsOneWidget);
    shell.dispose();
  });

  testWidgets('a typed line with spaces around it is run and logged trimmed, '
      'as its own history row', (tester) async {
    final shell = FakeShell();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    final prompt = find.bySemanticsLabel('Command prompt');
    // A leading space used to make the logged line look like an agent tool
    // line ("  › bash: ..."), so it had no history row of its own.
    await tester.enterText(prompt, '  bg black  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(shell.entered.last, 'bg black');
    await tester.pump(const Duration(seconds: 3));

    await tester.enterText(prompt, 'history');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('\$ bg black'), findsOneWidget);
    expect(find.text('background updated'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    shell.dispose();
  });

  testWidgets('clear removes earlier terminal output', (tester) async {
    final shell = _ClearShell();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();

    final prompt = find.bySemanticsLabel('Command prompt');
    await tester.enterText(prompt, 'show output');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('earlier output'), findsOneWidget);

    await tester.enterText(prompt, 'clear');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('earlier output'), findsNothing);
    expect(find.text('clear'), findsNothing);
    shell.dispose();
  });

  testWidgets(
    'now-playing pane appears from a session and hides when it ends',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform()..musicState = _musicState();
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      expect(find.text('Song'), findsOneWidget);
      expect(find.text('Artist'), findsOneWidget);
      expect(find.byType(NowPlayingPane), findsOneWidget);
      platform.musicEventsController.add(null);
      await tester.pump();
      expect(find.byType(NowPlayingPane), findsNothing);
      shell.dispose();
    },
  );

  testWidgets('now-playing controls use launcher controls and send commands', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform()..musicState = _musicState();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    expect(find.text('NOW PLAYING'), findsOneWidget);
    expect(find.text('Player'), findsWidgets);
    expect(find.text('LIVE'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Previous track'));
    await tester.tap(find.bySemanticsLabel('Pause'));
    await tester.tap(find.bySemanticsLabel('Next track'));
    expect(platform.musicControls, ['prev', 'pause', 'next']);
    // The player is exactly as wide as the prompt under it.
    Rect card(Finder inside) => tester.getRect(
      find.ancestor(of: inside, matching: find.byType(UiCard)).first,
    );
    final player = card(find.text('NOW PLAYING'));
    final prompt = card(find.byType(EditableText).first);
    expect(player.left, prompt.left);
    expect(player.right, prompt.right);
    expect(player.bottom, lessThanOrEqualTo(prompt.top));
    shell.dispose();
  });

  testWidgets('now-playing marks non-seekable streams as live', (tester) async {
    final shell = FakeShell();
    final platform = _CountingPlatform()
      ..musicState = _musicState(durationMs: 0, canSeek: false);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    expect(find.text('LIVE'), findsOneWidget);
    expect(find.text('Player'), findsNothing);
    shell.dispose();
  });

  testWidgets('now-playing uses artwork when supplied and an icon otherwise', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform()..musicState = _musicState();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    final fallbackIcon = find.descendant(
      of: find.byType(NowPlayingPane),
      matching: find.byType(UiIcon),
    );
    expect(fallbackIcon, findsOneWidget);
    expect(
      tester.widget<UiIcon>(fallbackIcon).icon,
      HugeIcons.strokeRoundedMusicNote01,
    );

    platform.musicEventsController.add(_musicState(artwork: _onePixelPng));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(NowPlayingPane),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    expect(fallbackIcon, findsNothing);
    shell.dispose();
  });

  testWidgets('a paused session on its own (closed Spotify) shows no pane', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform()
      ..musicState = _musicState(playing: false);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byType(NowPlayingPane), findsNothing);
    // The same after coming back to the launcher.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(find.byType(NowPlayingPane), findsNothing);
    shell.dispose();
  });

  testWidgets(
    'pausing keeps the pane briefly with play, then hides it; playing brings it back',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform()..musicState = _musicState();
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      expect(find.byType(NowPlayingPane), findsOneWidget);
      platform.musicEventsController.add(_musicState(playing: false));
      await tester.pump();
      expect(
        find.bySemanticsLabel('Play'),
        findsOneWidget,
      ); // still there to resume
      await tester.pump(const Duration(seconds: 7));
      expect(find.byType(NowPlayingPane), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.byType(NowPlayingPane), findsNothing);
      // Paused and hidden: nothing keeps running.
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      platform.musicEventsController.add(_musicState());
      await tester.pump();
      await tester.pump(); // the event lands on the next frame
      expect(find.byType(NowPlayingPane), findsOneWidget);
      // Resuming within the grace keeps it up for good.
      platform.musicEventsController.add(_musicState(playing: false));
      await tester.pump(const Duration(seconds: 3));
      platform.musicEventsController.add(_musicState());
      await tester.pump(const Duration(seconds: 10));
      expect(find.byType(NowPlayingPane), findsOneWidget);
      platform.musicEventsController.add(null);
      await tester.pump();
      shell.dispose();
    },
  );

  testWidgets(
    'playing progress advances locally and stops on lifecycle pause',
    (tester) async {
      final shell = FakeShell();
      final start = DateTime(2026, 11, 27, 12, 0, 0);
      var now = start;
      final platform = _CountingPlatform()
        ..musicState = _musicState(
          positionUpdateTime: start.millisecondsSinceEpoch,
        );
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(
            shell: shell,
            platform: platform,
            clock: () => now,
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('0:01'), findsOneWidget);
      now = start.add(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('0:03'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      shell.dispose();
    },
  );

  testWidgets('panes fit without overflow at supported widths', (tester) async {
    final shell = FakeShell();
    for (final width in [360.0, 390.0, 412.0]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      tester.view.resetViewInsets();
      await tester.pumpWidget(
        UiApp(
          background: const Color(0x00000000),
          theme: UiThemeName.dark,
          config: const UiConfig(glass: true, radius: true),
          home: TerminalShell(shell: shell),
        ),
      );
      await tester.pump();
      expect(find.byType(UiCard), findsOneWidget, reason: 'closed $width');
      expect(tester.takeException(), isNull, reason: 'closed $width');

      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1)); // header fold animation
      expect(find.byType(UiCard), findsNWidgets(1), reason: 'open $width');
      expect(tester.takeException(), isNull, reason: 'open $width');
    }
    tester.view.resetViewInsets();
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets(
    'surfaces match the keyboard: flat see-through caps on a dark strip, no glass',
    (tester) async {
      final shell = FakeShell();
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        UiApp(
          background: const Color(0x00000000),
          theme: UiThemeName.dark,
          config: const UiConfig(glass: true, radius: true),
          home: TerminalShell(shell: shell),
        ),
      );
      await tester.pump();
      await tester.enterText(find.bySemanticsLabel('Command prompt'), 'a');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1)); // header fold animation
      // Only the prompt is a card; suggestions are a plain strip like the keyboard's.
      expect(find.byType(UiCard), findsNWidgets(1));
      await tester.enterText(find.bySemanticsLabel('Command prompt'), 'apps');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.byType(UiCard),
        findsNWidgets(2),
      ); // the apps list and the prompt
      expect(
        find
            .byType(UiCard)
            .evaluate()
            .every((e) => (e.widget as UiCard).glass == false),
        isTrue,
        reason: 'no glass cards',
      );
      expect(find.byType(BackdropFilter), findsNothing);
      // Cards wear the theme's surface (Cocoa Dark by default, as in the design).
      final card = tester.element(find.byType(UiCard).first);
      expect(card.ui.surface, LauncherPalette.cocoa.surface);
      expect(card.ui.border, LauncherPalette.cocoa.border);
      // Keyboard down: the rail and prompt sit on the wallpaper, no strip.
      expect(find.byKey(const ValueKey('key-strip')), findsNothing);
      // Keyboard up: the key bar has the keyboard's near-black behind it.
      tester.view.viewInsets = FakeViewPadding(
        bottom: 300 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      await tester.showKeyboard(find.bySemanticsLabel('Command prompt'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final strip = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('key-strip')),
      );
      expect(strip.color, keyStripColour);
      expect(strip.color.a, inExclusiveRange(0.5, 1.0));
      shell.dispose();
    },
  );

  testWidgets('clearing the prompt clears its suggestions', (tester) async {
    final shell = FakeShell();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    await _showKeyboard(tester);
    final prompt = find.bySemanticsLabel('Command prompt');
    await tester.enterText(prompt, 'a');
    await tester.pump();
    expect(find.text('apps'), findsWidgets);
    await tester.enterText(prompt, '');
    await tester.pump();
    expect(find.text('apps'), findsNothing);
    shell.dispose();
  });

  testWidgets('the clock swipes over to the calendar; each opens its app', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('clock-pane')));
    await tester.pump();
    final row = tester.getRect(find.byKey(const ValueKey('banner-row')));
    expect(
      tester.getRect(find.byKey(const ValueKey('clock-face'))).top,
      greaterThan(row.bottom),
    );

    await tester.fling(
      find.byKey(const ValueKey('home-widget-pager')),
      const Offset(-300, 0),
      1000,
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // The time flew up into the banner row, left of the buttons.
    final time = tester.getRect(find.byKey(const ValueKey('clock-face')));
    expect(time.center.dy, inInclusiveRange(row.top, row.bottom));
    expect(
      time.right,
      lessThanOrEqualTo(
        tester.getRect(find.byKey(const ValueKey('home-settings'))).left + 1,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('calendar-pane')));
    await tester.pump();
    expect(platform.openedRoles, ['clock', 'calendar']);
    shell.dispose();
  });

  testWidgets(
    'calendar days with events get a dot, asked for only when the calendar is shown',
    (tester) async {
      final shell = FakeShell();
      var now = DateTime(2026, 12, 10, 9);
      final platform = _CalendarPlatform()..days = const [3, 10, 24];
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(
            shell: shell,
            platform: platform,
            clock: () => now,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        platform.queries,
        isEmpty,
        reason: 'nothing is asked while the clock page shows',
      );

      final pager = find.byKey(const ValueKey('home-widget-pager'));
      Future<void> swipe(double dx) async {
        await tester.fling(pager, Offset(dx, 0), 1000);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      final dots = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('calendar-dot-'),
      );
      await swipe(-300);
      expect(platform.queries, [(2026, 12)]);
      expect(dots, findsNWidgets(3));
      for (final day in const [3, 10, 24]) {
        final dot = tester.getRect(find.byKey(ValueKey('calendar-dot-$day')));
        final number = tester.getRect(find.text('$day').last);
        expect(dot.width, inInclusiveRange(3.0, 4.0));
        expect(
          dot.center.dx,
          closeTo(number.center.dx, 0.5),
          reason: 'day $day: centred under its number',
        );
        expect(
          dot.top,
          greaterThanOrEqualTo(number.bottom - 0.5),
          reason: 'day $day: under its number',
        );
      }
      expect(find.byKey(const ValueKey('calendar-dot-11')), findsNothing);

      // Back to the clock and over again, same month: no new query.
      await swipe(300);
      await swipe(-300);
      expect(platform.queries, [(2026, 12)]);
      expect(dots, findsNWidgets(3));

      // Nothing keeps animating once it has settled.
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // The month turns while the launcher is away: nothing is asked until it
      // is back in front, then the new month is.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now = DateTime(2027, 1, 2, 9);
      await tester.pump(const Duration(minutes: 2));
      expect(platform.queries, [(2026, 12)]);
      platform.days = const [7];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(platform.queries, [(2026, 12), (2027, 1)]);
      expect(dots, findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-dot-7')), findsOneWidget);
      shell.dispose();
    },
  );

  testWidgets(
    'without the calendar interface the calendar still shows, with no dots',
    (tester) async {
      final shell = FakeShell();
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(
            shell: shell,
            platform: _CountingPlatform(),
            clock: () => DateTime(2026, 12, 10, 9),
          ),
        ),
      );
      await tester.pump();
      await tester.fling(
        find.byKey(const ValueKey('home-widget-pager')),
        const Offset(-300, 0),
        1000,
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('24'), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-dot-24')), findsNothing);
      shell.dispose();
    },
  );

  testWidgets('tab accepts first suggestion without closing keyboard', (
    tester,
  ) async {
    final shell = FakeShell();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    await _showKeyboard(tester);
    await tester.enterText(find.bySemanticsLabel('Command prompt'), 'a');
    await tester.pump();
    await tester.tap(find.text('tab'));
    await tester.pump();
    expect(find.text('apps'), findsWidgets);
    shell.dispose();
  });

  testWidgets('keyboard inset keeps key bar attached and prompt visible', (
    tester,
  ) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(420, 760));
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1)); // focus, then header fold
    await tester.pump(
      const Duration(milliseconds: 400),
    ); // the key bar slides in
    final keyBarBottom = tester
        .getBottomRight(find.byKey(const ValueKey('key-bar')))
        .dy;
    final mediaInset = find
        .byType(MediaQuery)
        .evaluate()
        .map((element) => (element.widget as MediaQuery).data.viewInsets.bottom)
        .firstWhere((inset) => inset > 0);
    expect(keyBarBottom, closeTo(760 - mediaInset, 1));
    expect(find.bySemanticsLabel('Command prompt'), findsOneWidget);
    tester.view.resetViewInsets();
    shell.dispose();
  });

  testWidgets('apps command opens a compact list pane', (tester) async {
    final shell = FakeShell();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    await tester.enterText(find.bySemanticsLabel('Command prompt'), 'apps');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('apps'), findsWidgets);
    expect(find.text('Example'), findsOneWidget);
    // Tapping the row launches exactly that package and logs it.
    await tester.tap(find.text('Example'));
    await tester.pump();
    expect(shell.launched, ['com.example.app']);
    expect(find.text('launching com.example.app...'), findsOneWidget);
    shell.dispose();
  });

  testWidgets(
    'settings changes do not reload the wallpaper (no full-screen flash)',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform();
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(platform.wallpaperCalls, 1);
      for (var i = 0; i < 5; i++) {
        shell.controller.add(
          null,
        ); // a setting, the directory or the app list changed
        await tester.pump();
      }
      expect(platform.wallpaperCalls, 1);
      // A real wallpaper change does reload it.
      platform.eventsController.add('wallpaperChanged');
      await tester.pump();
      await tester.pump();
      expect(platform.wallpaperCalls, 2);
      shell.dispose();
    },
  );

  testWidgets(
    'app icons keep one decoded image across rebuilds (no blinking)',
    (tester) async {
      final shell = FakeShell()..icon = _onePixelPng;
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell),
        ),
      );
      await tester.pump();
      await tester.enterText(find.bySemanticsLabel('Command prompt'), 'apps');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump();
      ImageProvider provider() => tester
          .widget<Image>(
            find.byWidgetPredicate((w) => w is Image && w.width == 14),
          )
          .image;
      final first = provider();
      // Typing rebuilds the whole shell; the icon must not get a new image.
      await tester.enterText(find.bySemanticsLabel('Command prompt'), 'a');
      await tester.pump();
      expect(identical(provider(), first), isTrue);
      shell.dispose();
    },
  );

  testWidgets('leaving the launcher drops the keyboard and the open list', (
    tester,
  ) async {
    final shell = FakeShell();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    await tester.enterText(find.bySemanticsLabel('Command prompt'), 'apps');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('Example'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('Example'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    shell.dispose();
  });

  testWidgets('Home pressed while in front closes the list', (tester) async {
    final shell = FakeShell();
    final platform = _CountingPlatform();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.enterText(find.bySemanticsLabel('Command prompt'), 'apps');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('Example'), findsOneWidget);
    platform.eventsController.add('homePressed');
    await tester.pump();
    expect(find.text('Example'), findsNothing);
    shell.dispose();
  });

  testWidgets('header folds slowly when the keyboard opens', (tester) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('header-expanded')), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 800);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    // Mid-way: both headers are on screen, crossfading.
    expect(find.byKey(const ValueKey('header-expanded')), findsOneWidget);
    expect(find.byKey(const ValueKey('header-collapsed')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('header-expanded')), findsNothing);
    expect(find.byKey(const ValueKey('header-collapsed')), findsOneWidget);
    tester.view.resetViewInsets();
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets('header folds at once when animations are off', (tester) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 800);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('header-expanded')), findsNothing);
    tester.view.resetViewInsets();
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets('a stale keyboard inset without focus keeps the home layout', (
    tester,
  ) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell),
      ),
    );
    await tester.pump();
    // Leaving the launcher drops focus; Android may still report the keyboard.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 800);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('header-expanded')), findsOneWidget);
    // Home layout: a stale inset without focus doesn't bring the key bar up.
    expect(find.byKey(const ValueKey('key-bar')), findsNothing);
    expect(
      tester.getBottomRight(find.bySemanticsLabel('Command prompt')).dy,
      greaterThan(700),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.resetViewInsets();
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets('idle home screen runs no continuous animation (CPU)', (
    tester,
  ) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        background: const Color(0x00000000),
        theme: UiThemeName.dark,
        config: const UiConfig(glass: true, radius: true),
        // A fixed time: the seconds clock wakes once a second, and with the real
        // time the check could land just after a tick (a frame still pending).
        home: TerminalShell(
          shell: shell,
          clock: () => DateTime(2026, 11, 27, 9, 0, 0),
        ),
      ),
    );
    await tester.pump();
    // Idle home: the launcher came back with Home, so the prompt is not focused
    // (a focused prompt blinks its cursor, which is expected while typing).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    // Nothing may keep asking for frames: only the glitch timer (two redraws
    // every 2.6 s) and the minute clock wake the launcher while it sits idle.
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets(
    'glass panes paint the pre-blurred wallpaper, never a live blur (heat)',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform()..musicState = _musicState();
      await tester.pumpWidget(
        UiApp(
          background: const Color(0x00000000),
          theme: UiThemeName.dark,
          config: const UiConfig(glass: true, radius: true),
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(platform.wallpaperCalls, 1);
      expect(find.byType(UiGlassBackdrop), findsOneWidget);
      expect(find.byType(UiCard), findsWidgets);
      // A BackdropFilter re-blurs the screen on every frame for every pane.
      expect(find.byType(BackdropFilter), findsNothing);
      shell.dispose();
    },
  );

  test('usage text: percentages, and -- when the phone hides cpu', () {
    expect(
      usageText(
        const SystemUsage(
          ramUsed: 3,
          ramTotal: 8,
          storageUsed: 68,
          storageTotal: 100,
          cpu: 23.4,
        ),
      ),
      'ram: 38%  cpu: 23%  storage: 68%',
    );
    expect(
      usageText(
        const SystemUsage(
          ramUsed: 1,
          ramTotal: 2,
          storageUsed: 1,
          storageTotal: 4,
        ),
      ),
      'ram: 50%  cpu: --  storage: 25%',
    );
  });

  testWidgets(
    'rail stats sit above the prompt, read every 5 s, never in the background',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform();
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('ram 38%  cpu 23%'), findsOneWidget);
      expect(find.text('storage 68%'), findsOneWidget);
      expect(find.text('CTRL'), findsNothing);
      final prompt = tester.getRect(find.bySemanticsLabel('Command prompt'));
      expect(
        tester.getRect(find.byKey(const ValueKey('dot-rail'))).bottom,
        lessThanOrEqualTo(prompt.top + 1),
      );
      final first = platform.usageCalls;
      await tester.pump(const Duration(seconds: 10));
      expect(platform.usageCalls, first + 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      final away = platform.usageCalls;
      await tester.pump(const Duration(seconds: 30));
      expect(
        platform.usageCalls,
        away,
        reason: 'read usage while in the background',
      );
      await tester.binding.setSurfaceSize(null);
      shell.dispose();
    },
  );

  testWidgets(
    'pulling the log down opens the notification shade, once per swipe',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform();
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      await tester.pump();
      // An empty spot in the middle, between the banner and the prompt.
      final start = _middle(tester);
      await tester.dragFrom(start, const Offset(0, 160));
      await tester.pump();
      expect(platform.shadeOpens, 1);
      // A short nudge isn't a pull.
      await tester.dragFrom(start, const Offset(0, 20));
      await tester.pump();
      expect(platform.shadeOpens, 1);
      // Swiping up never opens it.
      await tester.dragFrom(start, const Offset(0, -160));
      await tester.pump();
      expect(platform.shadeOpens, 1);
      // Let the double-tap detector's 300 ms wait run out.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.binding.setSurfaceSize(null);
      shell.dispose();
    },
  );

  testWidgets('double tap on the empty middle locks; explains when it cannot', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.pump();
    final at = _middle(tester);
    // One tap is not a lock.
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(platform.locks, 0);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(platform.locks, 1);
    expect(find.textContaining('accessibility'), findsNothing);
    expect(platform.opened, isEmpty);
    // Switched off: say so and open the Accessibility settings.
    platform.lockResult = LockResult.off;
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(platform.locks, 2);
    expect(find.textContaining('switched off'), findsOneWidget);
    expect(platform.opened, [LauncherPermission.accessibility]);
    // Switched on but not running: a different fix (off and on again).
    platform.lockResult = LockResult.stopped;
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('off and on again'), findsOneWidget);
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets(
    'after a settings drawer closes, one tap on the prompt opens the keyboard',
    (tester) async {
      final shell = FakeShell();
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          builder: (context, child) =>
              LauncherTheme(shell: shell, child: child!),
          home: TerminalShell(shell: shell, platform: _CountingPlatform()),
        ),
      );
      await tester.pump();
      await tester.pump();
      final prompt = find.byType(EditableText).first;
      // A first frame starts the animations, a second one ends them.
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
      }

      bool promptFocused() =>
          tester.widget<EditableText>(prompt).focusNode.hasFocus;

      for (final tile in ['agent', 'clock']) {
        await tester.tap(find.byKey(const ValueKey('home-settings')));
        await settle();
        await tester.tap(find.byKey(ValueKey('edit-tile-$tile')));
        await settle();
        expect(promptFocused(), isFalse, reason: tile);
        // The drawer closes back to edit mode (the tile column).
        await tester.binding.handlePopRoute();
        await settle();
        expect(
          find.byKey(const ValueKey('edit-tile-wallpaper')),
          findsOneWidget,
          reason: tile,
        );
        // The first tap on the prompt leaves edit mode and focuses it.
        await tester.tapAt(tester.getCenter(prompt));
        await settle();
        expect(
          find.byKey(const ValueKey('edit-tile-wallpaper')),
          findsNothing,
          reason: tile,
        );
        expect(promptFocused(), isTrue, reason: tile);
        expect(tester.testTextInput.isVisible, isTrue, reason: tile);
        FocusManager.instance.primaryFocus?.unfocus();
        await settle();
      }

      // A tap elsewhere on the page only leaves edit mode.
      await tester.tap(find.byKey(const ValueKey('home-settings')));
      await settle();
      await tester.tapAt(_middle(tester));
      await settle();
      expect(find.byKey(const ValueKey('edit-tile-wallpaper')), findsNothing);
      expect(promptFocused(), isFalse);
      await tester.binding.setSurfaceSize(null);
      shell.dispose();
    },
  );

  testWidgets('long press slides home left beside a column of plain tiles', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        builder: (context, child) => LauncherTheme(shell: shell, child: child!),
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.pump();
    final at = _middle(tester);

    await tester.longPressAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(UiDrawer), findsNothing);
    // The page slid left by the tile column's width.
    expect(
      tester.getRect(find.byType(UiGlassBackdrop)).left,
      closeTo(-editPageShift, 1),
    );
    // Tiles are only an icon and a name: no card behind them.
    expect(find.byType(UiCard), findsOneWidget); // the prompt.
    const names = [
      'wallpaper',
      'colours',
      'text',
      'clock',
      'keys',
      'reels',
      'agent',
      'permissions',
      'android',
    ];
    final rects = [
      for (final name in names)
        tester.getRect(find.byKey(ValueKey('edit-tile-$name'))),
    ];
    // Icon and name sit in the middle of each tile, not near its top.
    for (var i = 0; i < names.length; i++) {
      final content = tester.getRect(
        find
            .descendant(
              of: find.byKey(ValueKey('edit-tile-${names[i]}')),
              matching: find.byType(Column),
            )
            .first,
      );
      expect(
        (content.center.dy - rects[i].center.dy).abs(),
        lessThan(1),
        reason: names[i],
      );
      expect(
        (content.center.dx - rects[i].center.dx).abs(),
        lessThan(1),
        reason: names[i],
      );
    }
    // One column down the right edge, equal tiles in three ruled-off groups,
    // all on screen.
    expect(rects.map((r) => r.center.dx.round()).toSet(), hasLength(1));
    expect(rects.first.left, greaterThanOrEqualTo(390 - editPageShift - 1));
    expect(rects.map((r) => r.height.round()).toSet(), hasLength(1));
    expect(rects.first.height, greaterThanOrEqualTo(48));
    expect(
      [
        for (var i = 1; i < rects.length; i++)
          if (rects[i].top - rects[i - 1].bottom > 1) names[i],
      ],
      ['keys', 'permissions'],
    );
    expect(rects.last.bottom, lessThanOrEqualTo(844));
    expect(find.byType(BackdropFilter), findsNothing);

    await tester.tap(find.byKey(const ValueKey('edit-window-tap-target')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('edit-tile-wallpaper')), findsNothing);
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets('long press dismisses the keyboard and opens no live blur', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.pump();
    // The prompt is focused and the keyboard covers the bottom of the screen.
    await tester.showKeyboard(find.byType(EditableText));
    tester.view.viewInsets = FakeViewPadding(
      bottom: 300 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(
      const Duration(milliseconds: 400),
    ); // the key bar slides in
    expect(tester.getRect(find.text('CTRL')).bottom, lessThan(844 - 290));
    // Just above the prompt: the log, between the folded header and the prompt.
    final prompt = tester.getRect(find.byType(EditableText));
    await tester.longPressAt(Offset(195, prompt.top - 60));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(UiDrawer), findsNothing);
    expect(find.byKey(const ValueKey('edit-tile-colours')), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets(
    'tile sheets are per-category, solid, and android runs settings',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform();
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      await tester.pump();
      final at = _middle(tester);
      await tester.longPressAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('edit-tile-colours')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(UiDrawer), findsOneWidget);
      // It sits against the strip, which stays in view and in reach.
      await tester.pumpAndSettle();
      final panel = tester.getRect(find.byType(UiDrawer));
      expect(panel.right, closeTo(390 - editPageShift, 1));
      expect(panel.width, lessThanOrEqualTo(360));
      expect(
        tester.getRect(find.byKey(const ValueKey('edit-tile-clock'))).left,
        greaterThanOrEqualTo(panel.right - 1),
      );
      expect(
        find.descendant(
          of: find.byType(UiDrawer),
          matching: find.byType(UiCard),
        ),
        findsNothing,
      );
      expect(find.text('[colours]'), findsOneWidget);
      expect(find.byType(UiColorPicker), findsOneWidget);
      expect(find.byType(UiSelect), findsNothing);
      final sheet = tester.element(find.byType(SettingsSheet));
      expect(sheet.ui.primary, Color(shell.settings.accent));
      expect(sheet.ui.surface.a, 1);
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('edit-tile-android')));
      await tester.pump();
      expect(shell.entered, contains('settings'));
      await tester.binding.setSurfaceSize(null);
      shell.dispose();
    },
  );

  testWidgets(
    'Back closes the sheet, then edit mode; Home and window tap leave',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform();
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      await tester.pump();
      final at = _middle(tester);
      await tester.longPressAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('edit-tile-clock')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(UiDrawer), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(UiDrawer), findsNothing);
      expect(find.byKey(const ValueKey('edit-tile-clock')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('edit-tile-clock')), findsNothing);

      await tester.longPressAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      platform.eventsController.add('homePressed');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('edit-tile-clock')), findsNothing);

      await tester.longPressAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tapAt(
        tester.getRect(find.byKey(const ValueKey('edit-window'))).center,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('edit-tile-clock')), findsNothing);
      await tester.binding.setSurfaceSize(null);
      shell.dispose();
    },
  );

  testWidgets('the strip switches sections in place; the open one closes', (
    tester,
  ) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: _CountingPlatform()),
      ),
    );
    await tester.pump();
    await tester.pump();
    Future<void> tile(String name) async {
      await tester.tap(find.byKey(ValueKey('edit-tile-$name')));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byKey(const ValueKey('home-settings')));
    await tester.pumpAndSettle();
    await tile('colours');
    expect(find.text('[colours]'), findsOneWidget);
    // Straight to another section: no closing in between.
    await tile('clock');
    expect(find.text('[clock]'), findsOneWidget);
    expect(find.text('[colours]'), findsNothing);
    expect(find.byType(UiDrawer), findsOneWidget);
    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.byKey(const ValueKey('edit-tile-clock'))),
      isSemantics(isSelected: true, label: 'clock'),
    );
    handle.dispose();
    // Its own tile, or a push toward the strip, puts it away.
    await tile('clock');
    expect(find.byType(UiDrawer), findsNothing);
    await tile('text');
    await tester.fling(find.text('[text]'), const Offset(200, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.byType(UiDrawer), findsNothing);
    expect(find.byKey(const ValueKey('edit-tile-text')), findsOneWidget);
    shell.dispose();
  });

  testWidgets('the settings strip and panels fit small and turned screens', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final size in const [Size(320, 568), Size(844, 390)]) {
      final shell = FakeShell();
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        UiApp(
          key: ValueKey(size),
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: _CountingPlatform()),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('home-settings')));
      await tester.pumpAndSettle();
      for (final name in [
        'wallpaper',
        'colours',
        'text',
        'clock',
        'keys',
        'reels',
        'agent',
        'permissions',
      ]) {
        final tile = find.byKey(ValueKey('edit-tile-$name'));
        await tester.ensureVisible(tile);
        await tester.pumpAndSettle();
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(find.text('[$name]'), findsOneWidget, reason: '$size');
        expect(tester.takeException(), isNull, reason: '$name at $size');
      }
      for (final tab in ['voice', 'tasks', 'schedules', 'feedback']) {
        await tester.ensureVisible(
          find.byKey(const ValueKey('edit-tile-agent')),
        );
        if (find.text('[agent]').evaluate().isEmpty) {
          await tester.tap(find.byKey(const ValueKey('edit-tile-agent')));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(ValueKey('settings-tab-$tab')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$tab at $size');
      }
      shell.dispose();
    }
  });

  testWidgets('category controls keep live apply and validation', (
    tester,
  ) async {
    final shell = FakeShell();
    final platform = _CountingPlatform();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: platform),
      ),
    );
    await tester.pump();
    await tester.pump();
    final at = _middle(tester);
    await tester.longPressAt(at);
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byKey(const ValueKey('edit-tile-text')));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last, const Offset(0, -650));
    await tester.pump();
    final font = find.byType(UiSelect);
    await tester.ensureVisible(font);
    await tester.tap(font);
    await tester.pump();
    await tester.tap(find.text('space'));
    await tester.pump();
    expect(shell.settings.font, 'space');
    final banner = find.bySemanticsLabel('Banner text');
    await tester.enterText(banner, 'TOO-LONG9');
    await tester.pump();
    expect(shell.settings.banner, 'ZOURIEL');
    expect(find.text('banner <text>'), findsOneWidget);
    await tester.enterText(banner, 'MENU');
    await tester.pump();
    expect(shell.settings.banner, 'MENU');
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byKey(const ValueKey('edit-tile-wallpaper')));
    await tester.pumpAndSettle();
    final slider = find.byType(UiSlider);
    await tester.tapAt(tester.getTopRight(slider) - const Offset(10, -20));
    await tester.pump();
    expect(shell.settings.dim, greaterThan(0));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('edit-tile-reels')));
    await tester.pumpAndSettle();
    final instagram = find.bySemanticsLabel('instagram blocked').last;
    await tester.ensureVisible(instagram);
    await tester.tap(instagram);
    await tester.pump();
    expect(shell.entered, contains('reels instagram allow'));
    // All five apps have a switch.
    for (final app in [
      'instagram',
      'snapchat',
      'tiktok',
      'youtube',
      'facebook',
    ]) {
      expect(find.byKey(ValueKey('reels-$app')), findsOneWidget, reason: app);
    }
    final youtube = find.bySemanticsLabel('youtube blocked').last;
    await tester.ensureVisible(youtube);
    await tester.tap(youtube);
    await tester.pump();
    expect(shell.entered, contains('reels youtube allow'));
    await tester.binding.setSurfaceSize(null);
    shell.dispose();
  });

  testWidgets(
    'permissions show status, refresh on resume, and open the command',
    (tester) async {
      final shell = FakeShell();
      final platform = _CountingPlatform();
      await tester.binding.setSurfaceSize(const Size(390, 2400));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: shell, platform: platform),
        ),
      );
      await tester.pump();
      await tester.pump();
      final at = _middle(tester);
      await tester.longPressAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('edit-tile-permissions')));
      await tester.pumpAndSettle();
      expect(
        find.text('[off]'),
        findsNWidgets(LauncherPermission.values.length),
      );
      platform.permissionStates[LauncherPermission.home] = true;
      await tester.tap(find.text('home'));
      await tester.pump();
      expect(shell.entered, contains('permissions home'));
      await tester.binding.setSurfaceSize(null);
      shell.dispose();
    },
  );

  testWidgets('terminal shell golden', (tester) async {
    final shell = FakeShell();
    await tester.binding.setSurfaceSize(const Size(420, 760));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        // A fixed time keeps the blinking cursor in the same state every run.
        home: TerminalShell(
          shell: shell,
          clock: () => DateTime(2026, 11, 27, 9, 15, 2),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(TerminalShell),
      matchesGoldenFile('goldens/terminal_shell.png'),
    );
    shell.dispose();
  });
}

class _ClearShell extends FakeShell {
  @override
  Future<CommandResult> run(String line) async {
    entered.add(line);
    if (line == 'clear') return const CommandResult(clearLog: true);
    return const CommandResult(lines: [LogLine('earlier output')]);
  }
}

final _onePixelPng = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0xF8,
  0xFF,
  0xFF,
  0x3F,
  0x00,
  0x05,
  0xFE,
  0x02,
  0xFE,
  0xA7,
  0x35,
  0x81,
  0x84,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

MusicState _musicState({
  bool playing = true,
  int? positionUpdateTime,
  int durationMs = 180000,
  bool canSeek = true,
  Uint8List? artwork,
}) => MusicState(
  package: 'com.player',
  appLabel: 'Player',
  title: 'Song',
  artist: 'Artist',
  durationMs: durationMs,
  positionMs: 1000,
  positionUpdateTime:
      positionUpdateTime ?? DateTime.now().millisecondsSinceEpoch,
  speed: 1,
  playing: playing,
  canSeek: canSeek,
  canNext: true,
  canPrev: true,
  artwork: artwork,
);

/// Counts wallpaper fetches; every other platform call is unused by these tests.
class _CountingPlatform implements PlatformServices {
  @override
  Future<void> setOverlayTheme(String theme) async {}
  int wallpaperCalls = 0;
  final eventsController = StreamController<String>.broadcast();
  final musicEventsController = StreamController<MusicState?>.broadcast();
  MusicState? musicState;
  final musicControls = <String>[];
  @override
  Future<Uint8List?> systemWallpaper(int maxWidth) async {
    wallpaperCalls++;
    return _onePixelPng;
  }

  @override
  Future<void> setShowSystemWallpaper(bool show) async {}
  int locks = 0;
  LockResult lockResult = LockResult.locked;
  final opened = <LauncherPermission>[];
  final permissionStates = <LauncherPermission, bool>{};
  @override
  Future<bool> hasPermission(LauncherPermission p) async =>
      permissionStates[p] ?? false;
  @override
  Future<bool> requestPermission(LauncherPermission p) async {
    opened.add(p);
    return false;
  }

  @override
  Future<LockResult> lockScreen() async {
    locks++;
    return lockResult;
  }

  final openedUrls = <String>[];
  @override
  Future<bool> openUrl(String url) async {
    openedUrls.add(url);
    return true;
  }

  int shadeOpens = 0;
  @override
  Future<void> expandNotifications() async => shadeOpens++;
  int usageCalls = 0;
  @override
  Future<SystemUsage?> systemUsage() async {
    usageCalls++;
    return const SystemUsage(
      ramUsed: 3,
      ramTotal: 8,
      storageUsed: 68,
      storageTotal: 100,
      cpu: 23.4,
    );
  }

  @override
  Stream<String> get events => eventsController.stream;
  @override
  Stream<MusicState?> get musicEvents => musicEventsController.stream;
  @override
  Future<MusicState?> currentMusicState() async => musicState;
  @override
  Future<bool> controlMusic(String action, {int? positionMs}) async {
    musicControls.add(action);
    return true;
  }

  List<AppInfo> apps = const [];
  @override
  Future<List<AppInfo>> listApps() async => apps;

  final openedRoles = <String>[];
  @override
  Future<bool> openDefaultApp(String role) async {
    openedRoles.add(role);
    return true;
  }

  @override
  Future<String?> defaultAppFor(String role) async =>
      role == 'workbook' && workbook ? 'com.zouriel.workbook' : null;
  bool workbook = false;

  @override
  Future<void> setTerminalSessions(int count) async {}

  @override
  Future<AslCommand?> userlandShell(String? cwd) async => null;
  @override
  Future<bool> bootstrapInstalled() async => false;
  @override
  Future<void> installBootstrap(String url, String sha256) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A [_CountingPlatform] that also knows which days have calendar events,
/// recording each month it is asked about.
class _CalendarPlatform extends _CountingPlatform
    implements CalendarEventsPlatform {
  List<int> days = const [];
  final queries = <(int, int)>[];
  @override
  Future<List<int>> calendarEventDays(int year, int month) async {
    queries.add((year, month));
    return days;
  }
}

/// An empty spot in the middle: between the clock widget and the rail (the
/// home surface, with no apps placed).
Offset _middle(WidgetTester tester) {
  final widgets = tester.getRect(
    find.byKey(const ValueKey('home-widget-pager')),
  );
  final rail = tester.getRect(find.byKey(const ValueKey('dot-rail')));
  return Offset(rail.center.dx, (widgets.bottom + rail.top) / 2);
}

/// The phone keyboard up over the prompt, as when the user taps it.
Future<void> _showKeyboard(WidgetTester tester) async {
  await tester.showKeyboard(find.byType(EditableText).first);
  tester.view.viewInsets = FakeViewPadding(
    bottom: 300 * tester.view.devicePixelRatio,
  );
  addTearDown(tester.view.resetViewInsets);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}
