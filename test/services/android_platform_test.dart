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

  test('every events listener gets each native event once, and one cancelling '
      'does not stop the others', () async {
    MockStreamHandlerEventSink? sink;
    var listens = 0;
    var cancels = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          eventChannel,
          MockStreamHandler.inline(
            onListen: (arguments, events) {
              listens++;
              sink = events;
            },
            onCancel: (arguments) => cancels++,
          ),
        );

    final platform = AndroidPlatform();
    final shellSeen = <String>[];
    final uiSeen = <String>[];
    final installSeen = <String>[];
    final shellSub = platform.events.listen(shellSeen.add);
    final uiSub = platform.events.listen(uiSeen.add);
    final installSub = platform.events.listen(installSeen.add);
    await pumpEventQueue();
    expect(listens, 1);

    sink!.success('packagesChanged');
    await pumpEventQueue();
    expect(shellSeen, ['packagesChanged']);
    expect(uiSeen, ['packagesChanged']);
    expect(installSeen, ['packagesChanged']);

    // A terminal's bootstrap listener goes away: the rest keep receiving.
    await installSub.cancel();
    await pumpEventQueue();
    expect(cancels, 0);
    sink!.success('voicePill:history');
    await pumpEventQueue();
    expect(shellSeen, ['packagesChanged', 'voicePill:history']);
    expect(uiSeen, ['packagesChanged', 'voicePill:history']);
    expect(installSeen, ['packagesChanged']);

    await shellSub.cancel();
    await uiSub.cancel();
    await pumpEventQueue();
    expect(cancels, 1);
  });

  test('events Android queued before the first listener reach a later '
      'listener once, until endStartupReplay', () async {
    MockStreamHandlerEventSink? sink;
    var listens = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          eventChannel,
          MockStreamHandler.inline(
            onListen: (arguments, events) {
              listens++;
              sink = events;
              // What PlatformBridge.onListen flushes on a cold start.
              events.success('packagesChanged');
              events.success('voicePill:history');
            },
          ),
        );

    final platform = AndroidPlatform();
    final shellSeen = <String>[];
    final uiSeen = <String>[];
    final lateSeen = <String>[];
    // The shell subscribes first and gets the flush live.
    final shellSub = platform.events.listen(shellSeen.add);
    await pumpEventQueue();
    expect(shellSeen, ['packagesChanged', 'voicePill:history']);

    // The UI subscribes after the flush: replayed, in order, once.
    final uiSub = platform.events.listen(uiSeen.add);
    platform.endStartupReplay();
    await pumpEventQueue();
    expect(uiSeen, ['packagesChanged', 'voicePill:history']);

    // Live events after the replay: once to each, no repeats.
    sink!.success('homePressed');
    await pumpEventQueue();
    expect(shellSeen, ['packagesChanged', 'voicePill:history', 'homePressed']);
    expect(uiSeen, ['packagesChanged', 'voicePill:history', 'homePressed']);

    // Replay ended: a terminal's bootstrap listener gets only new events.
    final lateSub = platform.events.listen(lateSeen.add);
    sink!.success('bootstrap:done');
    await pumpEventQueue();
    expect(lateSeen, ['bootstrap:done']);
    expect(uiSeen.where((e) => e == 'voicePill:history'), hasLength(1));
    expect(listens, 1);

    await shellSub.cancel();
    await uiSub.cancel();
    await lateSub.cancel();
  });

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

  test('canvas media calls map to the channel', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          recordedCalls.add(call);
          switch (call.method) {
            case 'canvasVideoOpen':
              return {'id': 3, 'textureId': 9};
            case 'canvasVideoState':
              return {'position': 1200, 'duration': 5000, 'playing': true, 'width': 1280, 'height': 720, 'rotation': 90};
            case 'canvasSave':
              if (call.arguments['path'] == '/bad') throw PlatformException(code: 'SAVE', message: 'no room');
              return 'saved to Pictures/Terminal Launcher';
            case 'canvasShare':
              return true;
          }
          return null;
        });
    final platform = AndroidPlatform();
    final handle = await platform.openVideo(const CanvasVideoSource(urls: ['https://v/a.mp4', 'https://v/b.m4a'], headers: {'Referer': 'r'}));
    expect(handle?.id, 3);
    expect(handle?.textureId, 9);
    expect(recordedCalls.last.arguments, {'urls': ['https://v/a.mp4', 'https://v/b.m4a'], 'headers': {'Referer': 'r'}});
    await platform.videoCommand(3, 'seek', value: 4000);
    expect(recordedCalls.last.arguments, {'id': 3, 'command': 'seek', 'value': 4000});
    final state = await platform.videoState(3);
    expect(state?.position, 1200);
    expect(state?.playing, isTrue);
    expect(state?.rotation, 90);
    await platform.closeVideo(3);
    expect(recordedCalls.last.method, 'canvasVideoClose');
    expect(await platform.saveMedia(const CanvasMediaRef(kind: 'image', path: '/a.png')), 'saved to Pictures/Terminal Launcher');
    expect(() => platform.saveMedia(const CanvasMediaRef(kind: 'image', path: '/bad')), throwsA(isA<StateError>()));
    expect(await platform.shareMedia(const CanvasMediaRef(kind: 'video', url: 'https://v/a.mp4', page: 'https://p')), isTrue);
    expect(recordedCalls.last.arguments, {'kind': 'video', 'url': 'https://v/a.mp4', 'page': 'https://p'});
  });
  test('inline question calls map to the channel', () async {
    final jpeg = Uint8List.fromList([255, 216, 255]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          recordedCalls.add(call);
          if (call.method == 'askInlineImage') return call.arguments['index'] == 0 ? jpeg : null;
          return null;
        });
    final platform = AndroidPlatform();
    await platform.answerInlineAsk('77', 'Blue');
    expect(recordedCalls.last.method, 'askInline');
    expect(recordedCalls.last.arguments, {'token': '77', 'action': 'answer', 'answer': 'Blue'});
    await platform.pickInlineAskImage('77', 2);
    expect(recordedCalls.last.arguments, {'token': '77', 'action': 'image', 'index': 2});
    await platform.dismissInlineAsk('77');
    expect(recordedCalls.last.arguments, {'token': '77', 'action': 'dismiss'});
    await platform.browseInlineAskPhotos('77');
    expect(recordedCalls.last.arguments, {'token': '77', 'action': 'browse'});
    await platform.touchInlineAsk('77');
    expect(recordedCalls.last.arguments, {'token': '77', 'action': 'touch'});
    expect(await platform.inlineAskImage('77', 0, size: 300), jpeg);
    expect(recordedCalls.last.arguments, {'token': '77', 'index': 0, 'size': 300});
    expect(await platform.inlineAskImage('77', 1), isNull);
  });

  test('phone voice from the bridge reaches the voice handler (null until one is set)', () async {
    final platform = AndroidPlatform(aslRuntime: _FakeAslRuntime(tempDir.path));
    const codec = StandardMethodCodec();
    Future<Object?> nativeCalls(String action) async {
      final reply = await TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .handlePlatformMessage(
            AndroidPlatform.methodChannelName,
            codec.encodeMethodCall(MethodCall('phoneVoice', {'action': action})),
            null,
          );
      return reply == null ? null : codec.decodeEnvelope(reply);
    }

    expect(await nativeCalls('off'), isNull, reason: 'no handler yet: the bridge falls back');
    final asked = <String>[];
    platform.setPhoneVoiceHandler((action) async {
      asked.add(action);
      return action == 'status' ? 'on' : 'voice off';
    });
    expect(await nativeCalls('status'), 'on');
    expect(await nativeCalls('off'), 'voice off');
    expect(asked, ['status', 'off']);
    platform.setPhoneVoiceHandler(null);
    expect(await nativeCalls('status'), isNull);
  });

  test('the inbox channel: a poke reaches the handler, the calls carry ids', () async {
    const channel = MethodChannel(AndroidPlatform.methodChannelName);
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'inboxPending' => [
          {'id': 3, 'from': 'workhost', 'summary': 'Build done', 'options': <String>[]},
        ],
        'inboxTurnStarted' => [3],
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final platform = AndroidPlatform();
    Future<void> poke() => messenger.handlePlatformMessage(
      AndroidPlatform.methodChannelName,
      codec.encodeMethodCall(const MethodCall('inbox')),
      null,
    );
    var pokes = 0;
    await poke(); // nobody listens yet
    platform.setInboxHandler(() => pokes++);
    await poke();
    expect(pokes, 1);
    expect((await platform.inboxPending()).single['summary'], 'Build done');
    expect(await platform.inboxTurnStarted([3, 4]), [3]);
    await platform.inboxTurnEnded([3]);
    expect(calls.map((c) => c.method), ['inboxPending', 'inboxTurnStarted', 'inboxTurnEnded']);
    expect(calls.last.arguments, {'ids': [3]});
  });
}
