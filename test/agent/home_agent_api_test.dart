import 'dart:async';
import 'dart:io';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/home_history.dart' show logLineTime;
import 'package:terminal_launcher/core/home_notices.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart' show screenEvent;

import '../engine/shell_test.dart' show FakePlatform;

class ApiTestPlatform extends FakePlatform
    implements AgentPlatform, ApiKeyStore, CameraTaskPlatform {
  ApiTestPlatform(this.root, this.data);
  final String root, data;
  CameraShot? shot;
  var cameraOpened = 0;
  @override
  Future<CameraShot?> takePhotoTask() async {
    cameraOpened++;
    return shot;
  }

  CameraShot? galleryShot;
  var galleryOpened = 0;
  @override
  Future<CameraShot?> pickGalleryPhoto() async {
    galleryOpened++;
    return galleryShot;
  }

  String key = 'valid-key';
  @override
  Future<bool> bootstrapInstalled() async => true;
  @override
  Future<String> privateDir() async => data;
  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async =>
      AslCommand(
        executable: 'sh',
        arguments: argv,
        environment: const {},
        workingDirectory: root,
      );
  @override
  Future<String?> getApiKey(String provider) async => key;
  @override
  Future<void> setApiKey(String provider, String k) async => key = k;
  @override
  Future<void> deleteApiKey(String provider) async => key = '';
  @override
  Future<bool> hasApiKey(String provider) async => key.isNotEmpty;
  @override
  Future<void> speechStop() async {}
  @override
  Future<void> agyAudioMute(bool on) async {}
  @override
  Future<bool> agyAudio(bool on) async => true;
  @override
  Future<void> voiceReadyTone() async {}
  @override
  Future<bool> screenInteractive() async => true;
  @override
  Future<({bool ok, String text})> speech(List<String> args) async =>
      (ok: true, text: '');
}

class _Session implements ApiAgentSession {
  _Session(this.config, {this.system = '', this.answer = 'answer'});
  final String answer;
  final prompts = <String>[];
  final images = <List<String>>[];
  @override
  final ApiAgentConfig config;
  @override
  String system;
  var stopped = false, resetCount = 0;
  @override
  bool get busy => false;
  @override
  Stream<AgentEvent> run(
    String prompt, {
    bool deltas = false,
    List<String> images = const [],
  }) async* {
    prompts.add(prompt);
    this.images.add(images);
    yield const AgentEvent(AgentEventKind.tool, 'bash: echo ok');
    await Future<void>.delayed(Duration.zero);
    yield AgentEvent(AgentEventKind.text, answer);
    yield AgentEvent(AgentEventKind.done, answer);
  }

  @override
  void stop() => stopped = true;
  @override
  void reset() => resetCount++;
}

/// The phone's inbox with one message waiting (`phone inbox`).
class _InboxPlatform extends ApiTestPlatform implements AgentInboxPlatform {
  _InboxPlatform(super.root, super.data);
  final ended = Completer<List<int>>();
  @override
  void setInboxHandler(void Function()? handler) {}
  @override
  Future<List<Map<Object?, Object?>>> inboxPending() async => [
    {'id': 7, 'from': 'workhost', 'summary': 'Build done', 'need': 'Ship?'},
  ];
  @override
  Future<List<int>> inboxTurnStarted(List<int> ids) async => ids;
  @override
  Future<void> inboxTurnEnded(List<int> ids) async {
    if (!ended.isCompleted) ended.complete(ids);
  }
}

/// The API agent's profile in these tests (its key is the platform's one key).
const _claude = ApiProfile(id: 'claude', name: 'Claude', keyName: 'anthropic');

