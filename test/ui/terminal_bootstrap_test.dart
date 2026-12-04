import 'dart:convert';
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';

import 'dart:io';

import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/bootstrap.dart';
import 'package:terminal_launcher/core/terminal_store.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:xterm/xterm.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

class _Pty implements TerminalPty {
  final outputController = StreamController<Uint8List>.broadcast();
  final done = Completer<int>();
  final writes = <Uint8List>[];

  @override
  Stream<Uint8List> get output => outputController.stream;
  @override
  Future<int> get exitCode => done.future;
  @override
  void write(Uint8List data) => writes.add(data);
  @override
  void resize(int rows, int columns) {}
  @override
  bool kill() {
    if (!done.isCompleted) done.complete(-15);
    return true;
  }
}

class _Platform implements PlatformServices {
  @override
  Future<void> setOverlayAccent(int accent) async {}
  final eventsController = StreamController<String>.broadcast();
  final installResult = Completer<bool>();
  final specs = <TerminalPtySpec>[];
  int installCalls = 0;
  bool installed = false;
  final ptys = <_Pty>[];

  @override
  Future<List<AppInfo>> listApps() async => const [];
  @override
  Future<Uint8List?> appIcon(String package, int sizePx) async => null;
  @override
  Future<bool> launchApp(String package) async => false;
  @override
  Future<bool> openDefaultApp(String role) async => false;
  @override
  Future<String?> defaultAppFor(String role) async => null;
  @override
  Future<List<Contact>> listContacts() async => const [];
  @override
  Future<List<CallEntry>> callLog({int limit = 100}) async => const [];
  @override
  Future<bool> placeCall(String number) async => false;
  @override
  Future<bool> openSms(String number) async => false;
  @override
  Future<bool> hasPermission(LauncherPermission p) async => true;
  @override
  Future<bool> requestPermission(LauncherPermission p) async => true;
  final openedFiles = <String>[];
  bool canOpen = true;
  @override
  Future<bool> openFile(String path) async {
    openedFiles.add(path);
    return canOpen;
  }

  @override
  Future<void> searchWeb(String query) async {}
  @override
  Future<void> openSystemSettings() async {}
  @override
  Future<String?> pickWallpaper() async => null;
  @override
  Future<void> setLockWallpaper(String pathOrContentUri) async {}
  @override
  Future<Uint8List?> lockScreenWallpaper(int maxWidth) async => null;
  @override
  Future<Uint8List?> systemWallpaper(int maxWidth) async => null;
  @override
  Future<SystemUsage?> systemUsage() async => null;
  @override
  Future<void> expandNotifications() async {}
  final openedUrls = <String>[];
  @override
  Future<bool> openUrl(String url) async {
    openedUrls.add(url);
    return canOpen;
  }

  @override
  Future<LockResult> lockScreen() async => LockResult.failed;
  @override
  Future<void> setShowSystemWallpaper(bool show) async {}
  @override
  Future<String> externalStorageRoot() async => '/tmp';
  @override
  Future<String?> sdCardRoot() async => null;
  String dir = '/data/data/example/files';
  @override
  Future<String> privateDir() async => dir;
  final sessionCounts = <int>[];
  @override
  Future<void> setTerminalSessions(int count) async => sessionCounts.add(count);
  final shellRequests = <String?>[];
  bool failShell = false;
  @override
  Future<AslCommand?> userlandShell(String? cwd) async {
    shellRequests.add(cwd);
    if (failShell) throw StateError('proot missing');
    return AslCommand(
      executable: '/app/lib/libproot.so',
      arguments: [
        '--rootfs=$dir/arch',
        '/usr/bin/env',
        '-i',
        if (cwd != null) 'TL_CWD=$cwd',
        '/usr/local/libexec/tl-login',
      ],
      environment: const {'PROOT_LOADER': '/app/lib/libproot-loader.so'},
      workingDirectory: '$dir/arch',
    );
  }

  @override
  Future<bool> bootstrapInstalled() async => installed;
  @override
  Future<void> installBootstrap(String url, String sha256) async {
    installCalls++;
    eventsController.add('bootstrap:download:40');
    final ok = await installResult.future;
    if (!ok) throw StateError('bad digest');
    installed = true;
    eventsController.add('bootstrap:setup');
    eventsController.add('bootstrap:done');
  }

