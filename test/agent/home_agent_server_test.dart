import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart' show screenEvent;
import 'package:terminal_launcher/ui/launcher_palette.dart';
import 'package:terminal_launcher/ui/voice_ui.dart';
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
  final pills = <Map<String, Object?>>[];
  @override
  Future<bool> voicePill(Map<String, Object?> state) async {
    pills.add(state);
    return true;
  }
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
  Future<void> agyAudioMute(bool on) async {}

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

  Future<(HomeAgent, _Platform, List<LogLine>, Shell, List<ServerProcess>, List<ReplyingProcess>)> make({Process? Function(List<String> argv)? process}) async {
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
        final own = process?.call(c.arguments);
        if (own != null) return own;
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
    expect(agent.voicePhase, VoicePhase.connecting);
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
    // Mic tap: the server is told to mute (it hears silence); the session stays.
    await agent.setMuted(true);
    expect(server.messages.last, {'type': 'mute', 'on': true});
    expect(agent.voiceOn, isTrue);
    await agent.setMuted(false);
    expect(server.messages.last, {'type': 'mute', 'on': false});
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

  Future<ServerProcess> serverOn(HomeAgent agent, Shell shell, List<ServerProcess> servers) async {
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final on = agent.setVoice(true);
    await _settle();
    servers.single.json({'type': 'ready'});
    await on;
    return servers.single;
  }

  List<Map<String, Object?>> voiced(ServerProcess server) =>
      [for (final m in server.messages) if (m['type'] == 'delta' || m['type'] == 'flush' || m['type'] == 'say') m];

  test('"..., over" through the voice server: taken off, nothing of the turn spoken, voice off after it', () async {
    final (agent, _, log, shell, servers, claudes) = await make();
    final server = await serverOn(agent, shell, servers);
    server.json({'type': 'transcript', 'text': 'run echo hi, over'});
    for (var i = 0; i < 100 && agent.voiceOn; i++) {
      await _settle(10);
    }
    expect(agent.voiceOn, isFalse);
    final sent = jsonDecode(claudes.single.received.single)['message']['content'] as String;
    expect(sent, endsWith('run echo hi'));
    expect(sent, isNot(contains('over')));
    expect(voiced(server), isEmpty, reason: 'the reply is shown, not spoken');
    expect(server.types.last, 'bye');
    expect(texts(log), containsAllInOrder(['All good, it printed hi.', 'voice off ("over")']));
  });

  test('voice server: something new said before the "over" turn is done keeps voice on', () async {
    final (agent, _, log, shell, servers, claudes) = await make();
    final server = await serverOn(agent, shell, servers);
    server.json({'type': 'transcript', 'text': 'run echo hi, over'});
    server.json({'type': 'transcript', 'text': 'and the date'});
    for (var i = 0; i < 100 && claudes.single.received.length < 2; i++) {
      await _settle(10);
    }
    await _settle(100);
    expect(agent.voiceOn, isTrue);
    expect(claudes.single.received, hasLength(2));
    expect(texts(log), isNot(contains('voice off ("over")')));
    expect(voiced(server), isNotEmpty, reason: 'the second turn is spoken as usual');
    await agent.setVoice(false);
  });

  test('phone voice off from the agent during a voice server turn: bye at once, the turn still read to the end', () async {
    final live = LiveFakeProcess();
    final (agent, _, log, shell, servers, _) =
        await make(process: (a) => a.first == 'claude' && a.contains('--input-format') ? live : null);
    final server = await serverOn(agent, shell, servers);
    live.out('{"type":"system","subtype":"init","session_id":"home-session"}\n');
    await _settle();
    expect(await agent.agentVoice('status'), 'on');
    server.json({'type': 'transcript', 'text': 'call mom'});
    await _settle(50);
    // Mid-turn the agent runs `phone voice off` (then it would place the call).
    expect(await agent.agentVoice('off'), 'voice off');
    expect(agent.voiceOn, isFalse);
    expect(server.types, contains('bye'));
    expect(await agent.agentVoice('status'), 'off');
    expect(await agent.agentVoice('off'), 'voice is off');
    live.out('{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Calling mom."}}}\n'
        '{"type":"result","subtype":"success","session_id":"home-session","result":"Calling mom."}\n');
    await _settle(100);
    expect(texts(log), containsAllInOrder(['voice off (asked by the agent)', 'Calling mom.']));
    expect(voiced(server), isEmpty, reason: 'nothing more goes to the server after bye');
    agent.dispose();
  });

  test('the voice pill over other apps follows the SSH voice: phases, mute keeps the call, its buttons work, end takes it down', () async {
    final (agent, p, _, shell, servers, _) = await make();
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final pill = VoicePillSync(agent: agent, platform: p, palette: () => LauncherPalette.cocoa);
    pill.sync();
    expect(p.pills, isEmpty, reason: 'nothing while voice stays off');
    final on = agent.setVoice(true);
    await _settle();
    expect(p.pills.last['on'], isTrue);
    expect(p.pills.last['phase'], 'connecting');
    expect(p.pills.last['tone'], VoiceColours.connecting.toARGB32());
    expect(p.pills.last['surface'], LauncherPalette.cocoa.raised.toARGB32());
    final server = servers.single;
    server.json({'type': 'ready', 'load_s': 1});
    await on;
    expect(p.pills.last['phase'], 'listening');
    final before = p.pills.length;
    pill.sync();
    pill.sync();
    expect(p.pills, hasLength(before), reason: 'sent only on a change');

    // The pill's mute button: muted, the ssh call stays up and the server is told.
    screenEvent('voicePill:mute', agent);
    await _settle();
    expect(agent.voiceMuted, isTrue);
    expect(p.pills.last['muted'], isTrue);
    expect(p.pills.last['tone'], VoiceColours.muted.toARGB32());
    expect(server.messages.last, {'type': 'mute', 'on': true});
    expect(server.inputClosed, isFalse);
    expect(server.types, isNot(contains('bye')));
    expect(agent.voiceOn, isTrue);
    // Again: unmuted.
    screenEvent('voicePill:mute', agent);
    await _settle();
    expect(agent.voiceMuted, isFalse);
    expect(p.pills.last['muted'], isFalse);
    expect(server.messages.last, {'type': 'mute', 'on': false});

    // Hold-to-end on the pill: voice ends (bye, ssh closed) and the pill is told off.
    screenEvent('voicePill:end', agent);
    await _settle(50);
    expect(server.types.last, 'bye');
    expect(server.inputClosed, isTrue);
    expect(agent.voiceOn, isFalse);
    expect(p.pills.last['on'], isFalse);
    // A late end from the pill with voice already off does nothing.
    final n = server.messages.length;
    screenEvent('voicePill:end', agent);
    await _settle();
    expect(server.messages, hasLength(n));
    expect(servers, hasLength(1), reason: 'no new call');
    pill.dispose();
    expect(p.pills.last['on'], isFalse);
  });

  test('the side button with the screen on summons the pill ready (voice off); put away it goes; voice takes it over', () async {
    final (agent, p, _, shell, servers, _) = await make();
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final pill = VoicePillSync(agent: agent, platform: p, palette: () => LauncherPalette.cocoa);
    pill.sync();
    expect(p.pills, isEmpty, reason: 'nothing while the pill stays down');

    // Summoned: up, ready, voice off, in the theme's colours.
    pill.summon();
    expect(pill.ready, isTrue);
    expect(p.pills.last['ready'], isTrue);
    expect(p.pills.last['on'], isFalse);
    expect(p.pills.last['surface'], LauncherPalette.cocoa.raised.toARGB32());
    final n = p.pills.length;
    pill.sync();
    pill.summon();
    expect(p.pills, hasLength(n), reason: 'sent only on a change');
    expect(agent.voiceOn, isFalse, reason: 'the press never starts voice by itself');

    // Put away (its close, a tap outside, home again, screen off): the platform is told once.
    pill.dismissReady();
    expect(pill.ready, isFalse);
    expect(p.pills.last['ready'], isFalse);
    expect(p.pills.last['on'], isFalse);
    final m = p.pills.length;
    pill.dismissReady();
    pill.sync();
    expect(p.pills, hasLength(m));

    // Summoned again, then its mic: ready gives way quietly (no take-down in
    // between) and voice on is the voice pill as ever.
    pill.summon();
    final k = p.pills.length;
    pill.readyGivesWayToVoice();
    expect(p.pills, hasLength(k), reason: 'no message while voice comes on');
    final on = agent.setVoice(true);
    await _settle();
    expect(p.pills.last['on'], isTrue);
    expect(p.pills.last['ready'], isFalse);
    servers.single.json({'type': 'ready', 'load_s': 1});
    await on;
    // A press with voice on doesn't make it ready (the voice pill is up already).
    pill.summon();
    expect(pill.ready, isFalse);
    expect(p.pills.last['ready'], isFalse);
    await agent.setVoice(false);
    await _settle(50);
    expect(p.pills.last['on'], isFalse);
    expect(p.pills.last['ready'], isFalse, reason: 'voice ending never leaves a ready pill behind');
    pill.dispose();
  });

  test('the pill goes when its owner goes while voice is on', () async {
    final (agent, p, _, shell, servers, _) = await make();
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final pill = VoicePillSync(agent: agent, platform: p, palette: () => LauncherPalette.cocoa);
    final on = agent.setVoice(true);
    await _settle();
    servers.single.json({'type': 'ready'});
    await on;
    expect(p.pills.last['on'], isTrue);
    pill.dispose();
    expect(p.pills.last, {'on': false});
    // Disposed: later changes send nothing.
    final n = p.pills.length;
    await agent.setMuted(true);
    expect(p.pills, hasLength(n));
    await agent.setVoice(false);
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

  List<Map<String, Object?>> spoken(ServerProcess s) => [
        for (final m in s.messages)
          if (m['type'] == 'delta' || m['type'] == 'flush') m,
      ];
  List<Object?> says(ServerProcess s) => [for (final m in s.messages) if (m['type'] == 'say') m['text']];
  Future<void> until(bool Function() ok, {int tries = 400}) async {
    for (var i = 0; i < tries && !ok(); i++) {
      await _settle(5);
    }
  }

  void login(String name) {
    final (bin, cred) = switch (name) {
      'codex' => ('usr/local/bin/codex', 'root/.codex/auth.json'),
      'agy' => ('root/.local/bin/agy', 'root/.gemini/antigravity-cli/antigravity-oauth-token'),
      _ => ('root/.grok/bin/grok', 'root/.grok/auth.json'),
    };
    File('${root.path}/$bin').createSync(recursive: true);
    File('${root.path}/$cred')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
  }

  /// Voice on with the SSH server, which says it is ready at once.
  Future<ServerProcess> voiceOn(HomeAgent agent, Shell shell, List<ServerProcess> servers) async {
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final n = servers.length;
    final on = agent.setVoice(true);
    await until(() => servers.length > n);
    servers.last.json({'type': 'ready'});
    await on;
    expect(agent.voicePhase, VoicePhase.listening);
    return servers.last;
  }

  /// The JSON-RPC requests written to grok so far.
  List<Map<String, Object?>> requests(LiveFakeProcess p) => [
        for (final l in const LineSplitter().convert(p.typed))
          if (l.trim().isNotEmpty) (jsonDecode(l) as Map).cast<String, Object?>(),
      ];
  Future<Map<String, Object?>> request(LiveFakeProcess p, String method, {int count = 1}) async {
    await until(() => requests(p).where((r) => r['method'] == method).length >= count);
    final r = requests(p).where((r) => r['method'] == method).toList();
    expect(r.length, greaterThanOrEqualTo(count), reason: 'grok was sent $method');
    return r[count - 1];
  }

  String chunk(String sid, String t) => jsonEncode({
        'jsonrpc': '2.0',
        'method': 'session/update',
        'params': {
          'sessionId': sid,
          'update': {
            'sessionUpdate': 'agent_message_chunk',
            'content': {'type': 'text', 'text': t},
          },
        },
      });
  String note(String sid, Map<String, Object?> update) =>
      jsonEncode({'jsonrpc': '2.0', 'method': '_x.ai/session_notification', 'params': {'sessionId': sid, 'update': update}});

  test('mute keeps the SSH call; voice off while muted ends cleanly; voice on again starts unmuted', () async {
    final (agent, p, log, shell, servers, _) = await make();
    final server = await voiceOn(agent, shell, servers);
    await agent.setMuted(true);
    expect(agent.voiceMuted, isTrue);
    expect(agent.voiceOn, isTrue);
    expect(server.messages.where((m) => m['type'] == 'mute'), [
      {'type': 'mute', 'on': true},
    ]);
    expect(server.inputClosed, isFalse);
    expect(server.types, isNot(contains('bye')));
    expect(server.killed, isEmpty);
    p.audio.events.add(Uint8List.fromList([1, 2, 3, 4]));
    await _settle();
    expect(server.mic.last, [0, 0, 0, 0]);
    // Off while muted: bye, ssh closed, nothing left muted, no error.
    await agent.setVoice(false);
    await _settle(50);
    expect(server.types.last, 'bye');
    expect(server.inputClosed, isTrue);
    expect(agent.voiceOn, isFalse);
    expect(agent.voiceMuted, isFalse);
    expect(agent.voicePhase, VoicePhase.off);
    expect(p.audio.stopped, 1);
    expect(log.where((l) => l.kind == LineKind.error), isEmpty);
    // On again: a new call that is not muted.
    final again = await voiceOn(agent, shell, servers);
    expect(servers, hasLength(2));
    expect(agent.voiceMuted, isFalse);
    expect(again.types, isNot(contains('mute')));
    p.audio.events.add(Uint8List.fromList([5, 6, 7, 8]));
    await _settle();
    expect(again.mic.last, [5, 6, 7, 8]);
    await agent.setVoice(false);
    agent.dispose();
  });

  test('kept-running claude says something by itself between turns: its pieces are joined and said while voice is on', () async {
    final live = LiveFakeProcess();
    final (agent, _, log, shell, servers, _) =
        await make(process: (a) => a.first == 'claude' && a.contains('--input-format') ? live : null);
    final server = await voiceOn(agent, shell, servers);
    live.out('{"type":"system","subtype":"init","session_id":"home-session"}\n');
    await _settle();
    // No turn under way: what it says goes to the runner's `later`. The result
    // carries no text, so what is said can only come from the joined pieces.
    live.out('{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Your build "}}}\n'
        '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"passed."}}}\n'
        '{"type":"result","subtype":"success","session_id":"home-session","result":""}\n');
    await until(() => says(server).isNotEmpty);
    expect(says(server), ['Your build passed.']);
    expect(spoken(server), isEmpty, reason: 'said whole, not as an answer to a turn');
    expect(texts(log), contains('Your build passed.'));
    await agent.setVoice(false);
    agent.dispose();
  });

  test('voice states from the real server and agent events: listening, you speaking, thinking, tools, speaking, muted, each its own colour on the line and the pill', () async {
    final claudes = <LiveFakeProcess>[];
    final (agent, p, _, shell, servers, _) = await make(
      process: (a) => a.first == 'claude' && a.contains('--input-format') ? LiveFakeProcess().also(claudes.add) : null,
    );
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final pill = VoicePillSync(agent: agent, platform: p, palette: () => LauncherPalette.cocoa);
    // What the rail line and the pill show now.
    String shown() => voiceLabel(agent.voicePhase, muted: agent.voiceMuted, working: voiceWorking(agent));
    final on = agent.setVoice(true);
    await until(() => servers.isNotEmpty);
    final server = servers.single;
    server.json({'type': 'ready'});
    await on;
    expect(shown(), 'listening');
    expect(p.pills.last['label'], 'listening');
    final lines = File('test/agent/fixtures/claude-live.jsonl').readAsLinesSync();

    // The server's voice detector hears the user: "you're speaking".
    server.json({'type': 'speech'});
    await _settle();
    expect(agent.voicePhase, VoicePhase.hearing);
    expect(p.pills.last['label'], "you're speaking");
    expect(p.pills.last['tone'], VoiceColours.hearing.toARGB32());
    // Not speech after all (another voice): listening again.
    server.json({'type': 'ignored', 'reason': 'other_voice'});
    await _settle();
    expect(shown(), 'listening');

    // Speech, then its transcript: the agent thinks, then runs a tool.
    server.json({'type': 'speech'});
    await _settle();
    expect(shown(), "you're speaking");
    server.json({'type': 'transcript', 'text': 'run echo hi'});
    await until(() => claudes.isNotEmpty && claudes.single.typed.contains('run echo hi'));
    expect(claudes.single.typed, contains('run echo hi'));
    expect(shown(), 'thinking');
    expect(p.pills.last['tone'], VoiceColours.thinking.toARGB32());
    final toolAt = lines.indexWhere((l) => l.contains('"type": "assistant"') && l.contains('"content": [{"type": "tool_use"'));
    expect(toolAt, greaterThan(4));
    claudes.single.out('${lines.sublist(0, toolAt + 1).join('\n')}\n');
    await until(() => shown() == 'working');
    expect(shown(), 'working');
    expect(p.pills.last['label'], 'working');
    expect(p.pills.last['tone'], VoiceColours.working.toARGB32());
    // The tool is done and the answer comes: thinking, then speaking while it plays.
    claudes.single.out('${lines.sublist(toolAt + 1).join('\n')}\n');
    await until(() => !agent.busy);
    p.audio.events.add(true);
    await _settle();
    expect(shown(), 'speaking');
    expect(p.pills.last['tone'], VoiceColours.speakingPink.toARGB32());
    // The user's speech while the answer plays is not "you're speaking" (echo / barge is the server's call).
    server.json({'type': 'speech'});
    await _settle();
    expect(shown(), 'speaking');
    p.audio.events.add(false);
    await _settle();
    expect(shown(), 'listening');
    // Talking over the answer (a barge): playback stops and it shows the user speaking.
    p.audio.events.add(true);
    await _settle();
    expect(shown(), 'speaking');
    server.json({'type': 'barge'});
    await _settle();
    p.audio.events.add(false);
    await _settle();
    expect(shown(), "you're speaking");
    server.json({'type': 'ignored', 'reason': 'other_voice'});
    await _settle();
    expect(shown(), 'listening');

    // Muted: grey, and speech the server reports is not shown as the user's.
    await agent.setMuted(true);
    server.json({'type': 'speech'});
    await _settle();
    expect(shown(), 'muted');
    expect(p.pills.last['tone'], VoiceColours.muted.toARGB32());
    await agent.setMuted(false);
    expect(shown(), 'listening');

    // Every state the pill was sent had its own colour.
    final tones = <String, int>{for (final m in p.pills) if (m['on'] == true) m['label'] as String: m['tone'] as int};
    expect(tones.keys, containsAll(['listening', "you're speaking", 'thinking', 'working', 'speaking', 'muted']));
    expect(tones.values.toSet(), hasLength(tones.length));
    await agent.setVoice(false);
    pill.dispose();
    agent.dispose();
  });

  test('grok helpers: a report is said while voice is on; with voice off the helper is kept and its report only shown', () async {
    login('grok');
    final groks = <LiveFakeProcess>[];
    final (agent, _, log, shell, servers, _) = await make(
      process: (a) => a.first == 'grok' && a.contains('stdio') ? LiveFakeProcess().also(groks.add) : null,
    );
    await shell.run('agent use grok');
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final on = agent.setVoice(true);
    await until(() => groks.isNotEmpty && servers.isNotEmpty);
    final g = groks.single;
    await request(g, 'session/new');
    g.out('{"jsonrpc":"2.0","id":"init","result":{}}\n{"jsonrpc":"2.0","id":"new","result":{"sessionId":"g1"}}\n');
    final server = servers.single;
    server.json({'type': 'ready'});
    await on;
    server.json({'type': 'transcript', 'text': 'check my mail and back up my photos'});
    final prompt = await request(g, 'session/prompt');
    expect(((prompt['params'] as Map)['prompt'] as List).single['text'], contains('back up my photos'));
    // It hands both jobs to helpers and ends its turn.
    g.out('${note('g1', {'sessionUpdate': 'subagent_spawned', 'subagent_id': 'h1'})}\n'
        '${note('g1', {'sessionUpdate': 'subagent_spawned', 'subagent_id': 'h2'})}\n'
        '${chunk('g1', 'Two helpers are on it.')}\n${note('g1', {'sessionUpdate': 'turn_completed'})}\n'
        '{"jsonrpc":"2.0","id":"${prompt['id']}","result":{"stopReason":"end_turn"}}\n');
    await until(() => spoken(server).isNotEmpty && spoken(server).last['type'] == 'flush');
    expect(voiced(server), [
      {'type': 'delta', 'text': 'Two helpers are on it.'},
      {'type': 'flush'},
    ]);
    // Listening again with two helpers at work: the line shows helper work.
    await until(() => agent.helpers == 2);
    expect(agent.helpers, 2);
    expect(agent.voicePhase, VoicePhase.listening);
    expect(voiceWorking(agent), isTrue);
    expect(voiceLabel(agent.voicePhase, working: voiceWorking(agent)), 'helper working');
    // The mail helper reports back by itself: said aloud (its own chatter is not).
    g.out('${chunk('h1', 'helper chatter')}\n${note('g1', {'sessionUpdate': 'subagent_finished', 'subagent_id': 'h1'})}\n'
        '${chunk('g1', 'You have two ')}\n${chunk('g1', 'important emails.')}\n${note('g1', {'sessionUpdate': 'turn_completed'})}\n');
    await until(() => says(server).isNotEmpty);
    expect(says(server), ['You have two important emails.']);
    expect(texts(log), contains('You have two important emails.'));
    expect(texts(log).join('\n'), isNot(contains('helper chatter')));
    // Voice off: the photo helper is still at work, so grok is kept.
    await agent.setVoice(false);
    await _settle(50);
    expect(server.types.last, 'bye');
    final sent = server.messages.length;
    g.out('${note('g1', {'sessionUpdate': 'subagent_finished', 'subagent_id': 'h2'})}\n'
        '${chunk('g1', 'Your photos are backed up.')}\n${note('g1', {'sessionUpdate': 'turn_completed'})}\n');
    await until(() => texts(log).contains('Your photos are backed up.'));
    // Shown in the home chat (so grok was still heard), but nothing is spoken.
    expect(texts(log), contains('Your photos are backed up.'));
    expect(server.messages, hasLength(sent));
    expect(servers, hasLength(1), reason: 'no new call for it');
    expect(agent.voiceOn, isFalse);
    agent.dispose();
  });

  testWidgets('a saved conversation that never reopens: the voice turn starts a new one and the answer is still spoken', (tester) async {
    final made = await tester.runAsync(() async {
      login('codex');
      File('${data.path}/agent.json').writeAsStringSync(jsonEncode({
        'sessions': {'codex': 'stale-thread'},
      }));
      final codex = <List<String>>[];
      final r = await make(process: (a) {
        if (a.first != 'codex') return null;
        codex.add(a);
        // Reopening the saved thread hangs for good (until killed).
        if (a.contains('resume')) return _Stuck();
        return FakeProcess(stdoutLines: File('test/agent/fixtures/codex.jsonl').readAsLinesSync());
      });
      await r.$4.run('agent use codex');
      await r.$4.run('voice server me@box speech-server');
      await r.$4.run('voice provider server');
      return (r, codex);
    });
    final ((agent, _, log, _, servers, _), codex) = made!;
    final on = agent.setVoice(true);
    for (var i = 0; i < 20 && servers.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    final server = servers.single;
    server.json({'type': 'ready'});
    await tester.pump(const Duration(milliseconds: 10));
    await on;
    server.json({'type': 'transcript', 'text': 'run echo hi'});
    await tester.pump(const Duration(milliseconds: 10));
    expect(codex, hasLength(1));
    expect(codex.single, containsAllInOrder(['resume', 'stale-thread']));
    expect(voiced(server), isEmpty);
    // The reopen limit (60 s) passes: stopped, and a new conversation answers.
    await tester.pump(const Duration(seconds: 61));
    for (var i = 0; i < 20 && (spoken(server).length < 4); i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(codex, hasLength(2));
    expect(codex.last, isNot(contains('resume')));
    expect(codex.last.last, endsWith('run echo hi'));
    expect(voiced(server), [
      {'type': 'delta', 'text': 'I’ll run that command now.'},
      {'type': 'flush'},
      {'type': 'delta', 'text': 'done'},
      {'type': 'flush'},
    ]);
    expect(says(server).where((t) => '$t'.startsWith('Sorry')), isEmpty, reason: 'the failed reopen is not said');
    expect(log.where((l) => l.kind == LineKind.error), isEmpty);
    final off = agent.setVoice(false);
    await tester.pump(const Duration(seconds: 2));
    await off;
    agent.dispose();
    await tester.pump(const Duration(seconds: 10));
  });

  test('codex through the voice server: one process per turn, each thing it says spoken whole', () async {
    login('codex');
    final codex = <List<String>>[];
    final (agent, _, log, shell, servers, _) = await make(process: (a) {
      if (a.first != 'codex') return null;
      codex.add(a);
      return FakeProcess(stdoutLines: File('test/agent/fixtures/codex.jsonl').readAsLinesSync());
    });
    await shell.run('agent use codex');
    final server = await voiceOn(agent, shell, servers);
    expect(codex, isEmpty, reason: 'nothing is kept running for codex');
    server.json({'type': 'transcript', 'text': 'run echo hi'});
    await until(() => spoken(server).length >= 4);
    expect(codex, hasLength(1));
    expect(codex.single.last, contains('[Voice mode:'));
    expect(codex.single.last, endsWith('run echo hi'));
    expect(voiced(server), [
      {'type': 'delta', 'text': 'I’ll run that command now.'},
      {'type': 'flush'},
      {'type': 'delta', 'text': 'done'},
      {'type': 'flush'},
    ]);
    expect(texts(log), containsAllInOrder(['I’ll run that command now.', 'done']));
    server.json({'type': 'transcript', 'text': 'again'});
    await until(() => spoken(server).length >= 8);
    expect(codex, hasLength(2), reason: 'a new process for the next turn');
    expect(codex.last, containsAllInOrder(['resume', '00000000-0000-7000-8000-000000000002']));
    expect(voiced(server), hasLength(8));
    await agent.setVoice(false);
    agent.dispose();
  });

  test('agy through the voice server: kept running, its pieces streamed as they come; the next turn reuses it', () async {
    login('agy');
    final lines = File('test/agent/fixtures/agy-long.jsonl').readAsLinesSync();
    final answer = (((jsonDecode(lines.last) as Map)['result'] as Map)['response'] as String).trim();
    final agys = <ReplyingProcess>[];
    final (agent, _, log, shell, servers, _) = await make(
      process: (a) => a.first == 'agy' && a.contains('--input-format') ? ReplyingProcess(lines).also(agys.add) : null,
    );
    await shell.run('agent use agy');
    final server = await voiceOn(agent, shell, servers);
    expect(agys, hasLength(1), reason: 'warmed up with the call');
    server.json({'type': 'transcript', 'text': 'what is a launcher'});
    await until(() => spoken(server).isNotEmpty && spoken(server).last['type'] == 'flush');
    final deltas = [for (final m in spoken(server)) if (m['type'] == 'delta') m['text'] as String];
    expect(deltas.length, greaterThan(3), reason: 'streamed in pieces, not whole');
    expect(deltas.join().trim(), answer);
    expect(spoken(server).where((m) => m['type'] == 'flush'), hasLength(1));
    expect(texts(log).join(' '), contains('A launcher app is'));
    expect(jsonDecode(agys.single.received.single)['message']['content'], endsWith('what is a launcher'));
    server.json({'type': 'transcript', 'text': 'thanks'});
    await until(() => agys.single.received.length == 2 && spoken(server).where((m) => m['type'] == 'flush').length == 2);
    expect(agys, hasLength(1), reason: 'the same process');
    expect(spoken(server).where((m) => m['type'] == 'flush'), hasLength(2));
    await agent.setVoice(false);
    agent.dispose();
  });

  test('grok through the voice server: ACP kept running, opened once, deltas streamed; the next turn reuses it', () async {
    login('grok');
    final groks = <LiveFakeProcess>[];
    final (agent, _, _, shell, servers, _) = await make(
      process: (a) => a.first == 'grok' && a.contains('stdio') ? LiveFakeProcess().also(groks.add) : null,
    );
    await shell.run('agent use grok');
    await shell.run('voice server me@box speech-server');
    await shell.run('voice provider server');
    final on = agent.setVoice(true);
    await until(() => groks.isNotEmpty && servers.isNotEmpty);
    final g = groks.single;
    await request(g, 'session/new');
    final server = servers.single;
    server.json({'type': 'ready'});
    await on;
    expect(server.types, isNot(contains('greet')), reason: 'grok has not opened its conversation yet');
    g.out('{"jsonrpc":"2.0","id":"init","result":{}}\n{"jsonrpc":"2.0","id":"new","result":{"sessionId":"g1"}}\n');
    await until(() => server.types.contains('greet'));
    expect(server.types.where((t) => t == 'greet'), hasLength(1));
    server.json({'type': 'transcript', 'text': 'battery?'});
    final prompt = await request(g, 'session/prompt');
    expect((prompt['params'] as Map)['sessionId'], 'g1');
    g.out('${chunk('g1', 'It is ')}\n${chunk('g1', '25%.')}\n{"jsonrpc":"2.0","id":"${prompt['id']}","result":{"stopReason":"end_turn"}}\n');
    await until(() => spoken(server).isNotEmpty && spoken(server).last['type'] == 'flush');
    expect(voiced(server), [
      {'type': 'delta', 'text': 'It is '},
      {'type': 'delta', 'text': '25%.'},
      {'type': 'flush'},
    ]);
    server.json({'type': 'transcript', 'text': 'thanks'});
    final second = await request(g, 'session/prompt', count: 2);
    g.out('${chunk('g1', 'Sure.')}\n{"jsonrpc":"2.0","id":"${second['id']}","result":{"stopReason":"end_turn"}}\n');
    await until(() => spoken(server).length >= 5);
    expect(spoken(server).sublist(3), [
      {'type': 'delta', 'text': 'Sure.'},
      {'type': 'flush'},
    ]);
    expect(groks, hasLength(1));
    expect(requests(g).where((r) => r['method'] == 'initialize'), hasLength(1));
    await agent.setVoice(false);
    agent.dispose();
  });
}

/// A codex that hangs reopening its saved thread, until it is killed.
class _Stuck extends LiveFakeProcess {
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    super.kill(signal);
    // `this.`: a bare exit() is dart:io's, which would end the test runner.
    this.exit(143);
    return true;
  }
}