void main() {
  test('an inbox message is a turn of the API agent\'s conversation', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    final p = _InboxPlatform(root.path, data.path);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(
      shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: [_claude],
        apiActiveProfile: 'claude',
      ),
    );
    _Session? session;
    final logged = <LogLine>[];
    final notices = HomeNotices();
    final agent = HomeAgent(
      platform: p,
      shell: shell,
      log: logged.addAll,
      openTab: (_) async {},
      submit: (_) async => null,
      notices: notices,
      inboxWindow: Duration.zero,
      apiSessionFactory:
          ({
            required config,
            required shell,
            required system,
            imageReader,
          }) => session = _Session(config, system: system),
    );
    await agent.init();
    expect(await p.ended.future.timeout(const Duration(seconds: 5)), [7]);
    expect(session!.prompts.single, startsWith('[Inbox message #7 from workhost'));
    // It is a notice in the home strip, linked to its history entry.
    final notice = notices.unopened.single;
    expect(notice.kind, HomeNoticeKind.inbox);
    expect(notice.title, 'workhost: Build done');
    expect(notice.body, contains('asks: Ship?'));
    final line = logged.firstWhere((l) => l.text.startsWith('[inbox'));
    expect(notice.historyAt, logLineTime(line));
    expect(notice.historyAt, isNotNull);
    agent.dispose();
  });

  test(
    'API shell keeps a fake userland command above 30 KB for session spill',
    () async {
      final root = Directory.systemTemp.createTempSync('api-root');
      final data = Directory.systemTemp.createTempSync('api-data');
      addTearDown(() {
        root.deleteSync(recursive: true);
        data.deleteSync(recursive: true);
      });
      final platform = ApiTestPlatform(root.path, data.path);
      final shell = Shell(platform: platform, store: MemoryFileStore());
      await shell.init();
      await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
      ApiShell? apiShell;
      final agent = HomeAgent(
        platform: platform,
        shell: shell,
        log: (_) {},
        openTab: (_) async {},
        submit: (_) async => null,
        start: (_) =>
            Process.start('sh', ['-c', 'yes H | head -c 30005; printf TAIL']),
        apiSessionFactory:
            ({required config, required shell, required system, imageReader}) {
              apiShell = shell;
              return _Session(config, system: system);
            },
      );
      await agent.init();
      await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'run it'));

      final output = await apiShell!('large fake userland output');
      expect(output.length, greaterThan(30000));
      expect(output, startsWith('H'));
      expect(output, endsWith('TAIL'));
      agent.dispose();
    },
  );

  test('tapon\'s vision.json follows the active API profile (mode 600)', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    final platform = ApiTestPlatform(root.path, data.path)..key = 'sk-ant-test';
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
      apiProfiles: const [_claude],
      apiActiveProfile: 'claude',
    ));
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      log: (_) {},
      openTab: (_) async {},
      submit: (_) async => null,
    );
    addTearDown(agent.dispose);
    await agent.init();
    await agent.refresh();
    await agent.syncVision();
    final file = File('${root.path}/root/.config/terminal-launcher/vision.json');
    expect(file.readAsStringSync(), contains('"url": "https://api.anthropic.com/v1/messages"'));
    expect(file.readAsStringSync(), contains('"key": "sk-ant-test"'));
    expect(file.statSync().modeString(), 'rw-------');

    // Another profile picked: rewritten a moment later.
    await shell.updateSettings(shell.settings.copyWith(
      apiProfiles: const [
        _claude,
        ApiProfile(id: 'pc', name: 'PC', provider: 'compatible', baseUrl: 'http://pc:8081', model: 'qwen', keyName: 'anthropic'),
      ],
      apiActiveProfile: 'pc',
    ));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(file.readAsStringSync(), contains('"url": "http://pc:8081/v1/chat/completions"'));
    expect(file.readAsStringSync(), contains('"model": "qwen"'));

    // Nothing that can look: removed.
    await shell.updateSettings(shell.settings.copyWith(apiProfiles: const [], apiActiveProfile: ''));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(file.existsSync(), isFalse);
  });

  test('image task: the camera\'s photo goes to the API agent attached, its caption the prompt', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    final platform = ApiTestPlatform(root.path, data.path)
      ..shot = CameraShot.fromMap({
        'path': '/root/images/photo-20261213-090507.jpg',
        'caption': '  what plant is this?  ',
        'galleryUri': 'content://media/external/images/media/7',
      });
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
    _Session? session;
    final lines = <LogLine>[];
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      log: lines.addAll,
      openTab: (_) async {},
      submit: (_) async => null,
      apiSessionFactory: ({
        required config,
        required shell,
        required system,
        imageReader,
      }) => session = _Session(config, system: system),
    );
    await agent.init();
    expect(agent.canTakePhoto, isTrue);
    final answer = await agent.takePhoto();
    expect(platform.cameraOpened, 1);
    expect(answer, 'answer');
    expect(session!.images, [
      ['/root/images/photo-20261213-090507.jpg'],
    ]);
    expect(session!.prompts.single, startsWith('what plant is this?\n\n'));
    expect(session!.prompts.single, contains('attached above'));
    expect(lines.map((l) => l.text), contains('photo: what plant is this?'));

    // Closed without sending: nothing goes to the agent.
    platform.shot = null;
    expect(await agent.takePhoto(), isNull);
    expect(platform.cameraOpened, 2);
    expect(session!.prompts, hasLength(1));

    // The voice pill's camera button (voice is off here: the home agent answers).
    platform.shot = const CameraShot(path: '/root/images/b.jpg');
    screenEvent('voicePill:camera', agent);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(platform.cameraOpened, 3);
    expect(session!.images.last, ['/root/images/b.jpg']);
    expect(session!.prompts.last, startsWith('Look at this photo'));
    agent.dispose();
  });

  test('gallery: the picked photo goes to the agent like a camera photo, the caption its prompt', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    final platform = ApiTestPlatform(root.path, data.path)
      ..galleryShot = CameraShot(
        path: '/root/images/picked-1.jpg',
        fromGallery: true,
        file: '${root.path}/root/images/picked-1.jpg',
      );
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
    _Session? session;
    final lines = <LogLine>[];
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      log: lines.addAll,
      openTab: (_) async {},
      submit: (_) async => null,
      apiSessionFactory: ({
        required config,
        required shell,
        required system,
        imageReader,
      }) => session = _Session(config, system: system),
    );
    await agent.init();
    // What the camera button's "Choose from gallery" does: pick, caption, send.
    final picked = await agent.pickGalleryPhoto();
    expect(platform.galleryOpened, 1);
    expect(picked!.path, '/root/images/picked-1.jpg');
    expect(picked.file, '${root.path}/root/images/picked-1.jpg');
    expect(picked.caption, '');
    final answer = await agent.sendPhoto(picked.withCaption('  how old is this receipt? '));
    expect(answer, 'answer');
    expect(session!.images.single, ['/root/images/picked-1.jpg']);
    expect(session!.prompts.single, startsWith('how old is this receipt?\n\n'));
    expect(session!.prompts.single, contains('Photo from the phone gallery, attached above'));
    expect(lines.map((l) => l.text), contains('photo: how old is this receipt?'));

    // No caption: just the photo, still with an instruction.
    await agent.sendPhoto(picked.withCaption(''));
    expect(session!.images.last, ['/root/images/picked-1.jpg']);
    expect(session!.prompts.last, startsWith('Look at this photo from my phone gallery'));

    // Closed picker: nothing is sent.
    platform.galleryShot = null;
    expect(await agent.pickGalleryPhoto(), isNull);
    expect(session!.prompts, hasLength(2));
    agent.dispose();
  });

  test('gallery: a terminal agent is told the gallery photo\'s path and to view it', () {
    const shot = CameraShot(path: '/root/images/picked-2.jpg', caption: 'translate this', fromGallery: true);
    final cli = HomeAgent.photoPrompt(shot, attached: false);
    expect(cli, startsWith('translate this\n\n[I picked a photo from the phone gallery: /root/images/picked-2.jpg.'));
    expect(cli, contains('View that image file'));
  });

  test(
    'image task: a terminal agent is told the path and to view the image',
    () {
      const shot = CameraShot(
        path: '/root/images/photo-1.jpg',
        caption: 'read the receipt total',
      );
      final cli = HomeAgent.photoPrompt(shot, attached: false);
      expect(cli, startsWith('read the receipt total\n\n'));
      expect(cli, contains('/root/images/photo-1.jpg'));
      expect(cli, contains('View that image file'));
      final api = HomeAgent.photoPrompt(shot, attached: true);
      expect(api, contains('attached above'));
      expect(api, contains('/root/images/photo-1.jpg'));
      // No caption: still an instruction.
      expect(
        HomeAgent.photoPrompt(
          const CameraShot(path: '/p.jpg'),
          attached: false,
        ),
        startsWith('Look at this photo'),
      );
      expect(CameraShot.fromMap({'path': ''}), isNull);
      expect(CameraShot.fromMap('nope'), isNull);
      expect(CameraShot.fromMap({'path': '/a.jpg'})!.caption, '');
    },
  );

  test('API home route forwards events, stop and reset', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    final platform = ApiTestPlatform(root.path, data.path);
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
    _Session? session;
    final lines = <LogLine>[];
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      log: lines.addAll,
      openTab: (_) async {},
      submit: (_) async => null,
      apiSessionFactory: ({
        required config,
        required shell,
        required system,
        imageReader,
      }) => session = _Session(config, system: system),
    );
    await agent.init();
    await agent.handle(
      const AgentRequest(AgentRequestKind.prompt, 'say hello'),
    );
    expect(lines.any((line) => line.text == 'answer'), isTrue);
    expect(session, isNotNull);
    await agent.handle(const AgentRequest(AgentRequestKind.stop));
    await agent.handle(const AgentRequest(AgentRequestKind.reset));
    expect(session!.resetCount, 1);
    agent.dispose();
  });

  test('API agent: tool and done reach the activity, a trailing question mark does not need you, key never logged', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    final platform = ApiTestPlatform(root.path, data.path)
      ..key = '  secret-made-up-key  ';
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
    final sessions = <_Session>[];
    var answer = 'all done';
    final lines = <LogLine>[];
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      log: lines.addAll,
      openTab: (_) async {},
      submit: (_) async => null,
      apiSessionFactory:
          ({required config, required shell, required system, imageReader}) {
            final s = _Session(config, system: system, answer: answer);
            sessions.add(s);
            return s;
          },
    );
    await agent.init();
    final states = <ActivityState>[];
    agent.activity.addListener(() => states.add(agent.activity.value.state));
    await agent.handle(
      const AgentRequest(AgentRequestKind.prompt, 'list files'),
    );
    expect(states, contains(ActivityState.running));
    expect(agent.activity.value.state, ActivityState.done);
    expect(sessions.single.config.apiKey, 'secret-made-up-key');
    expect(sessions.single.config.effectiveModel, 'claude-opus-5-5');
    expect(sessions.single.prompts, ['list files']);
    // Same config: the conversation is kept.
    answer = 'Shall I delete the old ones?';
    sessions.single.prompts.clear();
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'clean up'));
    expect(sessions, hasLength(1));
    // The fake was built with the first answer; a new session would change it.
    // A changed model makes a new session.
    await shell.updateSettings(
      shell.settings.copyWith(
        apiProfiles: [_claude.copyWith(model: 'claude-sonnet-5-5')],
      ),
    );
    await agent.handle(
      const AgentRequest(AgentRequestKind.prompt, 'Is it ok?'),
    );
    expect(sessions, hasLength(2));
    expect(sessions.last.config.effectiveModel, 'claude-sonnet-5-5');
    expect(agent.activity.value.state, ActivityState.done);
    expect(
      lines.map((l) => l.text).join('\n'),
      isNot(contains('secret-made-up-key')),
    );
    agent.dispose();
  });

  test('API agent without a key says where to add it', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    final platform = ApiTestPlatform(root.path, data.path)..key = '';
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
    var built = 0;
    final lines = <LogLine>[];
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      log: lines.addAll,
      openTab: (_) async {},
      submit: (_) async => null,
      apiSessionFactory:
          ({required config, required shell, required system, imageReader}) {
            built++;
            return _Session(config, system: system);
          },
    );
    await agent.init();
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'hello'));
    expect(built, 0);
    expect(
      lines.any(
        (l) =>
            l.text.contains('no API key') &&
            l.text.contains('long press the home screen, agent'),
      ),
      isTrue,
    );
    agent.dispose();
  });

  test('cold start: no "not logged in" line while the active API profile works; '
      'its missing key is what gets warned', () async {
    for (final key in ['valid-key', '']) {
      final root = Directory.systemTemp.createTempSync('api-root');
      final data = Directory.systemTemp.createTempSync('api-data');
      addTearDown(() {
        root.deleteSync(recursive: true);
        data.deleteSync(recursive: true);
      });
      // Every CLI agent installed, none logged in.
      for (final bin in [
        'root/.local/bin/claude',
        'usr/local/bin/codex',
        'root/.local/bin/agy',
      ]) {
        File('${root.path}/$bin').createSync(recursive: true);
      }
      final platform = ApiTestPlatform(root.path, data.path)..key = key;
      final shell = Shell(platform: platform, store: MemoryFileStore());
      await shell.init();
      await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
      final lines = <LogLine>[];
      final agent = HomeAgent(
        platform: platform,
        shell: shell,
        log: lines.addAll,
        openTab: (_) async {},
        submit: (_) async => null,
        apiSessionFactory:
            ({required config, required shell, required system, imageReader}) =>
                _Session(config, system: system),
      );
      await agent.init();
      await pumpEventQueue();
      expect(
        lines.where((l) => l.text.contains('not logged in')),
        isEmpty,
        reason: 'CLI logins do not matter to the API agent (key: "$key")',
      );
      final errors = lines.where((l) => l.kind == LineKind.error).toList();
      if (key.isEmpty) {
        expect(errors, hasLength(1));
        expect(errors.single.text, contains('API agent (Claude): no API key'));
      } else {
        expect(errors, isEmpty);
        expect(await agent.credentialProblem(), isNull);
      }
      agent.dispose();
    }
  });

  test('task refinement API session receives an image reader', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    final tasks = Directory.systemTemp.createTempSync('task-images');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
      tasks.deleteSync(recursive: true);
    });
    final platform = ApiTestPlatform(root.path, data.path);
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
    ApiImageReader? reader;
    _Session? session;
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      tasksDirOverride: tasks.path,
      log: (_) {},
      openTab: (_) async {},
      submit: (_) async => null,
      apiSessionFactory:
          ({required config, required shell, required system, imageReader}) {
            reader = imageReader;
            return session = _Session(
              config,
              system: system,
              answer: '1. Tap Send (`phone screen tap 12 34`) (screenshot: /root/tasks/send/step-1.jpg).',
            );
          },
    );
    await agent.init();
    await agent.finishTaskRecording({
      'slug': 'send',
      'taskName': 'Send',
      'jsonl':
          '{"type":"touch_tap","x":12,"y":34,"shot":"~/tasks/send/step-1.jpg"}',
    });
    expect(reader, isNotNull);
    expect(session!.prompts.single, contains('/root/tasks/send/step-1.jpg'));
    agent.dispose();
  });

  test('round 8: API session reads userland context files and refreshes system in place on file or setting change', () async {
    final root = Directory.systemTemp.createTempSync('api-root');
    final data = Directory.systemTemp.createTempSync('api-data');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
    });
    File write(String rel, String text) {
      final f = File('${root.path}$rel');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(text);
      return f;
    }

    write('/usr/share/terminal-launcher/rules.md', 'R8 RULES');
    write('/usr/share/terminal-launcher/skills/phone/SKILL.md', 'R8 SKILL');
    write('/root/AGENTS.md', 'MY AGENTS');
    write('/root/memory/about-me.md', 'MY MEMORY');
    final lesson = write('/root/phone-lessons/demo.md', 'STEP ONE');

    final platform = ApiTestPlatform(root.path, data.path);
    final shell = Shell(platform: platform, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: const [_claude],
        apiActiveProfile: 'claude',
      ));
    final sessions = <_Session>[];
    final agent = HomeAgent(
      platform: platform,
      shell: shell,
      log: (_) {},
      openTab: (_) async {},
      submit: (_) async => null,
      apiSessionFactory:
          ({required config, required shell, required system, imageReader}) {
            final s = _Session(config, system: system);
            sessions.add(s);
            return s;
          },
    );
    await agent.init();
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'first'));
    expect(sessions, hasLength(1));
    expect(sessions.single.system, contains('MY AGENTS'));
    expect(sessions.single.system, contains('MY MEMORY'));
    expect(sessions.single.system, contains('STEP ONE'));
    expect(sessions.single.system, isNot(contains(askBeforeActingNote)));

    // Updating a lesson file updates system in place without recreating the session.
    lesson.writeAsStringSync('STEP TWO');
    lesson.setLastModifiedSync(
      lesson.lastModifiedSync().add(const Duration(seconds: 2)),
    );
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'second'));
    expect(
      sessions,
      hasLength(1),
      reason: 'conversation is kept when files change',
    );
    expect(sessions.single.system, contains('STEP TWO'));

    // Toggling askBeforeActing updates system in place too.
    await shell.updateSettings(shell.settings.copyWith(askBeforeActing: true));
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'third'));
    expect(sessions, hasLength(1));
    expect(sessions.single.system, contains(askBeforeActingNote));
    agent.dispose();
  });
}
