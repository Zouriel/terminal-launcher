// ignore_for_file: avoid_relative_lib_imports, curly_braces_in_flow_control_structures

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';

import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/files/file_commands.dart';

class FakePlatform extends PlatformServices {
  bool permitted = true;
  final opened = <String>[];

  @override
  Future<bool> hasPermission(LauncherPermission p) async => permitted;

  @override
  Future<bool> openFile(String path) async {
    opened.add(path);
    return true;
  }

  @override
  Future<List<AppInfo>> listApps() => throw UnimplementedError();
  @override
  Future<Uint8List?> appIcon(String package, int sizePx) =>
      throw UnimplementedError();
  @override
  Future<bool> launchApp(String package) => throw UnimplementedError();
  @override
  Future<bool> openDefaultApp(String role) => throw UnimplementedError();
  @override
  Future<String?> defaultAppFor(String role) => throw UnimplementedError();
  @override
  Future<List<Contact>> listContacts() => throw UnimplementedError();
  @override
  Future<List<CallEntry>> callLog({int limit = 100}) =>
      throw UnimplementedError();
  @override
  Future<bool> placeCall(String number) => throw UnimplementedError();
  @override
  Future<bool> openSms(String number) => throw UnimplementedError();
  @override
  Future<bool> requestPermission(LauncherPermission p) =>
      throw UnimplementedError();
  @override
  Future<void> searchWeb(String query) => throw UnimplementedError();
  @override
  Future<void> openSystemSettings() => throw UnimplementedError();
  @override
  Future<String?> pickWallpaper() => throw UnimplementedError();
  @override
  Future<void> setLockWallpaper(String pathOrContentUri) => throw UnimplementedError();
  @override
  Future<void> setOverlayTheme(String theme) => throw UnimplementedError();
  @override
  Future<Uint8List?> lockScreenWallpaper(int maxWidth) => throw UnimplementedError();
  @override
  Future<SystemUsage?> systemUsage() => throw UnimplementedError();
  @override
  Future<bool> openUrl(String url) => throw UnimplementedError();
  @override
  Future<void> expandNotifications() => throw UnimplementedError();
  @override
  Future<LockResult> lockScreen() => throw UnimplementedError();
  @override
  Future<Uint8List?> systemWallpaper(int maxWidth) =>
      throw UnimplementedError();
  @override
  Future<void> setShowSystemWallpaper(bool show) => throw UnimplementedError();
  @override
  Future<String> externalStorageRoot() => throw UnimplementedError();
  @override
  Future<String?> sdCardRoot() => throw UnimplementedError();
  @override
  Future<String> privateDir() => throw UnimplementedError();
  @override
  Future<void> setTerminalSessions(int count) async {}
  @override
  Future<AslCommand?> userlandShell(String? cwd) async => null;
  @override
  Future<bool> bootstrapInstalled() => throw UnimplementedError();
  @override
  Future<void> installBootstrap(String url, String sha256) =>
      throw UnimplementedError();
  @override
  Future<bool> animationsDisabled() => throw UnimplementedError();
  @override
  Future<void> setSnapchatBlocking(bool enabled) => throw UnimplementedError();
  @override
  Future<({String path, bool serviceRunning})?> recordSnapchatScreens(int seconds, {String app = 'snapchat'}) async => null;
  @override
  Future<void> setInstagramReelsBlocking(bool enabled) async {}
  @override
  Future<void> setAppReelsBlocking(String app, bool enabled) async {}
  @override
  Future<String> learnedScreensSummary() async => '';
  @override
  Future<void> forgetLearnedScreens(String app) async {}
  @override
  Future<bool> snapchatServiceRunning() => throw UnimplementedError();
  @override
  Future<void> reloadSnapchatRules(String? overridePath) =>
      throw UnimplementedError();
  @override
  Stream<String> get events => const Stream.empty();
  @override
  Stream<MusicState?> get musicEvents => const Stream.empty();
  @override
  Future<MusicState?> currentMusicState() => throw UnimplementedError();
  @override
  Future<bool> controlMusic(String action, {int? positionMs}) =>
      throw UnimplementedError();
}

