import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';

import '../engine/shell_test.dart' show FakePlatform;
import 'fake_process.dart';
import 'speech_server_test.dart' show FakeAudio, ServerProcess;

/// The shell test's platform plus Linux and the voice server's audio.
class _Platform extends FakePlatform implements AgentPlatform, SpeechAudioPlatform, VoiceTriggerPlatform, PhoneAskVoicePlatform {
  final voiceStates = <({bool active, bool live})>[];
  Future<String?> Function(Map<Object?, Object?> ask)? askHandler;
  @override
  Future<void> setPhoneVoiceState({required bool active, required bool live}) async => voiceStates.add((active: active, live: live));
  @override
  void setLivePhoneAskHandler(Future<String?> Function(Map<Object?, Object?> ask)? handler) => askHandler = handler;
  final triggerSet = <bool>[];
  final active = <bool>[];
  @override
  Future<void> setVoiceTrigger(bool on) async => triggerSet.add(on);
  @override
  Future<void> voiceActive(bool on) async => active.add(on);
  _Platform(this.root, this.dataDir);
  final String root;
  final String dataDir;
  final audio = FakeAudio();
  final execs = <List<String>>[];

  @override
  Future<bool> bootstrapInstalled() async => true;
  @override
  Future<String> privateDir() async => dataDir;
  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async {
    execs.add(argv);
    return AslCommand(executable: 'proot', arguments: argv, environment: const {}, workingDirectory: root);
  }

  @override
  Future<({bool ok, String text})> speech(List<String> args) async => (ok: false, text: 'not here');
  @override
  Future<void> speechStop() async {}
  @override
  Future<void> voiceReadyTone() async {}
  @override
  Future<bool> screenInteractive() async => true;
  @override
  Future<bool> agyAudio(bool on) async => true;

  @override
  Stream<Object> get speechAudioEvents => audio.speechAudioEvents;
  @override
  Future<bool> speechAudioStart() => audio.speechAudioStart();
  @override
  Future<void> speechAudioPlay(Uint8List pcm) => audio.speechAudioPlay(pcm);
  @override
  Future<bool> speechAudioOpus() => audio.speechAudioOpus();
  @override
  Future<void> speechAudioPlayOpus(Uint8List packets) => audio.speechAudioPlayOpus(packets);
  @override
  Future<void> speechAudioFlush() => audio.speechAudioFlush();
  @override
  Future<void> speechAudioStop() => audio.speechAudioStop();
}

