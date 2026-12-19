// ignore_for_file: curly_braces_in_flow_control_structures

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/update_check.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/matcher.dart';
import 'package:terminal_launcher/engine/shell.dart';

class FakePlatform implements PlatformServices {
  @override
  Future<void> setOverlayAccent(int accent) async {}
  @override
  Future<void> setOverlayTheme(String theme) async {}
  FakePlatform({
    this.apps = const [],
    this.contacts = const [],
    this.entries = const [],
  });
  final List<AppInfo> apps;
  final List<Contact> contacts;
  final List<CallEntry> entries;
  final eventsController = StreamController<String>.broadcast();
  final musicEventsController = StreamController<MusicState?>.broadcast();
  final permissions = <LauncherPermission, bool>{
    for (final p in LauncherPermission.values) p: true,
  };
  final requestCounts = <LauncherPermission, int>{};
  final requestResults = <LauncherPermission, bool>{};
  String? called;
  String? sms;
  MusicState? musicState;
  final musicControls = <String>[];
  String? pickedWallpaper;
  final wallpaperChoices = <String>[];
  int wallpaperPicks = 0;
  final lockWallpaperPaths = <String>[];

  @override
  Future<List<AppInfo>> listApps() async => apps;
  @override
  Future<Uint8List?> appIcon(String package, int sizePx) async => null;
  @override
  Future<bool> launchApp(String package) async {
    called = package;
    launchedPackages.add(package);
    return true;
  }

  final List<String> launchedPackages = [];
  final uninstalled = <String>[];
  @override
  Future<bool> uninstallApp(String package) async {
    uninstalled.add(package);
    return true;
  }

  final openedRoles = <String>[];
  @override
  Future<bool> openDefaultApp(String role) async {
    openedRoles.add(role);
    return true;
  }

  @override
  Future<String?> defaultAppFor(String role) async => null;

  @override
  Future<List<Contact>> listContacts() async => contacts;
  @override
  Future<List<CallEntry>> callLog({int limit = 100}) async =>
      entries.take(limit).toList();
  @override
  Future<bool> placeCall(String number) async {
    called = number;
    return true;
  }

  @override
  Future<bool> openSms(String number) async {
    sms = number;
    return true;
  }

  @override
  Future<bool> hasPermission(LauncherPermission p) async =>
      permissions[p] ?? false;
  @override
  Future<bool> requestPermission(LauncherPermission p) async {
    requestCounts[p] = (requestCounts[p] ?? 0) + 1;
    final granted = requestResults[p] ?? true;
    permissions[p] = granted;
    return granted;
  }

  @override
  Future<bool> openFile(String path) async => true;
  @override
  Future<void> searchWeb(String query) async {}
  @override
  Future<void> openSystemSettings() async {}
  @override
  Future<String?> pickWallpaper() async {
    wallpaperPicks++;
    if (wallpaperChoices.isNotEmpty) return wallpaperChoices.removeAt(0);
    return pickedWallpaper;
  }

  @override
  Future<void> setLockWallpaper(String pathOrContentUri) async =>
      lockWallpaperPaths.add(pathOrContentUri);
  @override
  Future<Uint8List?> lockScreenWallpaper(int maxWidth) async => null;
  @override
  Future<Uint8List?> systemWallpaper(int maxWidth) async => null;
  @override
  Future<SystemUsage?> systemUsage() async => null;
  @override
  Future<bool> openUrl(String url) async => false;
  @override
  Future<void> expandNotifications() async {}
  @override
  Future<LockResult> lockScreen() async => LockResult.off;
  @override
  Future<void> setShowSystemWallpaper(bool show) async {}
  @override
  Future<String> externalStorageRoot() async => '/tmp';
  @override
  Future<String?> sdCardRoot() async => null;
  @override
  Future<String> privateDir() async => '/tmp';
  @override
  Future<void> setTerminalSessions(int count) async {}
  @override
  Future<AslCommand?> userlandShell(String? cwd) async => null;
  @override
  Future<bool> bootstrapInstalled() async => false;
  @override
  Future<void> installBootstrap(String url, String sha256) async {}
  @override
  Future<bool> animationsDisabled() async => false;
  @override
  Future<void> setSnapchatBlocking(bool enabled) async =>
      snapchatBlocking = enabled;
  ({String path, bool serviceRunning})? recording;
  int? recordSeconds;
  String? recordApp;
  bool? snapchatBlocking;
  @override
  Future<({String path, bool serviceRunning})?> recordSnapchatScreens(
    int seconds, {
    String app = 'snapchat',
  }) async {
    recordSeconds = seconds;
    recordApp = app;
    return recording;
  }

  bool? instagramBlocking;
  String summary = 'snapchat: nothing taught\ninstagram: nothing taught';
  final forgotten = <String>[];
  @override
  Future<void> setInstagramReelsBlocking(bool enabled) async =>
      instagramBlocking = enabled;
  final appReels = <String, bool>{};
  @override
  Future<void> setAppReelsBlocking(String app, bool enabled) async =>
      appReels[app] = enabled;
  @override
  Future<String> learnedScreensSummary() async => summary;
  @override
  Future<void> forgetLearnedScreens(String app) async => forgotten.add(app);
  @override
  Future<bool> snapchatServiceRunning() async => true;
  @override
  Future<void> reloadSnapchatRules(String? overridePath) async {}
  @override
  Stream<String> get events => eventsController.stream;
  @override
  Stream<MusicState?> get musicEvents => musicEventsController.stream;
  @override
  Future<MusicState?> currentMusicState() async => musicState;
  @override
  Future<bool> controlMusic(String action, {int? positionMs}) async {
    musicControls.add(positionMs == null ? action : '$action:$positionMs');
    return true;
  }
}

