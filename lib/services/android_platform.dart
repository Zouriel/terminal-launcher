import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:asl_flutter/asl_flutter.dart';

import '../core/agent_platform.dart';
import '../core/contracts.dart';
import '../core/terminal_tools.dart';

/// Android implementation of [PlatformServices] over MethodChannel
/// `terminal_launcher/platform` and EventChannel `terminal_launcher/events`.
class AndroidPlatform
    implements
        PlatformServices,
        TerminalToolPlatform,
        AgentPlatform,
        PhoneAskVoicePlatform,
        PhoneVoiceControlPlatform,
        AgentInboxPlatform,
        AgentCallPlatform,
        AgentQuestionPlatform,
        SpeechAudioPlatform,
        VoiceTriggerPlatform,
        OverAppPillPlatform,
        AutoPillPlatform,
        VoiceListenPlatform,
        ApiKeyStore,
        CameraTaskPlatform,
        CalendarEventsPlatform,
        CanvasMediaPlatform,
        CanvasSnapshotPlatform,
        AgentFeedbackSharePlatform,
        AgentFeedbackPrefsPlatform,
        TaskAutomationPlatform,
        InlineAskPlatform,
        OverlayFontPlatform,
        SelfUpdatePlatform,
        StartupEventsPlatform {
  AndroidPlatform({
    MethodChannel? channel,
    EventChannel? eventChannel,
    EventChannel? musicEventChannel,
    AslRuntime? aslRuntime,
  }) : _channel = channel ?? const MethodChannel(methodChannelName),
       _eventChannel = eventChannel ?? const EventChannel(eventChannelName),
       _musicEventChannel =
           musicEventChannel ?? const EventChannel(musicEventChannelName),
       _asl = aslRuntime ?? AslRuntime() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'phoneAsk':
          final args = call.arguments;
          if (args is! Map || _livePhoneAskHandler == null) return null;
          return _livePhoneAskHandler!(args.cast<Object?, Object?>());
        case 'phoneVoice':
          final args = call.arguments;
          final action = args is Map ? args['action'] as String? : null;
          final handler = _phoneVoiceHandler;
          if (action == null || handler == null) return null;
          return handler(action);
        case 'agentCall':
          final args = call.arguments;
          if (args is Map) {
            unawaited(_agentCallHandler?.call(args.cast<Object?, Object?>()));
          }
          return _agentCallHandler != null;
        case 'inbox':
          _inboxHandler?.call();
          return null;
        case 'canvasSnapshot':
          final args = call.arguments;
          final path = args is Map ? args['path'] as String? : null;
          final snapshotter = _canvasSnapshotter;
          return path == null || snapshotter == null
              ? false
              : snapshotter(path);
        case 'taskRecordingFinished':
          final args = call.arguments;
          if (args is Map) {
            final payload = <String, Object?>{
              for (final e in args.entries) '${e.key}': e.value,
            };
            final listener = _taskRecordingListener;
            if (listener != null) {
              listener(payload);
            } else {
              _pendingRecordingPayloads.add(payload);
            }
          }
          return null;
        case 'runScheduledTask':
          final args = call.arguments;
          final runner = _scheduledTaskRunner;
          if (args is! Map || runner == null) {
            return <String, Object?>{
              'ok': false,
              'summary': 'scheduled task runner not ready',
            };
          }
          final schedule = <String, Object?>{
            for (final e in args.entries) '${e.key}': e.value,
          };
          final result = await runner(schedule);
          return <String, Object?>{'ok': result.ok, 'summary': result.summary};
        default:
          throw MissingPluginException();
      }
    });
    _asl.installProgress.listen((progress) {
      final event = switch (progress) {
        AslDownloadProgress(:final percent) =>
          percent == null ? null : 'bootstrap:download:$percent',
        AslExtractProgress(:final percent) =>
          percent == null ? 'bootstrap:extract' : 'bootstrap:extract:$percent',
        AslPreparing() => 'bootstrap:setup',
        AslInstalled() => 'bootstrap:done',
        AslInstallFailed(:final message) => 'bootstrap:error:$message',
      };
      if (event != null) _aslEvents.add(event);
    });
  }

  static const String methodChannelName = 'terminal_launcher/platform';
  static const String eventChannelName = 'terminal_launcher/events';
  static const String musicEventChannelName = 'terminal_launcher/music_events';

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  final EventChannel _musicEventChannel;
  final AslRuntime _asl;
  final StreamController<String> _aslEvents =
      StreamController<String>.broadcast();

  Stream<String>? _events;

  /// Native events fanned out to every Dart listener, fed by [_native].
  final StreamController<String> _platformLive =
      StreamController<String>.broadcast(sync: true);
  StreamSubscription<Object?>? _native;
  int _eventListeners = 0;

  /// Native events seen since [_native] started, replayed to each later
  /// listener until [endStartupReplay] (null after it).
  List<String>? _startupEvents = [];
  static const int _startupEventsMax = 200;
  Stream<MusicState?>? _musicEvents;
  Future<String?> Function(Map<Object?, Object?> ask)? _livePhoneAskHandler;
  Future<String> Function(String action)? _phoneVoiceHandler;
  void Function()? _inboxHandler;
  Future<void> Function(Map<Object?, Object?> event)? _agentCallHandler;
  Future<bool> Function(String path)? _canvasSnapshotter;
  void Function(Map<String, Object?> payload)? _taskRecordingListener;
  final List<Map<String, Object?>> _pendingRecordingPayloads = [];
  Future<({bool ok, String summary})> Function(Map<String, Object?> schedule)?
  _scheduledTaskRunner;

  void _markDartTaskRunnerReady() {
    if (_taskRecordingListener == null && _scheduledTaskRunner == null) return;
    unawaited(
      _channel.invokeMethod<void>('dartTaskRunnerReady').catchError((_) {}),
    );
  }

  @override
  void setCanvasSnapshotter(Future<bool> Function(String path)? snapshotter) {
    _canvasSnapshotter = snapshotter;
  }

  @override
  void setTaskRecordingListener(
    void Function(Map<String, Object?> payload)? listener,
  ) {
    _taskRecordingListener = listener;
    if (listener != null) {
      while (_pendingRecordingPayloads.isNotEmpty) {
        listener(_pendingRecordingPayloads.removeAt(0));
      }
      _markDartTaskRunnerReady();
    }
  }

  @override
  void setScheduledTaskRunner(
    Future<({bool ok, String summary})> Function(Map<String, Object?> schedule)?
    runner,
  ) {
    _scheduledTaskRunner = runner;
    if (runner != null) _markDartTaskRunnerReady();
  }

  @override
  Future<String?> startTaskRecording({
    required String slug,
    required String taskName,
  }) async {
    try {
      return await _channel.invokeMethod<String>('startTaskRecording', {
        'slug': slug,
        'taskName': taskName,
      });
    } catch (e) {
      return 'could not start recording: $e';
    }
  }

  @override
  Future<Map<String, Object?>?> stopTaskRecording({bool cancel = false}) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'stopTaskRecording',
        {'cancel': cancel},
      );
      return raw;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> syncScheduledTasks(List<Map<String, Object?>> tasks) async {
    try {
      await _channel.invokeMethod<Object?>('syncScheduledTasks', {
        'tasks': tasks,
      });
    } catch (_) {}
  }

  @override
  Future<List<Map<String, Object?>>> loadScheduledTasks() async {
    try {
      final raw = await _channel.invokeListMethod<Map<Object?, Object?>>(
        'loadScheduledTasks',
      );
      if (raw == null) return const [];
      return [
        for (final item in raw)
          {for (final e in item.entries) '${e.key}': e.value},
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> canScheduleExactAlarms() async {
    try {
      return await _channel.invokeMethod<bool>('canScheduleExactAlarms') ??
          true;
    } catch (_) {
      return true;
    }
  }

  @override
  Future<bool> requestExactAlarmPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestExactAlarmPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> runScheduledTaskNow(String scheduleId) async {
    try {
      await _channel.invokeMethod<void>('runScheduledTaskNow', {
        'id': scheduleId,
      });
    } catch (_) {}
  }

  @override
  void setLivePhoneAskHandler(
    Future<String?> Function(Map<Object?, Object?> ask)? handler,
  ) {
    _livePhoneAskHandler = handler;
  }

  @override
  void setPhoneVoiceHandler(Future<String> Function(String action)? handler) {
    _phoneVoiceHandler = handler;
  }

  @override
  void setAgentCallHandler(
    Future<void> Function(Map<Object?, Object?> event)? handler,
  ) => _agentCallHandler = handler;

  @override
  Future<void> agentCallEvent(String event, [String text = '']) async {
    try {
      await _channel.invokeMethod<void>('agentCallEvent', {
        'event': event,
        'text': text,
      });
    } catch (_) {}
  }

  @override
  void setInboxHandler(void Function()? handler) => _inboxHandler = handler;

  @override
  Future<List<Map<Object?, Object?>>> inboxPending() async =>
      await _channel.invokeListMethod<Map<Object?, Object?>>('inboxPending') ??
      const [];

  @override
  Future<List<int>> inboxTurnStarted(List<int> ids) async =>
      await _channel.invokeListMethod<int>('inboxTurnStarted', {'ids': ids}) ??
      const [];

  @override
  Future<void> inboxTurnEnded(List<int> ids) =>
      _channel.invokeMethod<void>('inboxTurnEnded', {'ids': ids});

  @override
  Future<void> setPhoneVoiceState({
    required bool active,
    required bool live,
  }) async {
    try {
      await _channel.invokeMethod<void>('phoneVoiceState', <String, Object?>{
        'active': active,
        'live': live,
      });
    } catch (_) {}
  }

  @override
  Future<String?> foregroundPackage() =>
      _channel.invokeMethod<String>('foregroundPackage');

  @override
  Future<void> setApiKey(String provider, String key) async =>
      _channel.invokeMethod<void>('secureKeySet', {
        'provider': provider,
        'key': key.trim(),
      });
  @override
  Future<String?> getApiKey(String provider) =>
      _channel.invokeMethod<String>('secureKeyGet', {'provider': provider});
  @override
  Future<void> deleteApiKey(String provider) async =>
      _channel.invokeMethod<void>('secureKeyDelete', {'provider': provider});
  @override
  Future<bool> hasApiKey(String provider) async =>
      await _channel.invokeMethod<bool>('secureKeyHas', {
        'provider': provider,
      }) ??
      false;

  @override
  Future<CameraShot?> takePhotoTask() async =>
      CameraShot.fromMap(await _channel.invokeMethod<Object?>('cameraTask'));

  @override
  Future<CameraShot?> pickGalleryPhoto() async {
    final raw = await _channel.invokeMethod<Object?>('galleryPick');
    final shot = CameraShot.fromMap(raw);
    if (shot == null || raw is! Map) return null;
    final file = raw['file'];
    return CameraShot(
      path: shot.path,
      fromGallery: true,
      file: file is String && file.isNotEmpty ? file : null,
    );
  }

  Future<void> _askInline(
    String token,
    String action, {
    String? answer,
    int? index,
  }) async {
    try {
      await _channel.invokeMethod<void>('askInline', <String, Object?>{
        'token': token,
        'action': action,
        'answer': ?answer,
        'index': ?index,
      });
    } catch (_) {}
  }

  @override
  Future<void> answerInlineAsk(String token, String answer) =>
      _askInline(token, 'answer', answer: answer);

  @override
  Future<void> pickInlineAskImage(String token, int index) =>
      _askInline(token, 'image', index: index);

  @override
  Future<void> dismissInlineAsk(String token) => _askInline(token, 'dismiss');

  @override
  Future<void> browseInlineAskPhotos(String token) =>
      _askInline(token, 'browse');

  @override
  Future<void> touchInlineAsk(String token) => _askInline(token, 'touch');

  @override
  Future<Uint8List?> inlineAskImage(
    String token,
    int index, {
    int size = 480,
  }) async {
    try {
      return await _channel.invokeMethod<Uint8List>(
        'askInlineImage',
        <String, Object?>{'token': token, 'index': index, 'size': size},
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> askAgentQuestion(String question) =>
      _channel.invokeMethod<String>('agentAsk', {'question': question});

  @override
  Future<List<AppInfo>> listApps() async {
    final raw = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'listApps',
    );
    if (raw == null) return const [];
    return [
      for (final item in raw)
        if (item['package'] is String && item['label'] is String)
          AppInfo(
            label: item['label'] as String,
            package: item['package'] as String,
            activity: item['activity'] is String
                ? item['activity'] as String
                : null,
          ),
    ];
  }

  @override
  Future<Uint8List?> appIcon(String package, int sizePx) async {
    return _channel.invokeMethod<Uint8List>('appIcon', <String, Object?>{
      'package': package,
      'sizePx': sizePx,
    });
  }

  @override
  Future<bool> launchApp(String package) async {
    final ok = await _channel.invokeMethod<bool>('launchApp', <String, Object?>{
      'package': package,
    });
    return ok ?? false;
  }

  @override
  Future<bool> uninstallApp(String package) async {
    try {
      final ok = await _channel.invokeMethod<bool>(
        'uninstallApp',
        <String, Object?>{'package': package},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openDefaultApp(String role) async =>
      await _channel.invokeMethod<bool>('openDefaultApp', {'role': role}) ??
      false;

  @override
  Future<String?> defaultAppFor(String role) =>
      _channel.invokeMethod<String>('defaultAppFor', {'role': role});

  @override
  Future<List<Contact>> listContacts() async {
    final raw = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'listContacts',
    );
    if (raw == null) return const [];
    final contacts = <Contact>[];
    for (final item in raw) {
      final id = item['id'];
      final name = item['name'];
      if (id is! String || name is! String) continue;
      final rawNumbers = item['numbers'];
      final numbers = <PhoneNumber>[];
      if (rawNumbers is List) {
        for (final n in rawNumbers) {
          if (n is Map && n['number'] is String) {
            numbers.add(
              PhoneNumber(
                number: n['number'] as String,
                label: n['label'] is String ? n['label'] as String : '',
                isDefault: n['isDefault'] == true,
              ),
            );
          }
        }
      }
      contacts.add(Contact(id: id, name: name, numbers: numbers));
    }
    return contacts;
  }

  @override
  Future<List<CallEntry>> callLog({int limit = 100}) async {
    final raw = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'callLog',
      <String, Object?>{'limit': limit},
    );
    if (raw == null) return const [];
    final entries = <CallEntry>[];
    for (final item in raw) {
      final number = item['number'] is String ? item['number'] as String : '';
      final name = item['name'] is String ? item['name'] as String : null;
      final typeStr = item['type'] is String
          ? item['type'] as String
          : 'incoming';
      final timeMs = item['timeMs'] is int ? item['timeMs'] as int : 0;
      final durationSec = item['durationSec'] is int
          ? item['durationSec'] as int
          : 0;

      final type = switch (typeStr) {
        'outgoing' => CallType.outgoing,
        'missed' => CallType.missed,
        _ => CallType.incoming,
      };

      entries.add(
        CallEntry(
          number: number,
          name: name,
          type: type,
          time: DateTime.fromMillisecondsSinceEpoch(timeMs),
          duration: Duration(seconds: durationSec),
        ),
      );
    }
    return entries;
  }

  @override
  Future<bool> placeCall(String number) async {
    final ok = await _channel.invokeMethod<bool>('placeCall', <String, Object?>{
      'number': number,
    });
    return ok ?? false;
  }

  @override
  Future<bool> openSms(String number) async {
    final ok = await _channel.invokeMethod<bool>('openSms', <String, Object?>{
      'number': number,
    });
    return ok ?? false;
  }

  @override
  Future<bool> hasPermission(LauncherPermission p) async {
    final ok = await _channel.invokeMethod<bool>(
      'hasPermission',
      <String, Object?>{'permission': p.name},
    );
    return ok ?? false;
  }

  @override
  Future<bool> requestPermission(LauncherPermission p) async {
    final ok = await _channel.invokeMethod<bool>(
      'requestPermission',
      <String, Object?>{'permission': p.name},
    );
    return ok ?? false;
  }

  @override
  Future<bool> openUrl(String url) async =>
      await _channel.invokeMethod<bool>('openUrl', <String, Object?>{
        'url': url,
      }) ??
      false;

  @override
  Future<bool> openFile(String path) async {
    final ok = await _channel.invokeMethod<bool>('openFile', <String, Object?>{
      'path': path,
    });
    return ok ?? false;
  }

  @override
  Future<bool> shareFeedbackFile(String path) async {
    try {
      return await _channel.invokeMethod<bool>('shareFeedbackFile', {
            'path': path,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Set<String>> openedFeedbackNotes() async {
    try {
      final names = await _channel.invokeListMethod<String>(
        'feedbackOpenedNotes',
      );
      return {...?names};
    } on PlatformException {
      return {};
    } on MissingPluginException {
      return {};
    }
  }

  @override
  Future<Map<String, Object?>> updateInstallInfo() async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
      'updateInfo',
    );
    return {for (final e in (raw ?? const {}).entries) '${e.key}': e.value};
  }

  @override
  Future<Map<String, Object?>?> updateCheck() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'updateCheck',
      );
      return raw == null
          ? null
          : {for (final e in raw.entries) '${e.key}': e.value};
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String> updateInstall() async =>
      await _channel.invokeMethod<String>('updateInstall') ?? '';

  @override
  Future<String?> updateNotes(String version) async {
    try {
      return await _channel.invokeMethod<String>('updateNotes', {
        'version': version,
      });
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> markdownCanvasEvent(String title, String markdown) =>
      _channel.invokeMethod<String>('markdownCanvas', {
        'title': title,
        'markdown': markdown,
      });

  @override
  Future<void> setOpenedFeedbackNotes(Set<String> names) async {
    try {
      await _channel.invokeMethod<void>(
        'setFeedbackOpenedNotes',
        names.toList(),
      );
    } on PlatformException {
      // Feedback remains usable even when the optional preference bridge fails.
    } on MissingPluginException {
      // Not on Android.
    }
  }

  @override
  Future<void> searchWeb(String query) async {
    await _channel.invokeMethod<void>('searchWeb', <String, Object?>{
      'query': query,
    });
  }

  @override
  Future<void> openSystemSettings() async {
    await _channel.invokeMethod<void>('openSystemSettings');
  }

  @override
  Future<String?> pickWallpaper() async {
    return _channel.invokeMethod<String>('pickWallpaper');
  }

  @override
  Future<void> setLockWallpaper(String pathOrContentUri) =>
      _channel.invokeMethod<void>('setLockWallpaper', <String, Object?>{
        'path': pathOrContentUri,
      });

  @override
  Future<Uint8List?> lockScreenWallpaper(int maxWidth) =>
      _channel.invokeMethod<Uint8List>('lockScreenWallpaper', <String, Object?>{
        'maxWidth': maxWidth,
      });

  @override
  Future<LockResult> lockScreen() async {
    final s = await _channel.invokeMethod<String>('lockScreen');
    return LockResult.values.where((r) => r.name == s).firstOrNull ??
        LockResult.failed;
  }

  @override
  Future<void> expandNotifications() =>
      _channel.invokeMethod<void>('expandNotifications');

  @override
  Future<CanvasVideoHandle?> openVideo(CanvasVideoSource source) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'canvasVideoOpen',
        <String, Object?>{
          if (source.path != null) 'path': source.path,
          'urls': source.urls,
          'headers': source.headers,
        },
      );
      final id = raw?['id'];
      final texture = raw?['textureId'];
      if (id is! int || texture is! int) return null;
      return CanvasVideoHandle(id, texture);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> videoCommand(int id, String command, {num? value}) async {
    try {
      await _channel.invokeMethod<void>('canvasVideoCommand', <String, Object?>{
        'id': id,
        'command': command,
        'value': ?value,
      });
    } on PlatformException {
      // The player is gone; the next state poll says so.
    } on MissingPluginException {
      // Not on Android.
    }
  }

  @override
  Future<CanvasVideoState?> videoState(int id) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'canvasVideoState',
        <String, Object?>{'id': id},
      );
      return raw == null ? null : CanvasVideoState.fromMap(raw);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> closeVideo(int id) async {
    try {
      await _channel.invokeMethod<void>('canvasVideoClose', <String, Object?>{
        'id': id,
      });
    } on PlatformException {
      // Already closed.
    } on MissingPluginException {
      // Not on Android.
    }
  }

  @override
  Future<String> saveMedia(CanvasMediaRef media) async {
    try {
      return await _channel.invokeMethod<String>('canvasSave', media.toMap()) ??
          'saved';
    } on PlatformException catch (e) {
      throw StateError(e.message ?? "couldn't save it");
    } on MissingPluginException {
      throw StateError("can't save here");
    }
  }

  @override
  Future<bool> shareMedia(CanvasMediaRef media) async {
    try {
      return await _channel.invokeMethod<bool>('canvasShare', media.toMap()) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<List<int>> calendarEventDays(int year, int month) async {
    try {
      final raw = await _channel.invokeListMethod<Object?>(
        'calendarEventDays',
        <String, Object?>{'year': year, 'month': month},
      );
      return [
        for (final d in raw ?? const <Object?>[])
          if (d is int && d >= 1 && d <= 31) d,
      ];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<SystemUsage?> systemUsage() async {
    final m = await _channel.invokeMethod<Map<Object?, Object?>>('systemUsage');
    return SystemUsage.fromMap(m);
  }

  @override
  Future<Uint8List?> systemWallpaper(int maxWidth) async {
    return _channel.invokeMethod<Uint8List>(
      'systemWallpaper',
      <String, Object?>{'maxWidth': maxWidth},
    );
  }

  @override
  Future<void> setShowSystemWallpaper(bool show) async {
    await _channel.invokeMethod<void>(
      'setShowSystemWallpaper',
      <String, Object?>{'show': show},
    );
  }

  @override
  Future<String> externalStorageRoot() async {
    final path = await _channel.invokeMethod<String>('externalStorageRoot');
    return path ?? '/storage/emulated/0';
  }

  @override
  Future<String?> sdCardRoot() async {
    return _channel.invokeMethod<String>('sdCardRoot');
  }

  @override
  Future<String> privateDir() async {
    final path = await _channel.invokeMethod<String>('privateDir');
    return path ?? Directory.systemTemp.path;
  }

  @override
  Future<void> setTerminalSessions(int count) async {
    try {
      await _asl.setActiveSessions(count);
    } catch (_) {}
  }

  @override
  Future<AslCommand?> userlandShell(String? cwd) async {
    if (!await _asl.isInstalled()) return null;
    return _asl.shellCommand(cwd: cwd);
  }

  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async {
    return _asl.execCommand(argv, cwd: cwd);
  }

  @override
  Future<({bool ok, String text})> voiceListen(int seconds) async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>(
        'voiceListen',
        <String, Object?>{'seconds': seconds},
      );
      return (ok: map?['ok'] == true, text: '${map?['text'] ?? ''}');
    } catch (e) {
      return (ok: false, text: 'speech failed: $e');
    }
  }

  @override
  Future<({bool ok, String text})> speech(List<String> args) async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>(
        'speech',
        <String, Object?>{'args': args},
      );
      final text = '${map?['text'] ?? ''}';
      return (
        ok: map?['ok'] == true,
        text: text.replaceFirst(RegExp(r'^error: '), ''),
      );
    } catch (e) {
      return (ok: false, text: 'speech failed: $e');
    }
  }

  @override
  Future<void> speechStop() async {
    try {
      await _channel.invokeMethod<bool>('speechStop');
    } catch (_) {}
  }

  @override
  Future<bool> screenInteractive() async {
    try {
      return await _channel.invokeMethod<bool>('screenInteractive') ?? true;
    } catch (_) {
      return true;
    }
  }

  @override
  Future<void> voiceReadyTone() async {
    try {
      await _channel.invokeMethod<bool>('voiceReadyTone');
    } catch (_) {}
  }

  static const speechAudioEventChannelName = 'terminal_launcher/speech_audio';
  late final Stream<Object> _speechAudioEvents =
      const EventChannel(speechAudioEventChannelName)
          .receiveBroadcastStream()
          .where((e) => e is Uint8List || e is bool)
          .cast<Object>();

  @override
  Stream<Object> get speechAudioEvents => _speechAudioEvents;

  @override
  Future<bool> speechAudioStart() async {
    try {
      return await _channel.invokeMethod<bool>('speechAudioStart') ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> speechAudioPlay(Uint8List pcm) async {
    try {
      await _channel.invokeMethod<bool>('speechAudioPlay', pcm);
    } catch (_) {}
  }

  @override
  Future<bool> speechAudioOpus() async {
    try {
      return await _channel.invokeMethod<bool>('speechAudioOpus') ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> speechAudioPlayOpus(Uint8List packets) async {
    try {
      await _channel.invokeMethod<bool>('speechAudioPlayOpus', packets);
    } catch (_) {}
  }

  @override
  Future<void> speechAudioFlush() async {
    try {
      await _channel.invokeMethod<bool>('speechAudioFlush');
    } catch (_) {}
  }

  @override
  Future<void> speechAudioStop() async {
    try {
      await _channel.invokeMethod<bool>('speechAudioStop');
    } catch (_) {}
  }

  @override
  Future<void> setVoiceTrigger(bool on) async {
    try {
      await _channel.invokeMethod<bool>('setVoiceTrigger', <String, Object?>{
        'on': on,
      });
    } catch (_) {}
  }

  @override
  Future<void> voiceActive(bool on) async {
    try {
      await _channel.invokeMethod<bool>('voiceActive', <String, Object?>{
        'on': on,
      });
    } catch (_) {}
  }

  @override
  Future<bool> voicePill(Map<String, Object?> state) async {
    try {
      return await _channel.invokeMethod<bool>('voicePill', state) ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> pillHistory(List<Map<String, Object?>> rows) async {
    try {
      return await _channel.invokeMethod<bool>('pillHistory', {'rows': rows}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> pillShowCanvas(List<String> events, String title) async {
    try {
      return await _channel.invokeMethod<bool>('pillShowCanvas', {
            'events': events,
            'title': title,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> pillShowText({
    required String title,
    required String text,
    bool mono = true,
    bool detail = false,
    bool reply = false,
    bool live = false,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('pillShowText', {
            'title': title,
            'text': text,
            'mono': mono,
            'detail': detail,
            'reply': reply,
            'live': live,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> pillAnswer({
    required String title,
    required String text,
    required String reply,
    required String request,
    DateTime? at,
  }) async {
    try {
      return await _channel.invokeMethod<String>('pillAnswer', {
            'title': title,
            'text': text,
            'reply': reply,
            'request': request,
            'at': at?.microsecondsSinceEpoch ?? 0,
          }) ??
          'waits';
    } catch (_) {
      return 'waits';
    }
  }

  @override
  Future<bool> pillUpdateText({
    required String title,
    required String text,
    bool mono = true,
    bool live = true,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('pillUpdateText', {
            'title': title,
            'text': text,
            'mono': mono,
            'live': live,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> pillHistoryRows(List<Map<String, Object?>> rows) async {
    try {
      return await _channel.invokeMethod<bool>('pillHistoryRows', {
            'rows': rows,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> agyAudioMute(bool on) async {
    try {
      await _channel.invokeMethod<bool>('agyAudioMute', <String, Object?>{
        'on': on,
      });
    } catch (_) {}
  }

  @override
  Future<bool> agyAudio(bool on) async {
    try {
      return await _channel.invokeMethod<bool>('agyAudio', <String, Object?>{
            'on': on,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> bootstrapInstalled() => _asl.isInstalled();

  @override
  Future<void> installBootstrap(String url, String sha256) =>
      _asl.install(url: Uri.parse(url), sha256: sha256);

  @override
  Future<String?> prepareTerminalTools() async {
    final nativeDir = await _asl.prepare();
    try {
      await _channel.invokeMethod<void>('prepareHostFiles');
    } catch (_) {}
    return nativeDir;
  }

  @override
  Future<bool> animationsDisabled() async {
    final disabled = await _channel.invokeMethod<bool>('animationsDisabled');
    return disabled ?? false;
  }

  @override
  Future<void> setSnapchatBlocking(bool enabled) async {
    await _channel.invokeMethod<void>('setSnapchatBlocking', <String, Object?>{
      'enabled': enabled,
    });
  }

  @override
  Future<void> setOverlayAccent(int accent) => _channel.invokeMethod<void>(
    'setOverlayAccent',
    <String, Object?>{'accent': accent},
  );

  @override
  Future<void> setOverlayTheme(String theme) => _channel.invokeMethod<void>(
    'setOverlayTheme',
    <String, Object?>{'theme': theme},
  );

  @override
  Future<void> setOverlayFont(String font) => _channel.invokeMethod<void>(
    'setOverlayFont',
    <String, Object?>{'font': font},
  );

  @override
  Future<({String path, bool serviceRunning})?> recordSnapchatScreens(
    int seconds, {
    String app = 'snapchat',
  }) async {
    final map = await _channel.invokeMapMethod<String, Object?>(
      'recordSnapchatScreens',
      <String, Object?>{'seconds': seconds, 'app': app},
    );
    final path = map?['path'];
    if (path is! String) return null;
    return (path: path, serviceRunning: map?['service'] == true);
  }

  @override
  Future<void> setInstagramReelsBlocking(bool enabled) =>
      _channel.invokeMethod<void>(
        'setInstagramReelsBlocking',
        <String, Object?>{'enabled': enabled},
      );

  @override
  Future<void> setAppReelsBlocking(String app, bool enabled) =>
      _channel.invokeMethod<void>('setAppReelsBlocking', <String, Object?>{
        'app': app,
        'enabled': enabled,
      });

  @override
  Future<String> learnedScreensSummary() async =>
      await _channel.invokeMethod<String>('learnedScreensSummary') ?? '';

  @override
  Future<void> forgetLearnedScreens(String app) => _channel.invokeMethod<void>(
    'forgetLearnedScreens',
    <String, Object?>{'app': app},
  );

  @override
  Future<bool> snapchatServiceRunning() async {
    final running = await _channel.invokeMethod<bool>('snapchatServiceRunning');
    return running ?? false;
  }

  @override
  Future<void> reloadSnapchatRules(String? overridePath) async {
    await _channel.invokeMethod<void>('reloadSnapchatRules', <String, Object?>{
      'overridePath': overridePath,
    });
  }

  @override
  Stream<MusicState?> get musicEvents {
    return _musicEvents ??= _musicEventChannel.receiveBroadcastStream().map((
      event,
    ) {
      if (event is! Map) return null;
      return MusicState.fromMap(event.cast<Object?, Object?>());
    });
  }

  @override
  Future<MusicState?> currentMusicState() async {
    final raw = await _channel.invokeMethod<Object?>('getMusicState');
    if (raw is! Map) return null;
    return MusicState.fromMap(raw.cast<Object?, Object?>());
  }

  @override
  Future<bool> controlMusic(String action, {int? positionMs}) async {
    final arguments = <String, Object?>{'action': action};
    if (positionMs != null) arguments['positionMs'] = positionMs;
    final ok = await _channel.invokeMethod<bool>('controlMusic', arguments);
    return ok ?? false;
  }

  @override
  void endStartupReplay() => _startupEvents = null;

  @override
  Stream<String> get events {
    // ONE native subscription shared by every listener. Each
    // receiveBroadcastStream() call takes over the channel's message handler,
    // so a second one starved the first (the shell's packagesChanged never
    // arrived) and cancelling any one stopped the events for all. It starts
    // with the first listener and ends with the last. Android flushes what it
    // queued (voicePill:history, a pending phone show, ...) on that first
    // listen, and a later listener gets those from [_startupEvents].
    return _events ??= Stream<String>.multi((controller) {
      // Replay first, then live: both happen on this isolate's event loop and
      // [_platformLive] is sync, so an event is either in this snapshot or
      // delivered live after it, never both.
      final replay = _startupEvents;
      if (replay != null) replay.forEach(controller.add);
      final platform = _platformLive.stream.listen(
        controller.add,
        onError: controller.addError,
      );
      _eventListeners++;
      _native ??= _eventChannel.receiveBroadcastStream().listen(
        (event) {
          if (event == null) return;
          final name = '$event';
          final early = _startupEvents;
          if (early != null) {
            early.add(name);
            if (early.length > _startupEventsMax) early.removeAt(0);
          }
          _platformLive.add(name);
        },
        onError: _platformLive.addError,
      );
      final asl = _aslEvents.stream.listen(
        controller.add,
        onError: controller.addError,
      );
      controller.onCancel = () {
        platform.cancel();
        asl.cancel();
        if (--_eventListeners == 0) {
          _native?.cancel();
          _native = null;
        }
      };
    });
  }
}
