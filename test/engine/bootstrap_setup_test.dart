import 'dart:async';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/bootstrap.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';

class _SetupPlatform implements PlatformServices {
  @override
  Future<void> setOverlayAccent(int accent) async {}
  @override
  Future<bool> uninstallApp(String package) async => false;
  @override
  Future<void> setOverlayTheme(String theme) async {}
  final eventsController = StreamController<String>.broadcast();
  final installFinished = Completer<void>();
  int installCalls = 0;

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
  @override
  Future<bool> openFile(String path) async => false;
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
  @override
  Future<bool> openUrl(String url) async => false;
  @override
  Future<LockResult> lockScreen() async => LockResult.failed;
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
  Future<void> installBootstrap(String url, String sha256) async {
    installCalls++;
    eventsController.add('bootstrap:download:50');
    await installFinished.future;
  }
  @override
  Future<bool> animationsDisabled() async => false;
  @override
  Future<void> setSnapchatBlocking(bool enabled) async {}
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

void main() {
  test('setup is documented and refuses a second concurrent install', () async {
    final platform = _SetupPlatform();
    final shell = Shell(
      platform: platform,
      store: MemoryFileStore(),
      bootstrapAsset: () => bootstrapAssetForAbi(Abi.androidArm64),
    );
    await shell.init();

    final first = await shell.run('setup');
    expect(
      first.lines.single.text,
      kBootstrapSetupText(bootstrapAssetForAbi(Abi.androidArm64)),
    );
    expect(shell.suggest('set').map((s) => s.display), contains('setup'));
    expect((await shell.run('help setup')).lines.single.text, contains('setup'));

    // Plant: the install future remains pending so the second command must hit
    // the Dart-side concurrency guard; restore with a plain completion below.
    final second = await shell.run('setup');
    expect(second.lines.single.kind, LineKind.error);
    expect(second.lines.single.text, 'setup already in progress');
    expect(platform.installCalls, 1);
    platform.installFinished.complete();
    await Future<void>.delayed(Duration.zero);
    expect(platform.installCalls, 1);
  });
}