  @override
  Future<bool> animationsDisabled() async => true;
  @override
  Future<void> setSnapchatBlocking(bool enabled) async {}
  @override
  Future<({String path, bool serviceRunning})?> recordSnapchatScreens(
    int seconds, {
    String app = 'snapchat',
  }) async => null;
  @override
  Future<void> setInstagramReelsBlocking(bool enabled) async {}
  @override
  Future<void> setAppReelsBlocking(String app, bool enabled) async {}
  @override
  Future<String> learnedScreensSummary() async => '';
  @override
  Future<void> forgetLearnedScreens(String app) async {}
  @override
  Future<bool> snapchatServiceRunning() async => false;
  @override
  Future<void> reloadSnapchatRules(String? overridePath) async {}
  @override
  Stream<MusicState?> get musicEvents => const Stream.empty();
  @override
  Future<MusicState?> currentMusicState() async => null;
  @override
  Future<bool> controlMusic(String action, {int? positionMs}) async => false;
  @override
  Stream<String> get events => eventsController.stream;
}

Future<void> _open(WidgetTester tester, _Platform platform) async {
  TerminalPty factory({
    required String home,
    required int rows,
    required int columns,
    required TerminalPtySpec spec,
  }) {
    platform.specs.add(spec);
    final pty = _Pty();
    platform.ptys.add(pty);
    return pty;
  }

  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.dark,
      home: TerminalShell(
        shell: FakeShell(),
        platform: platform,
        ptyFactory: factory,
        bootstrapAsset: () => bootstrapAssetForAbi(Abi.androidArm64),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.tap(find.text('+'));
  await tester.pump();
}

/// The file store's IO never finishes under a widget test's fake clock; this
/// keeps tabs in memory (the file itself is tested separately).
class _MemoryStore extends TerminalStore {
  _MemoryStore() : super('/unused');
  List<SavedTerminal> saved = const [];
  int saves = 0;
  @override
  Future<List<SavedTerminal>> load() async => saved;
  @override
  Future<void> save(List<SavedTerminal> tabs) async {
    saves++;
    saved = List.of(tabs);
  }
}

Future<void> _pumpShell(
  WidgetTester tester,
  _Platform platform,
  TerminalStore store,
) async {
  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.dark,
      home: TerminalShell(
        shell: FakeShell(),
        platform: platform,
        terminalStore: store,
        bootstrapAsset: () => bootstrapAssetForAbi(Abi.androidArm64),
        ptyFactory:
            ({
              required String home,
              required int rows,
              required int columns,
              required TerminalPtySpec spec,
            }) {
              platform.specs.add(spec);
              final pty = _Pty();
              platform.ptys.add(pty);
              return pty;
            },
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump();
  }
}

String _bufferText(WidgetTester tester) => tester
    .widget<TerminalView>(find.byType(TerminalView))
    .terminal
    .buffer
    .getText();

void main() {
  testWidgets('Home event selects the launcher tab from a terminal', (
    tester,
  ) async {
    final platform = _Platform()..installed = true;
    await _pumpShell(tester, platform, _MemoryStore());
    final tabs = find.byKey(const ValueKey('terminal-tabs'));
    await tester.tap(find.descendant(of: tabs, matching: find.text('+')).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(TerminalView), findsOneWidget);

    platform.eventsController.add('homePressed');
    await tester.pumpAndSettle();

    expect(find.byType(TerminalView), findsNothing);
    expect(find.bySemanticsLabel('terminal tab ~'), findsOneWidget);
  });

  testWidgets('open tabs are saved and come back after a restart', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('tl-restore');
    addTearDown(() => dir.deleteSync(recursive: true));
    final platform = _Platform()
      ..installed = true
      ..dir = dir.path;
    final store = _MemoryStore();
    await _pumpShell(tester, platform, store);
    final tabs = find.byKey(const ValueKey('terminal-tabs'));
    for (var i = 0; i < 2; i++) {
      await tester.tap(
        find.descendant(of: tabs, matching: find.text('+')).first,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(platform.sessionCounts.last, 2);
    // fish reports its folder; output arrives.
    final project = Directory('${dir.path}/project')..createSync();
    platform.ptys[0].outputController.add(
      Uint8List.fromList(
        utf8.encode(
          'make all\r\nbuild ok\r\n\x1b]7777;cwd;${project.path}\x07~/project \$ ',
        ),
      ),
    );
    await tester.pump();
    // Android pauses the app: everything is saved now, not 10 s later.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(store.saved, hasLength(2));
    expect(store.saved[0].cwd, project.path);
    expect(store.saved[0].scrollback, contains('build ok'));
    // The live prompt line isn't saved (a fresh one comes with the new shell).
    expect(store.saved[0].scrollback, isNot(contains('~/project \$')));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    // The app is killed (no tab closed) and started again.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    platform.specs.clear();
    platform.ptys.clear();
    platform.shellRequests.clear();
    await _pumpShell(tester, platform, store);
    // Both tabs are back, in the background: the launcher stays in front.
    expect(find.descendant(of: tabs, matching: find.text('2')), findsOneWidget);
    expect(find.byType(TerminalView), findsNothing);
    expect(platform.specs, hasLength(2));
    // The old folder goes to Arch's login script (as TL_CWD).
    expect(platform.shellRequests.first, project.path);
    expect(platform.specs[0].arguments, contains('TL_CWD=${project.path}'));
    expect(platform.sessionCounts.last, 2);
    // fish asks the terminal what it is (DA) as it starts and waits for the
    // answer; a background tab must still answer it.
    platform.ptys[0].outputController.add(
      Uint8List.fromList(utf8.encode('\x1b[c')),
    );
    await tester.pump();
    expect(
      utf8.decode([for (final w in platform.ptys[0].writes) ...w]),
      contains('\x1b[?'),
    );
    await tester.tap(find.descendant(of: tabs, matching: find.text('1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      _bufferText(tester),
      allOf(contains('build ok'), contains('restored after a restart')),
    );

    // Closing a tab forgets it.
    await tester.longPress(find.descendant(of: tabs, matching: find.text('2')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(store.saved, hasLength(1));
    expect(platform.sessionCounts.last, 1);
    for (final p in platform.ptys) {
      p.kill();
    }
  });

  testWidgets(
    'stress: 8 tabs flooded with output stay capped, responsive and saveable',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('tl-stress');
      addTearDown(() => dir.deleteSync(recursive: true));
      final platform = _Platform()
        ..installed = true
        ..dir = dir.path;
      final store = _MemoryStore();
      await _pumpShell(tester, platform, store);
      final tabs = find.byKey(const ValueKey('terminal-tabs'));
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
      }

      // Ask for 9: the tab row stops at 8.
      for (var i = 0; i < 9; i++) {
        final plus = find.descendant(of: tabs, matching: find.text('+'));
        await tester.tap(plus.first, warnIfMissed: false);
        await settle();
      }
      expect(platform.ptys, hasLength(8));
      expect(platform.sessionCounts.last, 8);

      // ~2.4 MB of coloured output per tab (30,000 lines), in 4 KB chunks, all
      // tabs at once, like 8 ssh sessions running builds.
      final line =
          '\x1b[32m[build]\x1b[0m compiling module_%05d.rs ... ok \x1b[2m(0.01s)\x1b[0m\r\n';
      final chunk = StringBuffer();
      final watch = Stopwatch()..start();
      var sent = 0;
      for (var n = 0; n < 30000; n++) {
        chunk.write(line.replaceFirst('%05d', n.toString().padLeft(5, '0')));
        if (chunk.length > 4096 || n == 29999) {
          final bytes = Uint8List.fromList(utf8.encode(chunk.toString()));
          for (final pty in platform.ptys) {
            pty.outputController.add(bytes);
          }
          sent += bytes.length * platform.ptys.length;
          chunk.clear();
          if (n % 2000 < 60) await tester.pump();
        }
      }
      await tester.pump();
      watch.stop();
      // ignore: avoid_print
      print(
        'stress: ${(sent / 1e6).toStringAsFixed(1)} MB through 8 tabs in ${watch.elapsedMilliseconds} ms',
      );

      // Each tab keeps at most 10,000 lines (plus the screen) and ends on the
      // last line written.
      await tester.tap(find.descendant(of: tabs, matching: find.text('8')));
      await settle();
      final terminal = tester
          .widget<TerminalView>(find.byType(TerminalView))
          .terminal;
      expect(
        terminal.buffer.height,
        lessThanOrEqualTo(10000 + terminal.viewHeight),
      );
      expect(terminal.buffer.getText(), contains('module_29999'));

      // Saving all 8 is bounded and quick.
      final saveWatch = Stopwatch()..start();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      saveWatch.stop();
      // ignore: avoid_print
      print(
        'stress: saving 8 full tabs took ${saveWatch.elapsedMilliseconds} ms',
      );
      expect(store.saved, hasLength(8));
      for (final t in store.saved) {
        expect(
          '\n'.allMatches(t.scrollback).length,
          lessThan(TerminalStore.maxLines),
        );
        expect(t.scrollback, contains('module_29998'));
      }
      expect(saveWatch.elapsedMilliseconds, lessThan(3000));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // Still responsive: switching tabs and closing all of them works, and the
      // keep-alive count goes back to 0.
      await tester.tap(find.descendant(of: tabs, matching: find.text('~')));
      await settle();
      for (var i = 8; i >= 1; i--) {
        await tester.longPress(
          find.descendant(of: tabs, matching: find.text('$i')),
        );
        await tester.pump(const Duration(milliseconds: 600));
      }
      expect(platform.sessionCounts.last, 0);
      expect(store.saved, isEmpty);
    },
  );

  testWidgets(
    'a restored tab hands its folder to Arch even if it is gone (tl-login falls back)',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('tl-restore');
      addTearDown(() => dir.deleteSync(recursive: true));
      final platform = _Platform()
        ..installed = true
        ..dir = dir.path;
      final store = _MemoryStore()
        ..saved = [
          const SavedTerminal(cwd: '/no/such/folder', scrollback: 'old line'),
        ];
      await _pumpShell(tester, platform, store);
      expect(platform.shellRequests.single, '/no/such/folder');
      expect(platform.specs.single.executable, '/app/lib/libproot.so');
      for (final p in platform.ptys) {
        p.kill();
      }
    },
  );

  testWidgets('without the userland nothing is restored (no second download)', (
    tester,
  ) async {
    final platform = _Platform();
    final store = _MemoryStore()
      ..saved = [const SavedTerminal(cwd: null, scrollback: 'x')];
    await _pumpShell(tester, platform, store);
    expect(platform.specs, isEmpty);
    expect(platform.installCalls, 0);
    // No tab at all (not a tab with no shell in it).
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('terminal-tabs')),
        matching: find.text('1'),
      ),
      findsNothing,
    );
  });

  testWidgets('first terminal shows progress and starts Arch after setup', (
    tester,
  ) async {
    final platform = _Platform();
    await _open(tester, platform);
    expect(platform.installCalls, 1);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(
      tester
          .widget<TerminalView>(find.byType(TerminalView))
          .terminal
          .buffer
          .getText(),
      contains('getting the terminal ready'),
    );
    platform.installResult.complete(true);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump();
    expect(platform.specs.single.executable, '/app/lib/libproot.so');
    expect(platform.specs.single.arguments.last, '/usr/local/libexec/tl-login');
  });

  testWidgets(
    'if Arch cannot start, the tab says why and still gives a shell',
    (tester) async {
      final platform = _Platform()
        ..installed = true
        ..failShell = true;
      final store = _MemoryStore();
      await _pumpShell(tester, platform, store);
      final tabs = find.byKey(const ValueKey('terminal-tabs'));
      await tester.tap(
        find.descendant(of: tabs, matching: find.text('+')).first,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      expect(platform.specs.single.executable, '/system/bin/sh');
      expect(
        _bufferText(tester),
        contains('the terminal could not start (Bad state: proot missing)'),
      );
      for (final p in platform.ptys) {
        p.kill();
      }
    },
  );

  testWidgets('setup failure prints retry guidance and falls back to sh', (
    tester,
  ) async {
    final platform = _Platform();
    await _open(tester, platform);
    platform.installResult.complete(false);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump();
    expect(platform.specs.single.executable, '/system/bin/sh');
    expect(
      tester
          .widget<TerminalView>(find.byType(TerminalView))
          .terminal
          .buffer
          .getText(),
      allOf(contains('bootstrap failed'), contains('type `setup`')),
    );
  });

  testWidgets('download and unpack progress each redraw one line in place', (
    tester,
  ) async {
    final platform = _Platform();
    await _open(tester, platform);
    for (final pct in [10, 35, 60, 99, 100]) {
      platform.eventsController.add('bootstrap:download:$pct');
      await tester.pump();
    }
    // Straight from one bar to the next (no message between them).
    for (final pct in [0, 50, 100]) {
      platform.eventsController.add('bootstrap:extract:$pct');
      await tester.pump();
    }
    platform.installResult.complete(true);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    final text = tester
        .widget<TerminalView>(find.byType(TerminalView))
        .terminal
        .buffer
        .getText();
    for (final label in [
      'downloading dependencies [',
      'unpacking dependencies   [',
    ]) {
      final bars = text.split('\n').where((l) => l.contains(label)).toList();
      expect(bars, hasLength(1), reason: text);
      expect(bars.single, contains('100%'));
    }
    expect(
      text,
      contains(kBootstrapSetupText(bootstrapAssetForAbi(Abi.androidArm64))),
    );
  });

  testWidgets(
    'a program printing OSC 7777;open opens links and files through the launcher',
    (tester) async {
      final platform = _Platform()..installed = true;
      await _open(tester, platform);
      await tester.pump();
      final pty = platform.ptys.single;
      pty.outputController.add(
        Uint8List.fromList(
          utf8.encode(
            '\x1b]7777;open;https://fishshell.com/docs/4.9/index.html\x07',
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(platform.openedUrls, [
        'https://fishshell.com/docs/4.9/index.html',
      ]);
      pty.outputController.add(
        Uint8List.fromList(
          utf8.encode(
            '\x1b]7777;open;/storage/emulated/0/Download/a;b.pdf\x07',
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(platform.openedFiles, ['/storage/emulated/0/Download/a;b.pdf']);
      // Nothing can open it: the terminal says so.
      platform.canOpen = false;
      pty.outputController.add(
        Uint8List.fromList(utf8.encode('\x1b]7777;open;/x/y.weird\x07')),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<TerminalView>(find.byType(TerminalView))
            .terminal
            .buffer
            .getText(),
        contains('nothing on this phone can open /x/y.weird'),
      );
      // Other private codes are ignored.
      pty.outputController.add(
        Uint8List.fromList(utf8.encode('\x1b]7778;open;https://x.y\x07')),
      );
      await tester.pump();
      expect(platform.openedUrls, hasLength(1));
    },
  );

  testWidgets(
    'the active tab shows the title a program sets (Claude Code topic)',
    (tester) async {
      final platform = _Platform()..installed = true;
      await _open(tester, platform);
      await tester.pump();
      // Let the switch from the launcher finish (one tab strip on screen).
      await tester.pump(const Duration(seconds: 1));
      final pty = platform.ptys.single;
      expect(find.byKey(const ValueKey('tab-title')), findsNothing);
      pty.outputController.add(
        Uint8List.fromList(utf8.encode('\x1b]0;\u2733 Fix tab titles\x07')),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tab-title'))).data,
        '1 Fix tab titles',
      );
      // The tab widens over several frames, not at once.
      final tab = find.ancestor(
        of: find.byKey(const ValueKey('tab-title')),
        matching: find.byType(AnimatedSize),
      );
      final start = tester.getSize(tab).width;
      await tester.pump(const Duration(milliseconds: 60));
      final mid = tester.getSize(tab).width;
      await tester.pump(const Duration(seconds: 1));
      final end = tester.getSize(tab).width;
      expect(mid, greaterThan(start));
      expect(end, greaterThan(mid));
      // A long title is cut to the tab's width.
      pty.outputController.add(
        Uint8List.fromList(
          utf8.encode('\x1b]2;${'very long topic ' * 10}\x07'),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester.getSize(find.byKey(const ValueKey('tab-title'))).width,
        lessThanOrEqualTo(180),
      );
      // On the home tab no terminal title is shown.
      await tester.tap(find.bySemanticsLabel('terminal tab ~').first);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(find.byKey(const ValueKey('tab-title')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 2));
    },
  );

  testWidgets('switching tabs fades the highlight across instead of jumping', (
    tester,
  ) async {
    final platform = _Platform()..installed = true;
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _open(tester, platform);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('+').hitTestable());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(platform.ptys, hasLength(2));
    Color fill(String label) {
      final box = find.descendant(
        of: find.bySemanticsLabel('terminal tab $label').hitTestable(),
        matching: find.byType(DecoratedBox),
      );
      return (tester.widget<DecoratedBox>(box.first).decoration
              as BoxDecoration)
          .color!;
    }

    final on = fill('2');
    final off = fill('1');
    expect(on, isNot(off));
    await tester.tap(find.bySemanticsLabel('terminal tab 1').hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    // Halfway: neither tab is fully on or off yet.
    expect(fill('1'), allOf(isNot(on), isNot(off)));
    expect(fill('2'), allOf(isNot(on), isNot(off)));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(fill('1'), on);
    expect(fill('2'), off);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
  });

  test('tab titles drop spinners and control characters', () {
    expect(tabTitle('\u2733 Topic'), 'Topic');
    expect(tabTitle('\u280b  claude'), 'claude');
    expect(tabTitle('~/src  fish'), '~/src fish');
    expect(tabTitle('\u2733 '), isNull);
    expect(tabTitle('a\x01b'), 'ab');
  });

  testWidgets('select text with handles: long press, drag the ends, copy', (
    tester,
  ) async {
    tester.view.gestureSettings = ui.GestureSettings(
      physicalTouchSlop: 8 * tester.view.devicePixelRatio,
    );
    addTearDown(() => tester.view.resetGestureSettings());
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData')
          copied = (call.arguments as Map)['text'] as String?;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final platform = _Platform()..installed = true;
    await _open(tester, platform);
    await tester.pump(const Duration(seconds: 1));
    platform.ptys.single.outputController.add(
      Uint8List.fromList(
        utf8.encode('hello world from fish\r\nsecond line here\r\n'),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final view = find.byType(TerminalView).hitTestable();
    final terminal = tester.widget<TerminalView>(view);
    final controller = terminal.controller!;
    String selected() => terminal.terminal.buffer
        .getText(controller.selection!.normalized)
        .trim();

    // Long press picks the word; handles and the bar appear.
    final origin = tester.getTopLeft(view);
    final g = await tester.startGesture(origin + const Offset(12, 8));
    await tester.pump(const Duration(milliseconds: 700));
    await g.up();
    await tester.pump();
    expect(selected(), 'hello');
    expect(find.byKey(const ValueKey('selection-start')), findsOneWidget);
    expect(find.byKey(const ValueKey('selection-bar')), findsOneWidget);

    // Dragging the end handle (sideways and down) grows the selection; the tab doesn't change.
    final end = tester.getCenter(find.byKey(const ValueKey('selection-end')));
    final cellW = tester.getSize(view).width / terminal.terminal.viewWidth;
    final drag = await tester.startGesture(end);
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(Offset(cellW * 1.1, 0));
      await tester.pump();
    }
    await drag.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(selected(), startsWith('hello world'));
    expect(find.byType(TerminalView).hitTestable(), findsOneWidget);
    final lineH = tester.getSize(view).height / terminal.terminal.viewHeight;
    final drag2 = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('selection-end'))),
    );
    await drag2.moveBy(Offset(0, lineH));
    await tester.pump();
    await drag2.moveBy(Offset(0, 2));
    await tester.pump();
    await drag2.up();
    await tester.pump();
    expect(selected(), contains('second'));

    // Copy puts it on the clipboard and clears the selection.
    await tester.tap(find.byKey(const ValueKey('selection-copy')));
    await tester.pump();
    expect(copied, contains('hello world'));
    expect(copied, contains('second'));
    expect(controller.selection, isNull);
    expect(find.byKey(const ValueKey('selection-bar')), findsNothing);

    // Select all, then a tap in the terminal clears it.
    final g2 = await tester.startGesture(origin + const Offset(12, 8));
    await tester.pump(const Duration(milliseconds: 700));
    await g2.up();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('selection-all')));
    await tester.pump();
    expect(selected(), allOf(contains('hello'), contains('second line here')));
    await tester.tapAt(origin + const Offset(200, 300));
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.selection, isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
  });

  testWidgets(
    "a long press selects the word under the finger, and doesn't pop the keyboard",
    (tester) async {
      tester.view.gestureSettings = ui.GestureSettings(
        physicalTouchSlop: 8 * tester.view.devicePixelRatio,
      );
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      // The phone keyboard, as Android shows it: it takes the bottom of the screen.
      var shows = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        (call) async {
          if (call.method == 'TextInput.show') {
            shows++;
            tester.view.viewInsets = FakeViewPadding(
              bottom: 300 * tester.view.devicePixelRatio,
            );
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.textInput,
          null,
        );
        tester.view.resetViewInsets();
      });
      final platform = _Platform()..installed = true;
      await _open(tester, platform);
      await tester.pump(const Duration(seconds: 1));
      // Reading with the keyboard down.
      tester.view.resetViewInsets();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(seconds: 1));
      final out = StringBuffer();
      for (var i = 0; i < 200; i++) {
        out.write('line$i alpha$i beta$i\r\n');
      }
      platform.ptys.single.outputController.add(
        Uint8List.fromList(utf8.encode(out.toString())),
      );
      await tester.pump(const Duration(seconds: 1));
      final view = find.byType(TerminalView).hitTestable();
      final v = tester.widget<TerminalView>(view);
      final rect = tester.getRect(view);
      final lineH = rect.height / v.terminal.viewHeight;
      final cellW = rect.width / v.terminal.viewWidth;
      final top = v.terminal.buffer.height - v.terminal.viewHeight;
      String selected() =>
          v.terminal.buffer.getText(v.controller!.selection!.normalized).trim();
      Offset cell(int col, int row) =>
          Offset(rect.left + cellW * (col + .5), rect.top + lineH * (row + .5));

      // Long press on "alphaN" in the 10th visible row, holding, then dragging up two rows.
      final rowText = v.terminal.buffer.lines[top + 10].toString();
      shows = 0;
      final g = await tester.startGesture(
        cell(rowText.indexOf('alpha') + 1, 10),
      );
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(shows, 0, reason: 'a long press must not open the keyboard');
      expect(selected(), rowText.split(' ')[1]);
      for (var i = 0; i < 8; i++) {
        await g.moveBy(Offset(0, -lineH / 4));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await g.up();
      await tester.pump(const Duration(milliseconds: 300));
      final grown = selected();
      expect(
        grown,
        contains(v.terminal.buffer.lines[top + 8].toString().split(' ')[1]),
      );
      expect(grown, endsWith(rowText.split(' ')[1]));

      // The start handle drags further up.
      final start = tester.getCenter(
        find.byKey(const ValueKey('selection-start')),
      );
      final h = await tester.startGesture(start);
      for (var i = 0; i < 6; i++) {
        await h.moveBy(Offset(0, -lineH / 2));
        await tester.pump();
      }
      await h.up();
      await tester.pump();
      expect(
        selected(),
        contains(v.terminal.buffer.lines[top + 5].toString().split(' ')[1]),
      );
      expect(shows, 0);

      // A plain tap still brings the keyboard up (and clears the selection first).
      await tester.tapAt(cell(5, 20));
      await tester.pump(const Duration(milliseconds: 300));
      expect(v.controller!.selection, isNull);
      // (A second tap within ~300 ms would be a double tap, which selects a word.)
      await tester.pump(const Duration(seconds: 1));
      await tester.tapAt(cell(5, 20));
      await tester.pump(const Duration(milliseconds: 300));
      expect(shows, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 2));
    },
  );
}