Future<void> _settle([int ms = 10]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late Directory root;
  late Directory data;
  setUp(() {
    root = Directory.systemTemp.createTempSync('tl-arch');
    data = Directory.systemTemp.createTempSync('tl-data');
    File('${root.path}/root/.local/bin/claude').createSync(recursive: true);
    File('${root.path}/root/.claude/.credentials.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    File('${root.path}/usr/local/bin/codex').createSync(recursive: true);
    File('${root.path}/root/.local/bin/agy').createSync(recursive: true);
  });
  tearDown(() {
    root.deleteSync(recursive: true);
    data.deleteSync(recursive: true);
  });

  final fixture = File('test/agent/fixtures/claude-live.jsonl').readAsLinesSync();

  Future<(HomeAgent, _Platform, List<LogLine>, Shell, List<ServerProcess>, List<ReplyingProcess>)> make() async {
    final p = _Platform(root.path, data.path);
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    final log = <LogLine>[];
    final servers = <ServerProcess>[];
    final claudes = <ReplyingProcess>[];
    final agent = HomeAgent(
      platform: p,
      shell: shell,
      log: log.addAll,
      openTab: (c) async {},
      submit: (line) async => null,
      start: (c) async {
        if (c.arguments.first == 'ssh') return ServerProcess().also(servers.add);
        if (c.arguments.first == 'claude' && c.arguments.contains('--input-format')) {
          return ReplyingProcess(fixture).also(claudes.add);
        }
        return FakeProcess();
      },
    );
    await agent.init();
    return (agent, p, log, shell, servers, claudes);
  }

  Iterable<String> texts(List<LogLine> log) => log.map((l) => l.text);

  test('off until set up: no target, no command, no voice; settings keep what the user typed', () async {
    final (agent, _, log, shell, servers, _) = await make();
    expect(const Settings().speechServerTarget, '');
    expect(const Settings().speechServerCommand, '');
    await shell.updateSettings(shell.settings.copyWith(voiceProvider: 'server'));
    expect(agent.voiceAvailable, isFalse);
    await agent.setVoice(true);
    expect(texts(log).last, contains('set up the voice server first'));
    expect(servers, isEmpty);
    final r = await shell.run('voice server me@box.lan:2222 ~/bin/speech-server --stdio');
    expect(r.lines.single.text, contains('runs ~/bin/speech-server --stdio'));
    expect(shell.settings.speechServerTarget, 'me@box.lan:2222');
    expect(shell.settings.speechServerCommand, '~/bin/speech-server --stdio');
    expect(agent.voiceAvailable, isTrue);
    final back = Settings.fromJson(jsonDecode(jsonEncode(shell.settings.toJson())) as Map<String, Object?>);
    expect(back.speechServerTarget, 'me@box.lan:2222');
    expect((await shell.run('voice server -oProxyCommand=x cmd')).lines.single.kind, LineKind.error);
    await shell.run('voice server clear');
    expect(agent.voiceAvailable, isFalse);
  });

  test('voice on: ssh and the agent start together; what is heard goes to the agent, its words to the server', () async {
    final (agent, p, log, shell, servers, claudes) = await make();
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final on = agent.setVoice(true);
    await _settle();
    final ssh = p.execs.firstWhere((a) => a.first == 'ssh');
    expect(ssh.sublist(ssh.length - 2), ['me@box', 'speech-server']);
    // The kept-running claude warms up before the server is ready.
    expect(claudes, hasLength(1));
    expect(agent.voicePhase, VoicePhase.thinking);
    final server = servers.single;
    server.json({'type': 'ready', 'load_s': 4.8});
    await on;
    expect(agent.voicePhase, VoicePhase.listening);
    // Only the conversation shows: no connecting, status or listening lines.
    expect(texts(log), isEmpty);
    server.json({'type': 'transcript', 'text': 'run echo hi', 'end_ms': 110});
    await _settle(50);
    expect(texts(log), contains('\u{1F399} run echo hi'));
    final sent = jsonDecode(claudes.single.received.single)['message']['content'] as String;
    expect(sent, contains('[Voice mode:'));
    expect(sent, endsWith('run echo hi'));
    final said = [for (final m in server.messages) if (m['type'] == 'delta' || m['type'] == 'flush') m];
    expect(said, [
      {'type': 'delta', 'text': 'Let me check.'},
      {'type': 'flush'},
      {'type': 'delta', 'text': '\n'},
      {'type': 'delta', 'text': 'All good, it print'},
      {'type': 'delta', 'text': 'ed hi.'},
      {'type': 'flush'},
    ]);
    // The home chat shows it as usual.
    expect(texts(log), containsAllInOrder(['Let me check.', 'All good, it printed hi.']));
    expect(texts(log).where((t) => t.startsWith('  ')), isEmpty, reason: 'no tool or timing lines');
    // Typed lines go to the same voice conversation.
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'and now?'), voice: false);
    await _settle(50);
    expect(claudes.single.received, hasLength(2));
    // Off: bye, ssh ends; the kept-running claude ends with it (the home chat runs one per message).
    await agent.setVoice(false);
    await _settle(50);
    expect(server.types.last, 'bye');
    expect(server.inputClosed, isTrue);
    expect(agent.voicePhase, VoicePhase.off);
    expect(texts(log), isNot(contains('voice off')));
    expect(claudes.single.exited, isTrue);
    expect(p.audio.stopped, 1);
  });

  test('the voice button: offered only when turned on; a press turns voice on, the next one off', () async {
    final (agent, p, log, shell, servers, _) = await make();
    expect(p.triggerSet, [false]);
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    // Off: a press does nothing.
    await agent.voiceTrigger();
    expect(servers, isEmpty);
    expect(p.active, [false]); // the mic kept for it is let go
    final r = await shell.run('voice trigger on');
    expect(r.lines.single.text, contains('digital assistant'));
    await _settle();
    expect(p.triggerSet, [false, true]);
    final on = agent.voiceTrigger();
    await _settle();
    servers.single.json({'type': 'ready'});
    await on;
    expect(agent.voiceOn, isTrue);
    expect(p.active.last, isTrue);
    await agent.voiceTrigger();
    await _settle(50);
    expect(agent.voiceOn, isFalse);
    expect(servers.single.types.last, 'bye');
    expect(p.active.last, isFalse);
    await shell.run('voice trigger off');
    await _settle();
    expect(p.triggerSet, [false, true, false]);
  });

  test('phone ask while the voice server is on: asked aloud, answered by voice; off again after', () async {
    final (agent, p, log, shell, servers, _) = await make();
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final on = agent.setVoice(true);
    await _settle();
    servers.single.json({'type': 'ready'});
    await on;
    expect(p.voiceStates.last, (active: true, live: true));
    final handler = p.askHandler!;
    final answer = handler({'spoken': 'Which photo?'});
    await _settle();
    expect(servers.single.messages.last, {'type': 'say', 'text': 'Which photo?'});
    servers.single.json({'type': 'transcript', 'text': 'the first one'});
    expect(await answer, 'the first one');
    await agent.setVoice(false);
    await _settle(50);
    expect(p.voiceStates.last, (active: false, live: false));
    expect(p.askHandler, isNull);
  });

  test('ssh fails: its reason is shown and voice is off', () async {
    final (agent, _, log, shell, servers, _) = await make();
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final on = agent.setVoice(true);
    await _settle();
    servers.single.err('ssh: Could not resolve hostname box: Name or service not known');
    servers.single.exit(255);
    await on;
    expect(agent.voicePhase, VoicePhase.off);
    expect(log.last.kind, LineKind.error);
    expect(log.last.text, contains('Could not resolve hostname box'));
  });
}
