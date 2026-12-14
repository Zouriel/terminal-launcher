import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/agent_runner.dart';
import 'package:terminal_launcher/agent/process_kill.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/launcher_palette.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart' show screenEvent;
import 'package:terminal_launcher/ui/voice_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;
import '../ui/fake_shell.dart';

Future<List<int>> _waitDescendants(int pid) async {
  for (var i = 0; i < 40; i++) {
    final kids = descendantPids(pid);
    if (kids.isNotEmpty) return kids;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  return descendantPids(pid);
}

Future<void> _waitPidGone(int pid) async {
  for (var i = 0; i < 40; i++) {
    if (!isPidAlive(pid)) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

class _HostExecPlatform extends FakePlatform
    implements AgentPlatform, ApiKeyStore, VoiceTriggerPlatform {
  _HostExecPlatform(this.root);
  final Directory root;
  final String apiKey = 'sk-test-real-stop';
  final List<Map<String, Object?>> pills = [];

  @override
  Future<bool> bootstrapInstalled() async => true;

  @override
  Future<String> privateDir() async => root.path;

  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async {
    return AslCommand(
      executable: argv.first,
      arguments: argv.skip(1).toList(),
      environment: Platform.environment,
      workingDirectory: root.path,
    );
  }

  @override
  Future<bool> screenInteractive() async => true;

  @override
  Future<({bool ok, String text})> speech(List<String> args) async =>
      (ok: true, text: '');

  @override
  Future<void> speechStop() async {}

  @override
  Future<bool> agyAudio(bool on) async => false;

  @override
  Future<void> agyAudioMute(bool muted) async {}

  @override
  Future<void> voiceReadyTone() async {}

  @override
  Future<String?> getApiKey(String provider) async => apiKey;

  @override
  Future<void> setApiKey(String provider, String value) async {}

  @override
  Future<void> deleteApiKey(String provider) async {}

  @override
  Future<bool> hasApiKey(String provider) async => apiKey.isNotEmpty;

  @override
  Future<void> voiceActive(bool active) async {}

  @override
  Future<void> setVoiceTrigger(bool enabled) async {}

  @override
  Future<bool> voicePill(Map<String, Object?> state) async {
    pills.add(Map<String, Object?>.from(state));
    return true;
  }
}

void main() {
  group('killProcessTree (real OS processes)', () {
    test('kills bash and its child sleep process cleanly', () async {
      final p = await Process.start('bash', ['-c', 'sleep 60; true']);
      final kids = await _waitDescendants(p.pid);
      expect(kids, isNotEmpty, reason: 'sleep child spawned');

      await killProcessTree(p);
      await p.exitCode.timeout(const Duration(seconds: 3));
      for (final pid in [p.pid, ...kids]) {
        await _waitPidGone(pid);
        expect(isPidAlive(pid), isFalse, reason: 'pid $pid must be gone');
      }
    });

    test('escalates from ignored SIGINT to SIGTERM', () async {
      final p = await Process.start('bash', [
        '-c',
        'trap "" INT; sleep 60; true',
      ]);
      final kids = await _waitDescendants(p.pid);
      expect(kids, isNotEmpty);

      await killProcessTree(
        p,
        sigtermAfter: const Duration(milliseconds: 120),
        sigkillAfter: const Duration(milliseconds: 400),
      );
      await p.exitCode.timeout(const Duration(seconds: 3));
      for (final pid in [p.pid, ...kids]) {
        await _waitPidGone(pid);
        expect(
          isPidAlive(pid),
          isFalse,
          reason: 'pid $pid must be gone after SIGTERM',
        );
      }
    });

    test('escalates from ignored SIGINT and SIGTERM to SIGKILL', () async {
      final p = await Process.start('bash', [
        '-c',
        'trap "" INT TERM; sleep 60; true',
      ]);
      final kids = await _waitDescendants(p.pid);
      expect(kids, isNotEmpty);

      await killProcessTree(
        p,
        sigtermAfter: const Duration(milliseconds: 100),
        sigkillAfter: const Duration(milliseconds: 150),
      );
      await p.exitCode.timeout(const Duration(seconds: 3));
      for (final pid in [p.pid, ...kids]) {
        await _waitPidGone(pid);
        expect(
          isPidAlive(pid),
          isFalse,
          reason: 'pid $pid must be gone after SIGKILL',
        );
      }
    });

    test('kills a detached process group (setsid)', () async {
      final p = await Process.start('setsid', ['bash', '-c', 'sleep 60; true']);
      final kids = await _waitDescendants(p.pid);
      expect(kids, isNotEmpty);

      await killProcessTree(
        p,
        sigtermAfter: const Duration(milliseconds: 120),
        sigkillAfter: const Duration(milliseconds: 300),
      );
      await p.exitCode.timeout(const Duration(seconds: 3));
      for (final pid in [p.pid, ...kids]) {
        await _waitPidGone(pid);
        expect(
          isPidAlive(pid),
          isFalse,
          reason: 'process group member $pid must be gone',
        );
      }
    });
  });

  group('AgentRunner and HomeAgent real stop', () {
    test(
      'AgentRunner.stop kills a real long-running command and emits stopped',
      () async {
        final root = Directory.systemTemp.createTempSync('tl-stop-runner');
        addTearDown(() => root.deleteSync(recursive: true));
        final pidFile = File('${root.path}/sleep.pid');
        final runner = AgentRunner(
          exec: (argv) async => AslCommand(
            executable: argv.first,
            arguments: argv.skip(1).toList(),
            environment: Platform.environment,
            workingDirectory: root.path,
          ),
        );
        final cli = AgentCli.byName(
          'sleeper',
          custom: [
            CustomAgent(
              name: 'sleeper',
              command: 'sleep 60 & echo \$! > ${pidFile.path}; wait',
            ),
          ],
        );

        final events = <AgentEvent>[];
        final done = Completer<void>();
        runner.run(cli, 'go').listen(events.add, onDone: done.complete);

        // Wait until the real sleep process has written its PID.
        int? sleepPid;
        for (var i = 0; i < 60; i++) {
          if (pidFile.existsSync()) {
            sleepPid = int.tryParse(pidFile.readAsStringSync().trim());
            if (sleepPid != null && isPidAlive(sleepPid)) break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(sleepPid, isNotNull, reason: 'sleep command started');
        expect(isPidAlive(sleepPid!), isTrue);

        runner.stop();
        await done.future.timeout(const Duration(seconds: 5));
        await _waitPidGone(sleepPid);
        expect(
          isPidAlive(sleepPid),
          isFalse,
          reason: 'real sleep process must be killed',
        );
        expect(
          events.any(
            (e) => e.kind == AgentEventKind.error && e.text == 'stopped',
          ),
          isTrue,
        );
      },
    );

    test('HomeAgent stopTurn and voicePill:stop kill a real API bash tool sleep process and show stopped', () async {
      final root = Directory.systemTemp.createTempSync('tl-stop-api');
      addTearDown(() => root.deleteSync(recursive: true));
      final pidFile = File('${root.path}/api-sleep.pid');

      // Minimal fake Anthropic SSE server returning one bash tool_use call that runs sleep 60.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('text', 'event-stream');
        final cmd = 'sleep 60 & echo \$! > ${pidFile.path}; wait';
        final toolInput = jsonEncode({'command': cmd});
        final sse = [
          'event: message_start\ndata: {"type":"message_start","message":{"id":"m1","role":"assistant","content":[]}}\n\n',
          'event: content_block_start\ndata: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t1","name":"bash","input":{}}}\n\n',
          'event: content_block_delta\ndata: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":${jsonEncode(toolInput)}}}\n\n',
          'event: content_block_stop\ndata: {"type":"content_block_stop","index":0}\n\n',
          'event: message_delta\ndata: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}\n\n',
          'event: message_stop\ndata: {"type":"message_stop"}\n\n',
        ].join();
        req.response.write(sse);
        await req.response.close();
      });

      final platform = _HostExecPlatform(root);
      final shell = FakeShell();
      addTearDown(shell.dispose);
      await shell.updateSettings(
        Settings(
          agentBackend: 'api',
          apiProfiles: [
            ApiProfile(
              id: 'claude',
              name: 'Claude',
              baseUrl: 'http://127.0.0.1:${server.port}',
              model: 'claude-opus-5-5',
              keyName: 'anthropic',
            ),
          ],
          apiActiveProfile: 'claude',
        ),
      );
      final agent = HomeAgent(
        platform: platform,
        shell: shell,
        log: (_) {},
        openTab: (_) async {},
        submit: (_) async => null,
      );
      addTearDown(agent.dispose);
      await agent.init();

      final pillSync = VoicePillSync(
        agent: agent,
        platform: platform,
        palette: () => LauncherPalette.cocoa,
      );
      addTearDown(pillSync.dispose);

      final turnFuture = agent.handle(
        const AgentRequest(AgentRequestKind.prompt, 'wait forever'),
      );

      int? sleepPid;
      for (var i = 0; i < 80; i++) {
        if (pidFile.existsSync()) {
          sleepPid = int.tryParse(pidFile.readAsStringSync().trim());
          if (sleepPid != null && isPidAlive(sleepPid)) break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(sleepPid, isNotNull, reason: 'API bash tool spawned real sleep');
      expect(isPidAlive(sleepPid!), isTrue);
      expect(agent.busy, isTrue);
      expect(pillSync.state()['busy'], isTrue);

      // Stop via the exact same event the over-app pill STOP button emits!
      screenEvent('voicePill:stop', agent);
      await turnFuture.timeout(const Duration(seconds: 5));
      await _waitPidGone(sleepPid);
      expect(
        isPidAlive(sleepPid),
        isFalse,
        reason: 'real API tool sleep process must be killed',
      );
      expect(agent.activity.value.title, 'stopped');
      expect(agent.busy, isFalse);
      expect(pillSync.state()['busy'], isFalse);
      expect(pillSync.state()['activityTitle'], 'stopped');
    });
  });
}
