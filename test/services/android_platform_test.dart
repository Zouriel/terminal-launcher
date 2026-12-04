import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asl_flutter/asl_flutter.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/services/android_platform.dart';

class _FakeAslRuntime implements AslRuntime {
  _FakeAslRuntime(this.nativeDir);

  final String nativeDir;
  var prepareCalled = false;

  @override
  Future<void> configure() async {}

  @override
  Future<bool> isInstalled() async => true;

  @override
  Future<void> install({required Uri url, required String sha256}) async {}

  @override
  Stream<AslInstallProgress> get installProgress => const Stream.empty();

  @override
  Future<AslCommand> shellCommand({String? cwd}) => throw UnimplementedError();

  @override
  Future<AslCommand?> execCommand(List<String> argv, {String? cwd}) =>
      throw UnimplementedError();

  @override
  Future<String?> prepare() async {
    prepareCalled = true;
    return nativeDir;
  }

  @override
  Future<void> setActiveSessions(int count) async {}
}


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel(AndroidPlatform.methodChannelName);
  const eventChannel = EventChannel(AndroidPlatform.eventChannelName);
  const musicEventChannel = EventChannel(AndroidPlatform.musicEventChannelName);

  late List<MethodCall> recordedCalls;
  late Directory tempDir;

  setUp(() async {
    recordedCalls = [];
    tempDir = await Directory.systemTemp.createTemp('android_platform_test_');
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(eventChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(musicEventChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('maps apps, icons, contacts, callLog, permissions, storage and settings methods', () async {
    final fakePng = Uint8List.fromList([137, 80, 78, 71]);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          recordedCalls.add(call);
          switch (call.method) {
            case 'listApps':
              return [
                {
                  'label': 'Brave',
                  'package': 'com.brave.browser',
                  'activity': 'com.brave.browser.Main',
                },
              ];
            case 'appIcon':
              return fakePng;
            case 'launchApp':
              return call.arguments['package'] == 'com.brave.browser';
            case 'listContacts':
              return [
                {
                  'id': '42',
                  'name': 'أحمد',
                  'numbers': [
                    {
                      'number': '+966500000000',
                      'label': 'mobile',
                      'isDefault': true,
                    },
                  ],
                },
              ];
            case 'callLog':
              return [
                {
                  'number': '+966500000000',
                  'name': 'أحمد',
                  'type': 'outgoing',
                  'timeMs': 1700000000000,
                  'durationSec': 95,
                },
                {
                  'number': '12345',
                  'name': null,
                  'type': 'missed',
                  'timeMs': 1700000050000,
                  'durationSec': 0,
                },
              ];
            case 'placeCall':
            case 'openSms':
            case 'openFile':
              return true;
            case 'hasPermission':
              return call.arguments['permission'] == 'phone';
            case 'requestPermission':
              return call.arguments['permission'] == 'contacts';
            case 'pickWallpaper':
              return '${tempDir.path}/wallpaper_1.jpg';
            case 'lockScreenWallpaper':
              return fakePng;
            case 'externalStorageRoot':
              return tempDir.path;
            case 'sdCardRoot':
              return '/storage/1234-5678';
            case 'privateDir':
              return '${tempDir.path}/private';
            case 'animationsDisabled':
              return true;
            case 'systemWallpaper':
              return fakePng;
            case 'snapchatServiceRunning':
              return true;
            default:
              return null;
          }
        });

    final platform = AndroidPlatform(
      aslRuntime: _FakeAslRuntime('${tempDir.path}/native-libs'),
    );

    final apps = await platform.listApps();
    expect(apps, hasLength(1));
    expect(apps.single.label, 'Brave');
    expect(apps.single.package, 'com.brave.browser');
    expect(apps.single.activity, 'com.brave.browser.Main');

    final icon = await platform.appIcon('com.brave.browser', 28);
    expect(icon, fakePng);
    expect(await platform.launchApp('com.brave.browser'), isTrue);
    expect(await platform.launchApp('com.unknown'), isFalse);

    final contacts = await platform.listContacts();
    expect(contacts, hasLength(1));
    expect(contacts.single.name, 'أحمد');
    expect(contacts.single.numbers.single.isDefault, isTrue);
    expect(contacts.single.numbers.single.label, 'mobile');

    final calls = await platform.callLog(limit: 50);
    expect(calls, hasLength(2));
    expect(calls[0].type, CallType.outgoing);
    expect(calls[0].duration, const Duration(seconds: 95));
    expect(calls[1].type, CallType.missed);
    expect(calls[1].name, isNull);

    expect(await platform.placeCall('+966500000000'), isTrue);
    expect(await platform.openSms('+966500000000'), isTrue);
    expect(await platform.hasPermission(LauncherPermission.phone), isTrue);
    expect(await platform.hasPermission(LauncherPermission.files), isFalse);
    expect(
      await platform.requestPermission(LauncherPermission.contacts),
      isTrue,
    );
    expect(await platform.openFile('${tempDir.path}/doc.pdf'), isTrue);

    await platform.searchWeb('flutter linux');
    await platform.openSystemSettings();

    expect(await platform.pickWallpaper(), '${tempDir.path}/wallpaper_1.jpg');
    await platform.setLockWallpaper('${tempDir.path}/wallpaper_1.jpg');
    expect(await platform.lockScreenWallpaper(180), fakePng);
    expect(await platform.externalStorageRoot(), tempDir.path);
    expect(await platform.sdCardRoot(), '/storage/1234-5678');
    expect(await platform.privateDir(), '${tempDir.path}/private');
    expect(await platform.bootstrapInstalled(), isTrue);
    await platform.installBootstrap('https://example.invalid/bootstrap.zip', 'a' * 64);
    expect(await platform.animationsDisabled(), isTrue);
    expect(await platform.systemWallpaper(720), fakePng);
    await platform.setShowSystemWallpaper(true);

    await platform.setSnapchatBlocking(false);
    expect(await platform.snapchatServiceRunning(), isTrue);
    await platform.reloadSnapchatRules('${tempDir.path}/snap.json');

    expect(
      recordedCalls.map((c) => c.method),
      containsAll([
        'searchWeb',
        'openSystemSettings',
        'setSnapchatBlocking',
        'reloadSnapchatRules',
        'systemWallpaper',
        'setLockWallpaper',
        'lockScreenWallpaper',
        'setShowSystemWallpaper',
      ]),
    );
  });

  test('prepares ASL and host files', () async {
    final asl = _FakeAslRuntime('${tempDir.path}/native-libs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          recordedCalls.add(call);
          if (call.method == 'prepareHostFiles') return null;
          return null;
        });

    final platform = AndroidPlatform(aslRuntime: asl);

    expect(await platform.prepareTerminalTools(), asl.nativeDir);
    expect(asl.prepareCalled, isTrue);
    expect(recordedCalls.map((call) => call.method), ['prepareHostFiles']);
  });

  test(
    'events stream broadcasts packagesChanged, contactsChanged and homePressed',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            eventChannel,
            MockStreamHandler.inline(
              onListen: (arguments, events) {
                events.success('packagesChanged');
                events.success('contactsChanged');
                events.success('homePressed');
              },
            ),
          );

      final platform = AndroidPlatform();
      final received = await platform.events.take(3).toList();
      expect(received, ['packagesChanged', 'contactsChanged', 'homePressed']);
    },
  );

  test('maps music state, controls, and event snapshots', () async {
    final state = <String, Object?>{
      'package': 'com.player',
      'appLabel': 'Player',
      'title': 'Song',
      'artist': 'Artist',
      'durationMs': 180000,
      'positionMs': 1000,
      'positionUpdateTime': 1700000000000,
      'speed': 1.0,
      'playing': true,
      'canSeek': true,
      'canNext': true,
      'canPrev': false,
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          recordedCalls.add(call);
          if (call.method == 'getMusicState') return state;
          if (call.method == 'controlMusic') return true;
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          musicEventChannel,
          MockStreamHandler.inline(
            onListen: (arguments, events) => events.success(state),
          ),
        );

    final platform = AndroidPlatform();
    final current = await platform.currentMusicState();
    expect(current?.title, 'Song');
    expect(current?.canPrev, isFalse);
    expect(await platform.controlMusic('next'), isTrue);
    expect(recordedCalls.last.arguments, {'action': 'next'});
    final event = await platform.musicEvents.first;
    expect(event?.positionMs, 1000);
    expect(event?.speed, 1.0);
  });

  test('picker channel preserves each returned private wallpaper path', () async {
    var pick = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          if (call.method != 'pickWallpaper') return null;
          pick++;
          return '${tempDir.path}/wallpaper_$pick.jpg';
        });
    final platform = AndroidPlatform();

    expect(await platform.pickWallpaper(), '${tempDir.path}/wallpaper_1.jpg');
    expect(await platform.pickWallpaper(), '${tempDir.path}/wallpaper_2.jpg');
    expect(pick, 2);
  });
}