void main() {
  test('update: check, install and notes', () async {
    final dir = Directory.systemTemp.createTempSync('shell-update');
    addTearDown(() => dir.deleteSync(recursive: true));
    final up = _UpdatePlatform();
    final shell = Shell(
      platform: FakePlatform(),
      store: MemoryFileStore(),
      updates: UpdateChecker(
        platform: up,
        statePath: '${dir.path}/state.json',
      ),
    );
    await shell.init();
    var r = await shell.run('update');
    expect(r.lines.map((l) => l.text), [
      'current 1.10.50, latest 1.10.56',
      'update available: 1.10.56. run: update install',
    ]);
    r = await shell.run('update install');
    expect(r.lines.single.text, 'update: downloading 1.10.56...');
    expect(up.installs, 1);
    r = await shell.run('update notes');
    expect(r.lines.map((l) => l.text), ["what's new in 1.10.56", '- a', '- b']);
    expect((await shell.run('update nope')).lines.single.kind, LineKind.error);
    up.latest = null;
    expect(
      (await shell.run('update')).lines.single.text,
      "update: couldn't reach GitHub",
    );
    up.latest = {'current': '1.10.56', 'latest': '1.10.56'};
    expect((await shell.run('update')).lines.last.text, 'up to date');
    // Without self-update (another platform): says so.
    final plain = Shell(platform: FakePlatform(), store: MemoryFileStore());
    await plain.init();
    expect((await plain.run('update')).lines.single.kind, LineKind.error);
  });

  final apps = [
    const AppInfo(label: 'Brave Browser', package: 'brave'),
    const AppInfo(label: 'Calculator', package: 'calc'),
  ];
  final contacts = [
    const Contact(
      id: '1',
      name: 'أحمد',
      numbers: [PhoneNumber(number: '123', isDefault: true)],
    ),
    const Contact(
      id: '2',
      name: 'Alice Smith',
      numbers: [PhoneNumber(number: '456', isDefault: true)],
    ),
  ];

  test('apps with the same label are told apart and each can start', () async {
    final p = FakePlatform(
      apps: [
        const AppInfo(
          label: 'Authenticator',
          package: 'com.azure.authenticator',
        ),
        const AppInfo(
          label: 'Authenticator',
          package: 'com.google.android.apps.authenticator2',
        ),
      ],
      contacts: contacts,
    );
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    final titles = (await shell.run('apps')).pane!.rows
        .map((r) => r.title)
        .toList();
    expect(titles, ['Authenticator (azure)', 'Authenticator (google)']);
    p.launchedPackages.clear();
    expect(
      (await shell.run('start authenticator (google)')).lines.single.text,
      'launching Authenticator (google)...',
    );
    expect(
      (await shell.run('start google authenticator')).lines.single.text,
      'launching Authenticator (google)...',
    );
    expect(
      (await shell.run('start authenticator (azure)')).lines.single.text,
      'launching Authenticator (azure)...',
    );
    expect(p.launchedPackages, [
      'com.google.android.apps.authenticator2',
      'com.google.android.apps.authenticator2',
      'com.azure.authenticator',
    ]);
    // A tapped row launches its exact package.
    p.launchedPackages.clear();
    expect(
      (await shell.launchPackage('com.google.android.apps.authenticator2'))
          .lines
          .single
          .text,
      'launching Authenticator (google)...',
    );
    expect(p.launchedPackages, ['com.google.android.apps.authenticator2']);
    expect(
      (await shell.launchPackage('com.nope')).lines.single.kind,
      LineKind.error,
    );
    expect(
      shell.suggest('start auth').map((s) => s.display),
      containsAll(['Authenticator (azure)', 'Authenticator (google)']),
    );
  });

  test('multi-word app names and package-name matching', () async {
    final p = FakePlatform(
      apps: [
        ...apps,
        const AppInfo(
          label: 'Authenticator',
          package: 'com.google.android.apps.authenticator2',
        ),
        const AppInfo(
          label: 'Google',
          package: 'com.google.android.googlequicksearchbox',
        ),
      ],
      contacts: contacts,
    );
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    for (final typed in [
      'start google authenticator',
      'run authenticator',
      'start "google authenticator"',
      'run auth',
    ]) {
      p.launchedPackages.clear();
      final r = await shell.run(typed);
      expect(r.lines.single.text, 'launching Authenticator...', reason: typed);
      expect(p.launchedPackages, [
        'com.google.android.apps.authenticator2',
      ], reason: typed);
    }
    // Multi-word labels without quotes.
    expect(
      (await shell.run('start brave browser')).lines.single.text,
      'launching Brave Browser...',
    );
    expect(
      (await shell.run('hide google authenticator')).lines.single.text,
      'hidden Authenticator',
    );
    expect(
      (await shell.run('unhide google authenticator')).lines.single.text,
      'unhidden Authenticator',
    );
    expect(
      (await shell.run('start zzz qqq')).lines.single.text,
      'no app matches "zzz qqq"',
    );
  });

  test('reels: any letter case, block/allow (and enable/disable) words, clear replies', () async {
    final p = FakePlatform(apps: apps, contacts: contacts);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    shell.unblockGate = (_) async => true;
    expect(
      (await shell.run('reels Snapchat allow')).lines.single.text,
      'snapchat reels allowed',
    );
    expect(p.snapchatBlocking, isFalse);
    expect(
      (await shell.run('reels SNAPCHAT Block')).lines.single.text,
      'snapchat reels blocked',
    );
    expect(p.snapchatBlocking, isTrue);
    expect(shell.settings.reelsSnapchatBlocked, isTrue);
    // The old words still work, with their old meaning.
    await shell.run('reels snapchat enable');
    expect(shell.settings.reelsSnapchatBlocked, isFalse);
    await shell.run('reels Snapchat disable');
    expect(shell.settings.reelsSnapchatBlocked, isTrue);
    expect(
      (await shell.run('reels')).lines.single.text,
      contains('snapchat: blocked'),
    );
    expect(
      (await shell.run('reels snapchat maybe')).lines.single.kind,
      LineKind.error,
    );
  });

  test('the launcher font is sent to Android at start and on a change', () async {
    final p = _FontPlatform(apps: apps, contacts: contacts);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    expect(p.fonts, ['jetbrains']);
    await shell.updateSettings(shell.settings.copyWith(font: 'space'));
    expect(p.fonts, ['jetbrains', 'space']);
    // Unchanged font: not sent again.
    await shell.updateSettings(shell.settings.copyWith(theme: 'midnight'));
    expect(p.fonts, ['jetbrains', 'space']);
  });

  test('the Snapchat setting is sent to Android at every start', () async {
    final p = FakePlatform(apps: apps, contacts: contacts);
    final store = MemoryFileStore();
    final shell = Shell(platform: p, store: store);
    await shell.init();
    shell.unblockGate = (_) async => true;
    expect(p.snapchatBlocking, isTrue); // default: blocked
    await shell.run('reels snapchat allow');
    final p2 = FakePlatform(apps: apps, contacts: contacts)
      ..snapchatBlocking = true;
    await Shell(platform: p2, store: store).init();
    expect(p2.snapchatBlocking, isFalse);
  });

  test(
    'teach mode commands: rules, forget, instagram app, instagram setting sync',
    () async {
      final p = FakePlatform(apps: apps, contacts: contacts);
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      shell.unblockGate = (_) async => true;
      expect(p.instagramBlocking, isTrue);
      final rules = (await shell.run('reels Rules')).lines
          .map((l) => l.text)
          .join('\n');
      expect(
        rules,
        allOf(
          contains('instagram: nothing taught'),
          contains('Block this screen'),
        ),
      );
      expect(
        (await shell.run('reels forget ig')).lines.single.text,
        'instagram: everything taught is forgotten',
      );
      expect(
        (await shell.run('reels forget Snapchat')).lines.single.kind,
        LineKind.output,
      );
      expect(p.forgotten, ['instagram', 'snapchat']);
      expect(
        (await shell.run('reels forget TikTok')).lines.single.text,
        'tiktok: everything taught is forgotten',
      );
      expect(
        (await shell.run('reels forget whatsapp')).lines.single.kind,
        LineKind.error,
      );
      expect(
        (await shell.run('reels youtube block')).lines.single.text,
        contains('Block this screen'),
      );
      await shell.run('reels instagram allow');
      expect(p.instagramBlocking, isFalse);
    },
  );

  test('tiktok, youtube, facebook: block/allow, synced to Android, shown in status', () async {
    final p = FakePlatform(apps: apps, contacts: contacts);
    final store = MemoryFileStore();
    final shell = Shell(platform: p, store: store);
    await shell.init();
    shell.unblockGate = (_) async => true;
    expect(p.appReels, {'tiktok': true, 'youtube': true, 'facebook': true});
    expect(
      (await shell.run('reels YouTube allow')).lines.single.text,
      'youtube reels allowed',
    );
    expect(p.appReels['youtube'], isFalse);
    expect(shell.settings.reelsBlockedFor('youtube'), isFalse);
    expect(
      (await shell.run('reels tiktok block')).lines.single.text,
      contains('Block this screen'),
    );
    expect(
      (await shell.run('reels')).lines.single.text,
      allOf(contains('youtube: allowed'), contains('tiktok: blocked')),
    );
    // Remembered across a restart, and sent again at start.
    final p2 = FakePlatform(apps: apps, contacts: contacts);
    await Shell(platform: p2, store: store).init();
    expect(p2.appReels['youtube'], isFalse);
    await shell.run('reels all block');
    expect(shell.settings.reelsBlockedFor('youtube'), isTrue);
    expect(shell.settings.reelsInstagramBlocked, isTrue);
  });

  test('turning reels blocking off needs the puzzle gate, every way it can be asked', () async {
    final p = FakePlatform(apps: apps, contacts: contacts);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    // No gate (no UI): refused.
    var r = await shell.run('reels instagram allow');
    expect(r.lines.single.kind, LineKind.error);
    expect(r.lines.single.text, contains('puzzle'));
    expect(shell.settings.reelsInstagramBlocked, isTrue);
    expect(p.instagramBlocking, isTrue);

    final asked = <String>[];
    var solve = false;
    shell.unblockGate = (what) async {
      asked.add(what);
      return solve;
    };
    // Puzzle not solved: the command, the settings snapshot and forget are all refused.
    expect(
      (await shell.run('reels snapchat allow')).lines.single.kind,
      LineKind.error,
    );
    expect(shell.settings.reelsSnapchatBlocked, isTrue);
    expect(p.snapchatBlocking, isTrue);
    final snap = await shell.updateSettings(
      shell.settings.copyWith(reelsAllowedApps: {'youtube'}),
    );
    expect(snap.lines.single.kind, LineKind.error);
    expect(shell.settings.reelsBlockedFor('youtube'), isTrue);
    expect(
      (await shell.run('reels forget tiktok')).lines.single.kind,
      LineKind.error,
    );
    expect(p.forgotten, isEmpty);
    expect(asked, ['snapchat', 'youtube', 'tiktok (forget taught screens)']);

    // Blocking and unrelated settings never ask.
    asked.clear();
    await shell.run('reels all block');
    expect(
      (await shell.updateSettings(shell.settings.copyWith(dim: 40)))
          .lines
          .single
          .kind,
      LineKind.output,
    );
    expect(asked, isEmpty);

    // Solved: goes through, and `all` asks once naming every app.
    solve = true;
    expect(
      (await shell.run('reels all allow')).lines.single.kind,
      LineKind.output,
    );
    expect(asked, ['instagram, snapchat, tiktok, youtube, facebook']);
    expect(shell.settings.reelsBlockedFor('facebook'), isFalse);
    // Already allowed: forgetting doesn't ask.
    asked.clear();
    await shell.run('reels forget youtube');
    expect(asked, isEmpty);
    expect(p.forgotten, ['youtube']);

    // A gate that throws counts as not solved.
    await shell.run('reels instagram block');
    shell.unblockGate = (_) async => throw StateError('closed');
    expect(
      (await shell.run('reels instagram allow')).lines.single.kind,
      LineKind.error,
    );
    expect(shell.settings.reelsInstagramBlocked, isTrue);
  });

  test(
    'reels snapchat record says where the file goes and what to do',
    () async {
      final p = FakePlatform(apps: apps, contacts: contacts);
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      expect(
        (await shell.run('reels snapchat record')).lines.single.kind,
        LineKind.error,
      );
      p.recording = (
        path: '/storage/emulated/0/Download/snapchat-screens.txt',
        serviceRunning: true,
      );
      final ok = await shell.run('reels snapchat record');
      final text = ok.lines.map((l) => l.text).join('\n');
      expect(p.recordSeconds, 30);
      expect(text, contains('open Snapchat now'));
      expect(
        text,
        contains('/storage/emulated/0/Download/snapchat-screens.txt'),
      );
      expect(text, isNot(contains('accessibility service is off')));
      p.recording = (path: '/x', serviceRunning: false);
      final off = await shell.run('reels snapchat record');
      expect(
        off.lines.map((l) => l.text).join('\n'),
        contains('accessibility service is off'),
      );
      p.recording = (
        path: '/storage/emulated/0/Download/instagram-screens.txt',
        serviceRunning: true,
      );
      final ig = await shell.run('reels Instagram record');
      expect(p.recordApp, 'instagram');
      expect(
        ig.lines.map((l) => l.text).join('\n'),
        allOf(
          contains('Instagram is opening'),
          contains('instagram-screens.txt'),
        ),
      );
    },
  );

  test('instagram is an ordinary app: listed, and opened by start/run like the rest', () async {
    final p = FakePlatform(
      apps: [
        ...apps,
        const AppInfo(label: 'Instagram', package: 'com.instagram.android'),
      ],
      contacts: contacts,
    );
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    // A bare name never launches anything (as for every app).
    expect((await shell.run('instagram')).lines.single.kind, LineKind.error);
    expect(p.launchedPackages, isNot(contains('com.instagram.android')));
    for (final typed in ['start instagram', 'run insta']) {
      await shell.run(typed);
      expect(p.launchedPackages.last, 'com.instagram.android', reason: typed);
    }
    final pane = (await shell.run('apps')).pane!;
    expect(pane.rows.map((r) => r.title), contains('Instagram'));
    expect(shell.suggest('start ins').first.display, 'Instagram');
  });

  test(
    'an empty prompt suggests nothing; typing brings suggestions back',
    () async {
      final shell = Shell(
        platform: FakePlatform(apps: apps),
        store: MemoryFileStore(),
      );
      await shell.init();
      expect(shell.suggest(''), isEmpty);
      expect(shell.suggest('   '), isEmpty);
      expect(shell.suggest('st'), isNotEmpty);
      // Instagram is listed once, as an ordinary app (no built-in extra).
      expect(
        shell.suggest('start ').map((x) => x.display),
        isNot(contains('Instagram')),
      );
    },
  );

  test(
    'quick apps: camera and assistant by default, set to any app, reset',
    () async {
      final store = MemoryFileStore();
      final shell = Shell(
        platform: FakePlatform(apps: apps),
        store: store,
      );
      await shell.init();
      expect(shell.settings.quickApps, ['@camera', '@assistant']);
      expect(
        (await shell.run('quick 2 calc')).lines.single.text,
        'quick 2: Calculator',
      );
      expect(shell.settings.quickApps, ['@camera', 'calc']);
      await shell.run('quick 1 assistant');
      expect(shell.settings.quickApps, ['@assistant', 'calc']);
      final listed = (await shell.run('quick')).lines
          .map((l) => l.text)
          .toList();
      expect(listed, ['1  assistant', '2  Calculator']);
      expect(
        (await shell.run('quick 3 calc')).lines.single.kind,
        LineKind.error,
      );
      expect(
        (await shell.run('quick 1 nothinglikethis')).lines.single.kind,
        LineKind.error,
      );
      // Survives a restart.
      final again = Shell(
        platform: FakePlatform(apps: apps),
        store: store,
      );
      await again.init();
      expect(again.settings.quickApps, ['@assistant', 'calc']);
      await again.run('quick reset');
      expect(again.settings.quickApps, ['@camera', '@assistant']);
      expect(
        again.suggest('quick 1 ca').map((x) => x.display),
        containsAll(['camera', 'Calculator']),
      );
    },
  );

  test('quotes, aliases, bare apps, and command failures', () async {
    final p = FakePlatform(apps: apps, contacts: contacts);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    expect(
      (await shell.run('start "Brave Browser"')).lines.single.text,
      'launching Brave Browser...',
    );
    expect(
      (await shell.run('alias b = start brave')).lines.single.text,
      contains('defined'),
    );
    expect((await shell.run('b')).lines.single.text, contains('launching'));
    // A bare app name never launches (owner's rule); it hints at start instead.
    final bare = await shell.run('brave');
    expect(bare.lines.single.kind, LineKind.error);
    expect(
      bare.lines.single.text,
      'command not found: brave. try: start brave',
    );
    expect(
      (await shell.run('not-a-command')).lines.single.text,
      contains('command not found'),
    );
  });

  test(
    'requests a missing command permission, then continues when granted',
    () async {
      final p = FakePlatform();
      p.permissions[LauncherPermission.phone] = false;
      p.requestResults[LauncherPermission.phone] = true;
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();

      final result = await shell.run('call 55512');
      expect(result.lines.single.text, 'calling 55512...');
      expect(p.called, '55512');
      expect(p.requestCounts[LauncherPermission.phone], 1);
    },
  );

  test(
    'prints one line and does not run when a requested permission is denied',
    () async {
      final p = FakePlatform();
      p.permissions[LauncherPermission.callLog] = false;
      p.requestResults[LauncherPermission.callLog] = false;
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();

      final result = await shell.run('callhistory');
      expect(result.lines.map((line) => line.text).toList(), [
        'callhistory: needs call log permission. run: permissions',
      ]);
      expect(p.requestCounts[LauncherPermission.callLog], 1);
    },
  );

  test('requests all-files access before the first file command', () async {
    final p = FakePlatform();
    p.permissions[LauncherPermission.files] = false;
    p.requestResults[LauncherPermission.files] = true;
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();

    final result = await shell.run('ls');
    expect(result.pane?.kind, PaneKind.files);
    expect(p.requestCounts[LauncherPermission.files], 1);
  });

  test('theme switches between the design themes and refuses others', () async {
    final shell = Shell(
      platform: FakePlatform(apps: apps),
      store: MemoryFileStore(),
    );
    await shell.init();
    expect(shell.settings.theme, 'cocoa');
    expect(
      (await shell.run('theme midnight')).lines.single.text,
      'theme: midnight',
    );
    expect(shell.settings.theme, 'midnight');
    final bad = await shell.run('theme neon');
    expect(bad.lines.single.kind, LineKind.error);
    expect(shell.settings.theme, 'midnight');
    final restored = Settings.fromJson(shell.settings.toJson());
    expect(restored.theme, 'midnight');
    expect(Settings.fromJson({'theme': 'neon'}).theme, 'cocoa');
  });

  test('home add pins apps in the first free cell, home rm unpins', () async {
    final shell = Shell(
      platform: FakePlatform(apps: apps),
      store: MemoryFileStore(),
    );
    await shell.init();
    await shell.run('home add brave');
    await shell.run('home add calc');
    expect(shell.settings.homeApps, [
      '0,0:brave=brave browser',
      '1,0:calc=calculator',
    ]);
    expect(
      (await shell.run('home add brave')).lines.single.text,
      contains('already pinned'),
    );
    await shell.run('home rm brave browser');
    expect(shell.settings.homeApps, ['1,0:calc=calculator']);
    // The freed cell is used again.
    await shell.run('home add brave');
    expect(shell.settings.homeApps.last, '0,0:brave=brave browser');
    expect(
      (await shell.run('home rm nothing')).lines.single.kind,
      LineKind.error,
    );
    expect(parseHomeApp('9,0:x=y'), isNull, reason: 'column past the grid');
    expect(
      Settings.fromJson({
        'homeApps': ['0,0:a=b', 'junk'],
      }).homeApps,
      ['0,0:a=b'],
    );
  });

  test('all non-file command rows have success and invalid cases', () async {
    final p = FakePlatform(apps: apps, contacts: contacts);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    final good = <String>[
      'help',
      'clear',
      'apps',
      'start brave',
      'hide brave',
      'unhide brave',
      'call 123',
      'sms Alice',
      'callhistory',
      'reels rules',
      'reels status',
      'permissions',
      'accent green',
      'theme graphite',
      'home add brave',
      'home list',
      'bg black',
      'font plex',
      'glitch off',
      'banner TEST',
      'clock 12h',
      'alias x = pwd',
      'unalias x',
      'search cats',
      'settings',
      'export settings',
    ];
    for (final command in good)
      expect(
        (await shell.run(command)).lines.where((x) => x.kind == LineKind.error),
        isEmpty,
        reason: command,
      );
    final bad = <String>[
      'start',
      'hide',
      'call',
      'sms',
      'accent nope',
      'bg nope',
      'font nope',
      'theme nope',
      'home nope',
      'glitch nope',
      'banner too-long!',
      'clock nope',
      'alias',
      'unalias missing',
      'search',
      'reels nope nope',
      'export nope',
      'import',
    ];
    for (final command in bad)
      expect(
        (await shell.run(command)).lines.any((x) => x.kind == LineKind.error),
        isTrue,
        reason: command,
      );
  });

  test(
    'Arabic matching normalises alef forms, diacritics, tatweel, and variants',
    () {
      expect(normaliseArabic('إِبْرَاهِيمـ'), 'ابراهيم');
      expect(matchRank('احمد', 'أحمد'), lessThan(999));
      expect(matchRank('ه', 'ة'), lessThan(999));
      expect(matchRank('ي', 'ى'), lessThan(999));
    },
  );

  test('suggest remains fast with 300 apps and 2000 contacts', () async {
    final p = FakePlatform(
      apps: [
        for (var i = 0; i < 300; i++)
          AppInfo(label: 'Application $i', package: 'app$i'),
      ],
      contacts: [
        for (var i = 0; i < 2000; i++)
          Contact(id: '$i', name: 'Contact $i', numbers: const []),
      ],
    );
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    // One untimed call: the test VM compiles the code on first use, which a
    // release (AOT) build on the phone never does.
    shell.suggest('start x');
    // Every keystroke of typing a call must answer within the 30 ms budget.
    for (final typed in [
      'call c',
      'call co',
      'call con',
      'call cont',
      'call contact 1',
      'call contact 19',
    ]) {
      final watch = Stopwatch()..start();
      final result = shell.suggest(typed);
      watch.stop();
      expect(result, isNotEmpty, reason: typed);
      expect(watch.elapsedMilliseconds, lessThan(30), reason: typed);
    }
  });

  test(
    'run is a start alias, help lists aliases, and app completion accepts',
    () async {
      final p = FakePlatform(apps: apps, contacts: contacts);
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      final result = await shell.run('run brave');
      expect(result.lines.single.text, 'launching Brave Browser...');
      expect((await shell.run('help')).lines.single.text, contains('run'));
      final suggestions = shell.suggest('brv');
      expect(suggestions.first.display, 'start Brave Browser');
      expect(suggestions.first.replacement, 'start Brave Browser ');
      expect(
        shell.suggest('run ').map((s) => s.display),
        contains('Brave Browser'),
      );
    },
  );

  test(
    'music prints a track, controls playback, and completes commands',
    () async {
      final p = FakePlatform();
      p.musicState = const MusicState(
        package: 'com.player',
        appLabel: 'Player',
        title: 'Song',
        artist: 'Artist',
        durationMs: 180000,
        positionMs: 1000,
        positionUpdateTime: 0,
        speed: 1,
        playing: true,
        canSeek: true,
        canNext: true,
        canPrev: true,
      );
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();

      expect(
        (await shell.run('music')).lines.single.text,
        'Song — Artist  Player',
      );
      for (final action in ['play', 'pause', 'toggle', 'next', 'prev']) {
        expect(
          (await shell.run('music $action')).lines.single.kind,
          LineKind.output,
        );
      }
      expect(p.musicControls, ['play', 'pause', 'toggle', 'next', 'prev']);
      expect(
        shell.suggest('music ').map((s) => s.display),
        containsAll(['play', 'pause', 'toggle', 'next']),
      );
      expect(
        (await shell.run('help music')).lines.single.text,
        contains('music'),
      );
    },
  );

  test(
    'music explains notification access and permissions music opens it',
    () async {
      final p = FakePlatform();
      p.permissions[LauncherPermission.music] = false;
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();

      expect(
        (await shell.run('music')).lines.single.text,
        'music: needs notification access. run: permissions music',
      );
      await shell.run('permissions music');
      expect(p.requestCounts[LauncherPermission.music], 1);
      await shell.run('permissions gallery');
      expect(p.requestCounts[LauncherPermission.gallery], 1);
      expect(
        shell.suggest('permissions m').map((s) => s.display),
        contains('music'),
      );
      expect(
        shell.suggest('permissions g').map((s) => s.display),
        contains('gallery'),
      );
    },
  );

  test(
    'completion stages, file last word, and hidden apps stay hidden',
    () async {
      final p = FakePlatform(apps: apps, contacts: contacts);
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      expect(
        shell.suggest('reels ').map((s) => s.display),
        contains('instagram'),
      );
      expect(
        shell.suggest('reels instagram ').map((s) => s.display),
        contains('block'),
      );
      expect(
        (await shell.run('hide brave')).lines.single.text,
        'hidden Brave Browser',
      );
      expect(
        shell.suggest('br').map((s) => s.display),
        isNot(contains('Brave Browser')),
      );
    },
  );

  test(
    'call choices, missed history, and duration formatting match the spec',
    () async {
      final entries = [
        CallEntry(
          number: '123',
          name: 'أحمد',
          type: CallType.missed,
          time: DateTime(2026),
          duration: Duration.zero,
        ),
        CallEntry(
          number: '456',
          name: 'Alice Smith',
          type: CallType.incoming,
          time: DateTime(2026),
          duration: const Duration(hours: 1, minutes: 2, seconds: 3),
        ),
      ];
      final p = FakePlatform(
        apps: apps,
        contacts: [
          const Contact(
            id: '1',
            name: 'Ali',
            numbers: [PhoneNumber(number: '1')],
          ),
          const Contact(
            id: '2',
            name: 'Alice',
            numbers: [PhoneNumber(number: '2')],
          ),
        ],
        entries: entries,
      );
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      expect(
        (await shell.run('call ali')).lines.map((x) => x.text),
        contains('1. Ali'),
      );
      expect(shell.awaitingAnswer, isTrue);
      expect((await shell.run('2')).lines.single.text, 'calling Alice...');
      final missed = await shell.run('callhistory missed');
      expect(missed.lines.single.text, '1 recent calls');
      final all = await shell.run('calls');
      expect(all.pane!.rows.last.trailing, '1:02:03');
    },
  );

  group('uninstall', () {
    const appsToRemove = [
      AppInfo(
        label: 'Calculator',
        package: 'com.example.calculator',
        activity: 'a',
      ),
      AppInfo(
        label: 'Calendar',
        package: 'com.example.calendar',
        activity: 'a',
      ),
      AppInfo(
        label: 'Authenticator',
        package: 'com.google.android.apps.authenticator2',
        activity: 'a',
      ),
      AppInfo(
        label: 'Terminal Launcher',
        package: Shell.selfPackage,
        activity: 'a',
      ),
      AppInfo(
        label: 'Termius',
        package: 'com.server.auditor.ssh.client',
        activity: 'a',
      ),
    ];
    Future<(Shell, FakePlatform)> make() async {
      final p = FakePlatform(apps: appsToRemove);
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      return (shell, p);
    }

    test('one match: asks Android, matched loosely like start', () async {
      final (shell, p) = await make();
      final r = await shell.run('uninstall calcu');
      expect(r.lines.single.text, 'asking Android to uninstall Calculator');
      expect(r.lines.single.kind, isNot(LineKind.error));
      expect(p.uninstalled, ['com.example.calculator']);
      // Words of the package name, as `start google authenticator` finds it.
      await shell.run('uninstall google authenticator');
      expect(p.uninstalled.last, 'com.google.android.apps.authenticator2');
      // The exact package id.
      await shell.run('uninstall com.example.calendar');
      expect(p.uninstalled.last, 'com.example.calendar');
      expect(p.launchedPackages, isEmpty);
    });

    test('several matches: a numbered choice, then the one picked', () async {
      final (shell, p) = await make();
      final r = await shell.run('uninstall cal');
      final text = r.lines.map((l) => l.text).toList();
      expect(text.first, contains('which one'));
      expect(text, contains('1. Calculator  (com.example.calculator)'));
      expect(text, contains('2. Calendar  (com.example.calendar)'));
      expect(p.uninstalled, isEmpty);
      expect(shell.awaitingAnswer, isTrue);
      expect(
        (await shell.run('2')).lines.single.text,
        'asking Android to uninstall Calendar',
      );
      expect(p.uninstalled, ['com.example.calendar']);
      // A wrong answer removes nothing.
      await shell.run('uninstall cal');
      expect((await shell.run('9')).lines.single.text, 'invalid choice');
      expect(p.uninstalled, ['com.example.calendar']);
    });

    test('never the launcher itself', () async {
      final (shell, p) = await make();
      for (final line in [
        'uninstall terminal launcher',
        'uninstall ${Shell.selfPackage}',
      ]) {
        final r = await shell.run(line);
        expect(r.lines.single.kind, LineKind.error, reason: line);
        expect(r.lines.single.text, contains('refusing'), reason: line);
      }
      // The launcher leaves itself out of the app list: still refused by name.
      final real = Shell(
        platform: FakePlatform(
          apps: appsToRemove.where((x) => x.package != Shell.selfPackage).toList(),
        ),
        store: MemoryFileStore(),
      );
      await real.init();
      for (final line in ['uninstall terminal', 'uninstall terminal launcher']) {
        final r = await real.run(line);
        expect(r.lines.single.text, contains('refusing'), reason: line);
      }
      // "term" matches the launcher and Termius: only Termius is offered.
      final r = await shell.run('uninstall term');
      final text = r.lines.map((l) => l.text).toList();
      expect(text.join('\n'), isNot(contains('Terminal Launcher')));
      expect(text, contains('1. Termius  (com.server.auditor.ssh.client)'));
      await shell.run('1');
      expect(p.uninstalled, ['com.server.auditor.ssh.client']);
    });

    test('usage, no match, help and completion', () async {
      final (shell, p) = await make();
      expect(
        (await shell.run('uninstall')).lines.single.text,
        startsWith('usage: uninstall'),
      );
      expect(
        (await shell.run('uninstall zzzq')).lines.single.text,
        'no app matches "zzzq"',
      );
      expect(p.uninstalled, isEmpty);
      expect(
        (await shell.run('help uninstall')).lines.single.text,
        startsWith('uninstall <app>'),
      );
      expect(
        shell.suggest('unins').map((s) => s.replacement),
        contains('uninstall '),
      );
      final apps = shell.suggest('uninstall cal').map((s) => s.display);
      expect(apps, containsAll(['Calculator', 'Calendar']));
      expect(
        shell.suggest('uninstall term').map((s) => s.display),
        isNot(contains('Terminal Launcher')),
      );
    });
  });

  test('history keeps a line without the spaces around it', () async {
    final shell = Shell(
      platform: FakePlatform(apps: apps, contacts: contacts),
      store: MemoryFileStore(),
    );
    await shell.init();
    await shell.run('  unknown spaced  ');
    expect(shell.history.last, 'unknown spaced');
  });

  test('history is capped and survives restart with newest entries', () async {
    final store = MemoryFileStore();
    final p = FakePlatform(apps: apps, contacts: contacts);
    final shell = Shell(platform: p, store: store);
    await shell.init();
    for (var i = 0; i < 205; i++) {
      await shell.run('unknown$i');
    }
    expect(shell.history, hasLength(200));
    final restored = Shell(platform: p, store: store);
    await restored.init();
    expect(restored.history.first, 'unknown5');
    expect(restored.history.last, 'unknown204');
  });

  test(
    'accent uses the WCAG 4.5:1 contrast guard and run never throws',
    () async {
      final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
      await shell.init();
      expect(
        (await shell.run('accent #777777')).lines.single.kind,
        LineKind.output,
      );
      expect(
        (await shell.run('accent #666666')).lines.single.text,
        'accent: too dark to read',
      );
      expect(
        (await shell.run('banner')).lines.single.text,
        'usage: banner <text>',
      );
    },
  );

  test(
    'updateSettings validates, persists, and broadcasts one snapshot',
    () async {
      final store = MemoryFileStore();
      final shell = Shell(platform: FakePlatform(), store: store);
      await shell.init();
      shell.unblockGate = (_) async => true;
      var changes = 0;
      final subscription = shell.changes.listen((_) => changes++);

      final result = await shell.updateSettings(
        shell.settings.copyWith(
          accent: 0xFF7FB7FF,
          dim: 72,
          font: 'plex',
          banner: 'READY2',
          clock24: false,
          weekStart: WeekStart.sunday,
          bracket: '<>',
          reelsInstagramBlocked: false,
          colourIcons: true,
        ),
      );
      expect(result.lines.single.kind, LineKind.output);
      await Future<void>.delayed(Duration.zero);
      expect(shell.settings.dim, 72);
      expect(shell.settings.weekStart, WeekStart.sunday);
      expect(shell.settings.bracket, '<>');
      expect(changes, 1);

      final invalid = await shell.updateSettings(
        shell.settings.copyWith(banner: 'TOO-LONG9'),
      );
      expect(invalid.lines.single.kind, LineKind.error);
      expect(shell.settings.banner, 'READY2');

      final restored = Shell(platform: FakePlatform(), store: store);
      await restored.init();
      expect(restored.settings.font, 'plex');
      expect(restored.settings.clock24, isFalse);
      expect(restored.settings.colourIcons, isTrue);
      await subscription.cancel();
    },
  );

  test(
    'homeCalendar persists across Settings serialization and Shell restarts',
    () async {
      expect(const Settings().homeCalendar, isFalse);
      expect(
        Settings.fromJson(const {'homeCalendar': 'bad'}).homeCalendar,
        isFalse,
      );
      expect(
        Settings.fromJson(const Settings(homeCalendar: true).toJson())
            .homeCalendar,
        isTrue,
      );

      final store = MemoryFileStore();
      final shell = Shell(platform: FakePlatform(), store: store);
      await shell.init();
      expect(shell.settings.homeCalendar, isFalse);

      await shell.updateSettings(shell.settings.copyWith(homeCalendar: true));
      final restarted = Shell(platform: FakePlatform(), store: store);
      await restarted.init();
      expect(restarted.settings.homeCalendar, isTrue);

      await restarted.updateSettings(
        restarted.settings.copyWith(homeCalendar: false),
      );
      final restartedAgain = Shell(platform: FakePlatform(), store: store);
      await restartedAgain.init();
      expect(restartedAgain.settings.homeCalendar, isFalse);
    },
  );

  test(
    'showAppLabels defaults on, round-trips JSON, and survives Shell restarts',
    () async {
      expect(const Settings().showAppLabels, isTrue);
      // Settings saved before the option existed keep their labels.
      final legacy = const Settings().toJson()..remove('showAppLabels');
      expect(Settings.fromJson(legacy).showAppLabels, isTrue);
      expect(
        Settings.fromJson(const {'showAppLabels': 'bad'}).showAppLabels,
        isTrue,
      );
      expect(
        Settings.fromJson(const Settings(showAppLabels: false).toJson())
            .showAppLabels,
        isFalse,
      );
      expect(
        const Settings().copyWith(showAppLabels: false).showAppLabels,
        isFalse,
      );

      final store = MemoryFileStore();
      final shell = Shell(platform: FakePlatform(), store: store);
      await shell.init();
      expect(shell.settings.showAppLabels, isTrue);

      await shell.updateSettings(shell.settings.copyWith(showAppLabels: false));
      final restarted = Shell(platform: FakePlatform(), store: store);
      await restarted.init();
      expect(restarted.settings.showAppLabels, isFalse);

      await restarted.updateSettings(
        restarted.settings.copyWith(showAppLabels: true),
      );
      final restartedAgain = Shell(platform: FakePlatform(), store: store);
      await restartedAgain.init();
      expect(restartedAgain.settings.showAppLabels, isTrue);
    },
  );

  test('background command uses black and picker wallpaper paths', () async {
    final platform = FakePlatform()..pickedWallpaper = '/private/wall.png';
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();

    await shell.run('bg black');
    expect(shell.settings.bgMode, BgMode.black);
    await shell.run('bg pick');
    expect(platform.wallpaperPicks, 1);
    expect(shell.settings.bgMode, BgMode.image);
    expect(shell.settings.bgImagePath, '/private/wall.png');
  });

  test(
    'wallpaper commands wrap, list, persist, migrate, and remove files',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'wallpaper_engine_test_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final first = File('${dir.path}/one.jpg')..writeAsStringSync('one');
      final second = File('${dir.path}/two.jpg')..writeAsStringSync('two');
      final third = File('${dir.path}/three.jpg')..writeAsStringSync('three');
      final store = MemoryFileStore();
      final platform = FakePlatform()..wallpaperChoices.add(third.path);
      final shell = Shell(platform: platform, store: store);
      await shell.init();

      await shell.updateSettings(
        Settings(
          bgMode: BgMode.image,
          wallpapers: [first.path, second.path],
          wallpaperIndex: 0,
        ),
      );
      await shell.run('bg prev');
      expect(shell.settings.wallpaperIndex, 1);
      await shell.run('bg next');
      expect(shell.settings.wallpaperIndex, 0);
      final listing = await shell.run('bg list');
      expect(listing.lines.single.text, contains('1* ${first.path}'));
      await shell.run('bg add');
      expect(shell.settings.wallpapers, [first.path, second.path, third.path]);
      expect(shell.settings.wallpaperIndex, 2);

      await shell.run('bg remove 3');
      expect(await third.exists(), isFalse);
      expect(shell.settings.wallpaperIndex, 0);
      await shell.run('bg remove 1');
      expect(await first.exists(), isFalse);
      expect(shell.settings.wallpapers, [second.path]);
      expect(shell.settings.wallpaperIndex, 0);
      await shell.run('bg remove 1');
      expect(await second.exists(), isFalse);
      expect(shell.settings.wallpapers, isEmpty);
      expect(shell.settings.bgMode, BgMode.black);

      final restored = Shell(platform: FakePlatform(), store: store);
      await restored.init();
      expect(restored.settings.wallpapers, isEmpty);

      final oldStore = MemoryFileStore()
        ..files['settings.json'] = jsonEncode(
          const Settings(
            bgMode: BgMode.image,
            bgImagePath: '/private/old.jpg',
          ).toJson(),
        );
      final migrated = Shell(platform: FakePlatform(), store: oldStore);
      await migrated.init();
      expect(migrated.settings.wallpapers, ['/private/old.jpg']);
      expect(migrated.settings.wallpaperIndex, 0);
    },
  );

  group('home bar: numbers and the agent', () {
    test('a number typed on its own is called', () async {
      final p = FakePlatform(contacts: contacts);
      final shell = Shell(platform: p, store: MemoryFileStore());
      await shell.init();
      final result = await shell.run('+1 555-0100');
      expect(result.lines.single.text, 'calling +1 555-0100...');
      expect(p.called, '+1 555-0100');
      expect(result.agent, isNull);
      // Too short to be a number: not a call.
      p.called = null;
      final short = await shell.run('42');
      expect(p.called, isNull);
      expect(short.agent?.kind, AgentRequestKind.prompt);
    });

    test(
      'digits after call suggest the contacts whose number has them',
      () async {
        final shell = Shell(
          platform: FakePlatform(
            contacts: [
              const Contact(
                id: '1',
                name: 'Ali',
                numbers: [PhoneNumber(number: '+1 555 0100')],
              ),
              const Contact(
                id: '2',
                name: 'Bob',
                numbers: [PhoneNumber(number: '999 0000')],
              ),
            ],
          ),
          store: MemoryFileStore(),
        );
        await shell.init();
        final s = shell.suggest('call 5550');
        expect(s.single.display, 'Ali +1 555 0100');
        expect(s.single.replacement, 'call +1 555 0100');
        expect(shell.suggest('5550100').single.replacement, 'call 5550100');
      },
    );

    test('anything that is not a command goes to the agent, with the not-found line kept', () async {
      final shell = Shell(
        platform: FakePlatform(apps: apps),
        store: MemoryFileStore(),
      );
      await shell.init();
      final r = await shell.run('what is on my calendar "today"');
      expect(r.agent?.kind, AgentRequestKind.prompt);
      expect(r.agent?.text, 'what is on my calendar "today"');
      expect(r.lines.single.text, 'command not found: what. try help');
      // Known commands never go to the agent.
      expect((await shell.run('help')).agent, isNull);
      expect((await shell.run('start brave')).agent, isNull);
      final ask = await shell.run('ask start the coffee machine');
      expect(ask.agent?.kind, AgentRequestKind.prompt);
      expect(ask.agent?.text, 'start the coffee machine');
    });

    test(
      'agent and voice commands: settings change here, the rest is for the UI',
      () async {
        final store = MemoryFileStore();
        final shell = Shell(platform: FakePlatform(), store: store);
        await shell.init();
        expect(shell.settings.agentBackend, 'claude');
        expect(
          (await shell.run('agent use codex')).lines.single.text,
          'agent: codex',
        );
        expect(shell.settings.agentBackend, 'codex');
        expect(
          (await shell.run('agent use gpt')).lines.single.text,
          startsWith('usage:'),
        );
        expect((await shell.run('agent login')).agent?.text, 'codex');
        expect((await shell.run('agent login agy')).agent?.text, 'agy');
        expect((await shell.run('agent')).agent?.kind, AgentRequestKind.status);
        expect(
          (await shell.run('agent new')).agent?.kind,
          AgentRequestKind.reset,
        );
        expect(
          (await shell.run('agent stop')).agent?.kind,
          AgentRequestKind.stop,
        );
        expect((await shell.run('voice')).agent?.kind, AgentRequestKind.voice);
        expect((await shell.run('voice off')).agent?.text, 'off');
        // agy's voice is kept in agy's own settings: the home bar's agent sets it.
        expect(
          (await shell.run('voice speaker tari')).agent?.text,
          'speaker tari',
        );
        expect((await shell.run('voice speaker')).agent?.text, 'speaker');
        expect(shell.suggest('voice sp').first.replacement, 'voice speaker');
        await shell.run('voice provider google');
        expect(shell.settings.voiceProvider, 'google');
        await shell.run('voice model gemini-pro-latest');
        expect(shell.settings.voiceModel, 'gemini-pro-latest');
        final saved = Settings.fromJson(
          (jsonDecode((await store.read('settings.json'))!) as Map).cast(),
        );
        expect(saved.agentBackend, 'codex');
        expect(saved.voiceProvider, 'google');
        expect(saved.voiceModel, 'gemini-pro-latest');
        // Unknown values in a settings file fall back.
        final odd = Settings.fromJson({
          'agentBackend': 'gpt',
          'voiceProvider': 7,
        });
        expect(odd.agentBackend, 'claude');
        expect(odd.voiceProvider, 'agent');
        expect(shell.suggest('agent u').first.replacement, 'agent use');
        // The home chat's model; a new agent starts on its own default.
        expect(
          (await shell.run('agent model gemini-4-neon-low')).lines.single.text,
          'agent model: gemini-4-neon-low',
        );
        expect(shell.settings.agentModel, 'gemini-4-neon-low');
        final reloaded = Settings.fromJson(
          (jsonDecode((await store.read('settings.json'))!) as Map).cast(),
        );
        expect(reloaded.agentModel, 'gemini-4-neon-low');
        await shell.run('agent use codex');
        expect(
          shell.settings.agentModel,
          'gemini-4-neon-low',
          reason: 'same agent: kept',
        );
        await shell.run('agent use agy');
        expect(
          shell.settings.agentModel,
          '',
          reason: 'another agent: its default',
        );
        await shell.run('agent model sonnet');
        await shell.run('agent model default');
        expect(shell.settings.agentModel, '');
        expect(shell.suggest('agent mo').first.replacement, 'agent model');
        // /clear: the log, and a new conversation.
        final clear = await shell.run('/clear');
        expect(clear.clearLog, isTrue);
        expect(clear.agent?.kind, AgentRequestKind.reset);
        expect(
          shell.suggest('agent use c').map((x) => x.replacement),
          contains('agent use codex'),
        );
      },
    );
  });

  test('app search: which lines search apps, and pinning by package', () async {
    final p = FakePlatform(
      apps: const [
        AppInfo(label: 'Calculator', package: 'com.example.calc'),
        AppInfo(label: 'Camera', package: 'com.example.camera'),
        AppInfo(label: 'Google Maps', package: 'com.example.maps'),
        AppInfo(label: 'Secret', package: 'com.example.secret'),
      ],
    );
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    await shell.run('hide secret');
    List<String> found(String line) =>
        shell.searchApps(line).map((a) => a.package).toList();
    expect(found('ca'), ['com.example.calc', 'com.example.camera']);
    expect(found('start cam'), ['com.example.camera']);
    expect(found('run calc'), ['com.example.calc']);
    expect(found('start ').length, 3, reason: '`start ` lists the apps');
    expect(found('google ma'), ['com.example.maps']);
    expect(found('secret'), isEmpty, reason: 'hidden apps stay hidden');
    expect(found(''), isEmpty);
    expect(found('home add cam'), isEmpty, reason: 'a command with arguments');
    expect(
      found('what is the time'),
      isEmpty,
      reason: 'a sentence for the agent',
    );
    expect(found('5550100'), isEmpty, reason: 'a number to call');
    // App completions say which app they are; command ones don't.
    final s = shell.suggest('cam');
    expect(
      s.where((x) => x.package != null).map((x) => x.package),
      contains('com.example.camera'),
    );
    expect(shell.suggest('start cam').first.package, 'com.example.camera');
    expect(shell.suggest('home ').every((x) => x.package == null), isTrue);
    // Pinning by package: once, then "already pinned"; unknown: an error.
    expect(
      (await shell.pinApp('com.example.camera')).lines.single.text,
      'home: pinned Camera',
    );
    expect(
      (await shell.pinApp('com.example.camera')).lines.single.text,
      'home: Camera is already pinned',
    );
    expect(shell.settings.homeApps.map((e) => parseHomeApp(e)?.package), [
      'com.example.camera',
    ]);
    expect((await shell.pinApp('com.nope')).lines.single.kind, LineKind.error);
    expect(shell.settings.homeApps, hasLength(1));
  });

  test(
    'app index refreshes on packagesChanged and on a forced refresh',
    () async {
      final apps = <AppInfo>[
        const AppInfo(label: 'Clock', package: 'com.example.clock'),
      ];
      final platform = FakePlatform(apps: apps);
      final shell = Shell(platform: platform, store: MemoryFileStore());
      await shell.init();

      expect(shell.searchApps('secure'), isEmpty);

      // 1. packagesChanged event updates the index immediately.
      apps.add(
        const AppInfo(
          label: 'Secure Folder',
          package: 'com.samsung.knox.securefolder',
        ),
      );
      final change1 = shell.changes.first;
      platform.eventsController.add('packagesChanged');
      await change1;
      expect(shell.searchApps('secure').map((a) => a.package), [
        'com.samsung.knox.securefolder',
      ]);

      // 2. refreshApps (resume) skips a fresh index; force reads it again.
      apps.add(
        const AppInfo(label: 'Zebra Probe', package: 'com.example.zebraprobe'),
      );
      await shell.refreshApps(); // loaded just now -> no reload
      expect(shell.searchApps('zebra'), isEmpty);

      final change2 = shell.changes.first;
      await shell.refreshApps(force: true);
      await change2;
      expect(shell.searchApps('zebra').map((a) => a.package), [
        'com.example.zebraprobe',
      ]);

      // 3. Uninstall via packagesChanged removes it from search.
      apps.removeWhere((a) => a.package == 'com.example.zebraprobe');
      final change3 = shell.changes.first;
      platform.eventsController.add('packagesChanged');
      await change3;
      expect(shell.searchApps('zebra'), isEmpty);
    },
  );

  test(
    'a burst of packagesChanged never doubles or empties the app list',
    () async {
      final apps = <AppInfo>[
        const AppInfo(label: 'Clock', package: 'com.example.clock'),
        const AppInfo(label: 'Camera', package: 'com.example.camera'),
      ];
      final platform = FakePlatform(apps: apps);
      final shell = Shell(platform: platform, store: MemoryFileStore());
      await shell.init();
      apps.add(const AppInfo(label: 'Calc', package: 'com.example.calc'));
      // An install sends ADDED, CHANGED and REPLACED together.
      for (var i = 0; i < 4; i++) {
        platform.eventsController.add('packagesChanged');
      }
      await pumpEventQueue();
      expect(shell.searchApps('c').map((a) => a.package).toSet(), hasLength(3));
      expect(shell.searchApps('c'), hasLength(3));
    },
  );
}

/// A platform that mirrors the launcher font (as the Android one does).
class _FontPlatform extends FakePlatform implements OverlayFontPlatform {
  _FontPlatform({required super.apps, required super.contacts});
  final fonts = <String>[];
  @override
  Future<void> setOverlayFont(String font) async => fonts.add(font);
}

class _UpdatePlatform implements SelfUpdatePlatform {
  Map<String, Object?>? latest = {
    'current': '1.10.50',
    'latest': '1.10.56',
    'notes': '- a\n- b',
    'apkUrl': 'https://example.invalid/a.apk',
  };
  int installs = 0;
  @override
  Future<Map<String, Object?>> updateInstallInfo() async => {
    'version': '1.10.50',
  };
  @override
  Future<Map<String, Object?>?> updateCheck() async => latest;
  @override
  Future<String> updateInstall() async {
    installs++;
    return 'downloading 1.10.56...';
  }

  @override
  Future<String?> updateNotes(String version) async => null;
  @override
  Future<String?> markdownCanvasEvent(String title, String markdown) async =>
      null;
}