void main() {
  late Directory temp;
  late FileCommands files;
  late FakePlatform platform;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('terminal-launcher-files-');
    platform = FakePlatform();
    files = FileCommands(
      homeRoot: temp.path,
      sdCardRoot: '${temp.path}-sd',
      platform: platform,
    );
    Directory('${temp.path}/DCIM').createSync();
    File('${temp.path}/note.txt')
        .writeAsStringSync(List.generate(205, (i) => 'line $i').join('\n'));
    File('${temp.path}/.hidden').writeAsStringSync('secret');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  test('maps home and sdcard, and cannot cd above home', () async {
    expect(files.promptDir, '~');
    expect(
      (await files.run('cd', ['..'])).lines.single.text,
      contains('no such directory'),
    );
    expect(files.promptDir, '~');
    Directory('${temp.path}-sd').createSync();
    await files.run('cd', ['~/sdcard']);
    expect(files.realCwd, '${temp.path}-sd');
    expect(files.promptDir, '~/sdcard');
  });

  test('ls flags, cat limit, find, and completion work', () async {
    final pane = await files.run('ls', []);
    expect(pane.pane!.rows.map((r) => r.title), contains('note.txt'));
    expect(pane.pane!.rows.map((r) => r.title), isNot(contains('.hidden')));
    final all = await files.run('ls', ['-a', '-l', temp.path]);
    expect(all.lines.single.text, contains('.hidden'));
    expect(all.lines.single.text, contains('note.txt'));
    expect(
      (await files.run('cat', ['note.txt'])).lines.single.text.split('\n'),
      hasLength(200),
    );
    expect(
      (await files.run('find', ['note'])).lines.single.text,
      contains('note.txt'),
    );
    expect(files.complete('no'), contains('note.txt'));
  });

  test('copy and move guard overwrite, force, and self nesting', () async {
    File('${temp.path}/source').writeAsStringSync('new');
    File('${temp.path}/dest').writeAsStringSync('old');
    expect(
      (await files.run('cp', ['source', 'dest'])).lines.single.text,
      contains('already exists'),
    );
    await files.run('cp', ['-f', 'source', 'dest']);
    expect(File('${temp.path}/dest').readAsStringSync(), 'new');
    Directory('${temp.path}/folder').createSync();
    expect(
      (await files.run('cp', [
        '-r',
        'folder',
        'folder/child',
      ])).lines.single.text,
      contains('itself'),
    );
    expect(
      (await files.run('mv', ['source', 'source'])).lines.single.text,
      contains('cannot'),
    );
  });

  test(
    'rm requires recursive and confirms directories over 20 items',
    () async {
      Directory('${temp.path}/many').createSync();
      for (var i = 0; i < 21; i++) File('${temp.path}/many/$i').createSync();
      expect(
        (await files.run('rm', ['many'])).lines.single.text,
        contains('use rm -r'),
      );
      final pending = await files.run('rm', ['-r', 'many']);
      expect(pending.pending, isNotNull);
      expect(Directory('${temp.path}/many').existsSync(), isTrue);
      await pending.pending!.answer('n');
      expect(Directory('${temp.path}/many').existsSync(), isTrue);
      final again = await files.run('rm', ['-r', 'many']);
      await again.pending!.answer('y');
      expect(Directory('${temp.path}/many').existsSync(), isFalse);
    },
  );

  test('permission failure is returned before filesystem work', () async {
    platform.permitted = false;
    final result = await files.run('ls', []);
    expect(
      result.lines.single.text,
      'ls: needs all files access permission. run: permissions',
    );
  });

  test(
    'invalid flags use usage and paths cannot escape shared storage',
    () async {
      expect(
        (await files.run('ls', ['-x'])).lines.single.text,
        'usage: ls [-a] [-l] [dir]',
      );
      expect(
        (await files.run('cp', ['-x', 'a', 'b'])).lines.single.text,
        'usage: cp [-r] [-f] <from> <to>',
      );
      expect(
        (await files.run('rm', ['-x', 'a'])).lines.single.text,
        'usage: rm [-r] <name>',
      );
      expect(
        (await files.run('cat', ['/etc/passwd'])).lines.single.text,
        'cat: no such file: /etc/passwd',
      );
    },
  );

  test('cp and mv support files as well as guarded directories', () async {
    File('${temp.path}/source').writeAsStringSync('source');
    expect((await files.run('mv', ['source', 'moved'])).lines, isEmpty);
    expect(File('${temp.path}/moved').readAsStringSync(), 'source');
    expect(
      (await files.run('cp', ['moved', 'moved'])).lines.single.text,
      'cp: cannot copy a file into itself',
    );
  });
}
