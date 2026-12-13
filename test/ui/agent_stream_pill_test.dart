import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/agent/speech_server.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/blob_content.dart';
import 'package:terminal_launcher/ui/launcher_palette.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';

import '../engine/shell_test.dart' show FakePlatform;

/// Python helper spawned by [AgentRunner] via `startArchProcess` so tests drive
/// real OS process stdout/stderr streams line-by-line over loopback TCP.
const _agentBridgePy = r'''
import json, os, socket, sys, threading

port, agent = int(sys.argv[1]), sys.argv[2]
s = socket.create_connection(("127.0.0.1", port))
s.sendall((json.dumps({"kind": "hello", "agent": agent}) + "\n").encode())
lock = threading.Lock()

def read_in():
  for line in sys.stdin:
    with lock:
      try:
        s.sendall((json.dumps({"kind": "stdin", "line": line}) + "\n").encode())
      except OSError:
        break
  os._exit(0)

if agent == "agy":
  threading.Thread(target=read_in, daemon=True).start()

f = s.makefile("r", encoding="utf-8")
for raw in f:
  msg = json.loads(raw)
  op = msg.get("op")
  if op == "out":
    sys.stdout.write(msg["line"] + "\n")
    sys.stdout.flush()
  elif op == "err":
    sys.stderr.write(msg["line"] + "\n")
    sys.stderr.flush()
  elif op == "exit":
    sys.exit(msg.get("code", 0))
''';

/// Python helper spawned by [SpeechServerVoice] for `ssh` so the test sends
/// real framed voice-server messages (`ready`, `transcript`) over loopback TCP.
const _sshBridgePy = r'''
import json, os, socket, sys, threading

port = int(sys.argv[1])
s = socket.create_connection(("127.0.0.1", port))
s.sendall((json.dumps({"kind": "hello", "agent": "ssh"}) + "\n").encode())

def read_in():
  while sys.stdin.buffer.read(4096):
    pass
  os._exit(0)

threading.Thread(target=read_in, daemon=True).start()
while True:
  data = s.recv(4096)
  if not data:
    os._exit(0)
  sys.stdout.buffer.write(data)
  sys.stdout.buffer.flush()
''';

class _AgentProcessHandle {
  _AgentProcessHandle(this._socket, this._events);

  final Socket _socket;
  final StreamIterator<Map<String, Object?>> _events;
  bool _closed = false;

  void sendLine(String jsonl) {
    if (_closed) return;
    _socket.write('${jsonEncode({'op': 'out', 'line': jsonl})}\n');
  }

  void sendErr(String line) {
    if (_closed) return;
    _socket.write('${jsonEncode({'op': 'err', 'line': line})}\n');
  }

  void exitWith([int code = 0]) {
    if (_closed) return;
    _closed = true;
    _socket.write('${jsonEncode({'op': 'exit', 'code': code})}\n');
    unawaited(_socket.flush().then((_) => _socket.close()).catchError((_) {}));
  }

  Future<String> nextStdinLine() async {
    while (await _events.moveNext()) {
      final ev = _events.current;
      if (ev['kind'] == 'stdin' && ev['line'] is String) {
        return ev['line'] as String;
      }
    }
    throw StateError('agent process closed before stdin arrived');
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    try {
      _socket.write('${jsonEncode({'op': 'exit', 'code': 0})}\n');
      await _socket.flush().timeout(const Duration(milliseconds: 100));
    } catch (_) {}
    _socket.destroy();
    unawaited(_events.cancel().catchError((_) {}));
  }
}

class _SshServerHandle {
  _SshServerHandle(this._socket);

  final Socket _socket;
  bool _closed = false;

  void sendJson(Map<String, Object?> message) {
    if (_closed) return;
    _socket.add(encodeJsonFrame(message));
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
  }
}

class _BridgeServer {
  _BridgeServer._(this._server) {
    _server.listen(_onConnection);
  }

  final ServerSocket _server;
  final _pendingAgents = <String, List<_AgentProcessHandle>>{};
  final _agentWaiters = <String, List<Completer<_AgentProcessHandle>>>{};
  final _pendingSsh = <_SshServerHandle>[];
  final _sshWaiters = <Completer<_SshServerHandle>>[];
  final _allHandles = <Future<void> Function()>[];

  int get port => _server.port;

  static Future<_BridgeServer> start() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    return _BridgeServer._(server);
  }

  void _onConnection(Socket socket) {
    final lines = socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    final it = StreamIterator(
      lines.map((l) => (jsonDecode(l) as Map).cast<String, Object?>()),
    );
    unawaited(() async {
      if (!await it.moveNext()) {
        await socket.close();
        return;
      }
      final hello = it.current;
      final agent = hello['agent'] as String;
      if (agent == 'ssh') {
        unawaited(it.cancel());
        final handle = _SshServerHandle(socket);
        _allHandles.add(handle.dispose);
        if (_sshWaiters.isNotEmpty) {
          _sshWaiters.removeAt(0).complete(handle);
        } else {
          _pendingSsh.add(handle);
        }
        return;
      }
      final handle = _AgentProcessHandle(socket, it);
      _allHandles.add(handle.dispose);
      final waiters = _agentWaiters[agent];
      if (waiters != null && waiters.isNotEmpty) {
        waiters.removeAt(0).complete(handle);
      } else {
        (_pendingAgents[agent] ??= []).add(handle);
      }
    }());
  }

  Future<_AgentProcessHandle> nextAgent(String agent) {
    final pending = _pendingAgents[agent];
    if (pending != null && pending.isNotEmpty) {
      return Future.value(pending.removeAt(0));
    }
    final c = Completer<_AgentProcessHandle>();
    (_agentWaiters[agent] ??= []).add(c);
    return c.future;
  }

  Future<_SshServerHandle> nextSsh() {
    if (_pendingSsh.isNotEmpty) return Future.value(_pendingSsh.removeAt(0));
    final c = Completer<_SshServerHandle>();
    _sshWaiters.add(c);
    return c.future;
  }

  Future<void> close() async {
    for (final close in _allHandles) {
      await close().catchError((_) {});
    }
    await _server.close();
  }
}

class _StreamPlatform extends FakePlatform
    implements
        AgentPlatform,
        VoiceListenPlatform,
        VoiceTriggerPlatform,
        SpeechAudioPlatform {
  _StreamPlatform(this.root, this.data, this.bridgePort) {
    permissions[LauncherPermission.mic] = true;
  }

  final String root;
  final String data;
  final int bridgePort;

  Completer<({bool ok, String text})>? listen;
  Completer<({bool ok, String text})>? say;
  final said = <String>[];
  final execs = <List<String>>[];
  final pills = <Map<String, Object?>>[];
  final triggerSet = <bool>[];
  final active = <bool>[];
  final audioEvents = StreamController<Object>.broadcast();

  @override
  Future<bool> bootstrapInstalled() async => true;

  @override
  Future<String> privateDir() async => data;

  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async {
    execs.add(argv);
    if (argv.isNotEmpty && argv.first == 'ssh') {
      return AslCommand(
        executable: '/usr/bin/python3',
        arguments: ['-u', '-c', _sshBridgePy, '$bridgePort'],
        environment: const {},
        workingDirectory: root,
      );
    }
    if (argv.isNotEmpty &&
        const {'claude', 'codex', 'agy', 'grok'}.contains(argv.first)) {
      return AslCommand(
        executable: '/usr/bin/python3',
        arguments: ['-u', '-c', _agentBridgePy, '$bridgePort', argv.first],
        environment: const {},
        workingDirectory: root,
      );
    }
    return AslCommand(
      executable: '/bin/true',
      arguments: const [],
      environment: const {},
      workingDirectory: root,
    );
  }

  @override
  Future<({bool ok, String text})> voiceListen(int seconds) =>
      (listen = Completer()).future;

  @override
  Future<({bool ok, String text})> speech(List<String> args) {
    if (args.first == 'say') {
      said.add(args[1]);
      return (say = Completer()).future;
    }
    return Future.value((ok: false, text: 'no speech heard'));
  }

  @override
  Future<void> speechStop() async {}

  @override
  Future<bool> agyAudio(bool on) async => true;

  @override
  Future<void> agyAudioMute(bool on) async {}

  @override
  Future<void> voiceReadyTone() async {}

  @override
  Future<bool> screenInteractive() async => true;

  @override
  Future<void> setVoiceTrigger(bool on) async => triggerSet.add(on);

  @override
  Future<void> voiceActive(bool on) async => active.add(on);

  @override
  Future<bool> voicePill(Map<String, Object?> state) async {
    pills.add(Map<String, Object?>.from(state));
    return true;
  }

  @override
  Stream<Object> get speechAudioEvents => audioEvents.stream;

  @override
  Future<bool> speechAudioStart() async => true;

  @override
  Future<void> speechAudioPlay(Uint8List pcm) async {}

  @override
  Future<bool> speechAudioOpus() async => false;

  @override
  Future<void> speechAudioPlayOpus(Uint8List packets) async {}

  @override
  Future<void> speechAudioFlush() async {}

  @override
  Future<void> speechAudioStop() async {}
}

void _expectAgentBlob(
  WidgetTester tester,
  ActivityState state, {
  required String title,
  String? detail,
}) {
  // Round 9 item 1b: finished replies (done, needs you, failed) open straight
  // to the full scrollable viewer on home; working states show the compact blob.
  final full = find.byKey(const ValueKey('blob-full-agent'));
  if (!state.working && full.evaluate().isNotEmpty) {
    expect(
      find.descendant(of: full, matching: find.text(title)),
      findsOneWidget,
    );
    if (detail != null && detail.isNotEmpty) {
      expect(
        find.descendant(
          of: full,
          matching: find.textContaining(detail, findRichText: true),
        ),
        findsWidgets,
      );
    }
    return;
  }
  final blob = find.byKey(const ValueKey('blob-agent'));
  expect(
    blob,
    findsOneWidget,
    reason: 'expected AgentBlobContent for ${state.name}',
  );
  final widget = tester.widget<AgentBlobContent>(find.byType(AgentBlobContent));
  expect(widget.activity.state, state);
  expect(find.descendant(of: blob, matching: find.text(title)), findsOneWidget);
  if (detail != null && detail.isNotEmpty) {
    expect(
      find.descendant(of: blob, matching: find.text(detail)),
      findsOneWidget,
    );
  }
}

void _expectPillState(
  Map<String, Object?> pill, {
  required bool working,
  required String label,
  required Color tone,
}) {
  expect(pill['on'], isTrue);
  expect(pill['working'], working);
  expect(pill['label'], label);
  expect(pill['tone'], tone.toARGB32());
}

Future<void> _settleUi(
  WidgetTester tester, [
  int realMs = 30,
  int fakeMs = 350,
]) async {
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(Duration(milliseconds: realMs)),
  );
  await tester.pump();
  await tester.pump(Duration(milliseconds: fakeMs));
}

Future<T> _waitReal<T>(
  WidgetTester tester,
  Future<T> future,
  String what,
) async {
  for (var i = 0; i < 80; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    final (ready, value) = (await tester.runAsync(() async {
      try {
        return (true, await future.timeout(const Duration(milliseconds: 25)));
      } on TimeoutException {
        return (false, null);
      }
    }))!;
    if (ready) return value as T;
  }
  throw StateError('timed out waiting for $what');
}

Future<void> _waitBlobState(
  WidgetTester tester,
  ActivityState state, {
  required String title,
  String? detail,
}) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump();
    final blobs = find.byType(AgentBlobContent);
    if (blobs.evaluate().isNotEmpty &&
        tester.widget<AgentBlobContent>(blobs).activity.state == state) {
      await tester.pump(const Duration(milliseconds: 300));
      _expectAgentBlob(tester, state, title: title, detail: detail);
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pump(const Duration(milliseconds: 300));
  _expectAgentBlob(tester, state, title: title, detail: detail);
}

Future<void> _enterAndSubmit(WidgetTester tester, String line) async {
  await tester.enterText(find.bySemanticsLabel('Command prompt'), line);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _settleUi(tester, 30, 350);
}

Future<void> _waitAgentIdle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (find.byKey(const ValueKey('agent-stop')).evaluate().isEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  expect(
    find.byKey(const ValueKey('agent-stop')),
    findsNothing,
    reason: 'agent turn finished',
  );
}

Future<void> _expectAutoDismissDone(WidgetTester tester) async {
  // Round 9 item 1b: reply opens straight to full message and stays open until
  // dismissed; outside tap returns to compact state, pill tap closes it.
  final full = find.byKey(const ValueKey('blob-full-agent'));
  expect(full, findsOneWidget, reason: 'done opens straight to full message');
  await tester.pump(const Duration(milliseconds: 2500));
  expect(full, findsOneWidget, reason: 'full reply stays open until dismissed');
  await tester.tapAt(const Offset(195, 100));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(full, findsNothing);
  expect(
    find.byKey(const ValueKey('blob-agent')),
    findsOneWidget,
    reason: 'returns to compact one-line state',
  );
  await tester.tapAt(
    tester.getCenter(find.byKey(const ValueKey('rail-blob-pill'))),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    find.byKey(const ValueKey('blob-agent')),
    findsNothing,
    reason: 'rail pill tap closes compact blob',
  );
}

Future<void> _expectStickyUntilTapped(
  WidgetTester tester,
  String reason,
) async {
  final full = find.byKey(const ValueKey('blob-full-agent'));
  await tester.pump(const Duration(seconds: 5));
  expect(
    full,
    findsOneWidget,
    reason: '$reason stays open past 2s in full view',
  );
  await tester.tapAt(const Offset(195, 100));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    find.byKey(const ValueKey('blob-agent')),
    findsOneWidget,
    reason: '$reason collapses to compact on outside tap',
  );
  await tester.tapAt(
    tester.getCenter(find.byKey(const ValueKey('rail-blob-pill'))),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    find.byKey(const ValueKey('blob-agent')),
    findsNothing,
    reason: '$reason closes when pill tapped',
  );
}

void main() {
  late Directory root;
  late Directory data;
  late _BridgeServer bridge;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('tl-arch');
    data = Directory.systemTemp.createTempSync('tl-data');
    // Install and log in all four backends.
    for (final p in [
      'root/.local/bin/claude',
      'usr/local/bin/codex',
      'root/.local/bin/agy',
      'root/.grok/bin/grok',
    ]) {
      File('${root.path}/$p').createSync(recursive: true);
    }
    for (final cred in [
      'root/.claude/.credentials.json',
      'root/.codex/auth.json',
      'root/.gemini/antigravity-cli/antigravity-oauth-token',
      'root/.grok/auth.json',
    ]) {
      File('${root.path}/$cred')
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');
    }
    bridge = await _BridgeServer.start();
  });

  tearDown(() async {
    await bridge.close();
    root.deleteSync(recursive: true);
    data.deleteSync(recursive: true);
  });

  Future<(_StreamPlatform, Shell)> pumpShell(WidgetTester tester) async {
    final phone = _StreamPlatform(root.path, data.path, bridge.port);
    final shell = Shell(platform: phone, store: MemoryFileStore());
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.cocoaDark,
        home: TerminalShell(shell: shell, platform: phone),
      ),
    );
    await _settleUi(tester, 80, 350);
    await _settleUi(tester, 80, 350);
    return (phone, shell);
  }

  Future<void> startVoiceViaMic(
    WidgetTester tester,
    _StreamPlatform phone,
  ) async {
    await tester.tap(find.byKey(const ValueKey('voice-button')));
    await _settleUi(tester, 40, 350);
    expect(phone.listen, isNotNull);
  }

  Future<void> stopVoiceViaMic(
    WidgetTester tester,
    _StreamPlatform phone,
  ) async {
    final g = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('voice-button'))),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 3100));
    await g.up();
    if (phone.listen != null && !phone.listen!.isCompleted) {
      phone.listen!.complete((ok: false, text: 'no speech heard'));
    }
    await _settleUi(tester, 40, 350);
  }

  testWidgets(
    'claude: real fake stream renders all 10 states in RailBlob, syncs VoicePillSync, and auto-dismisses done / keeps sticky',
    (tester) async {
      final (phone, shell) = await pumpShell(tester);
      await shell.run('agent use claude');
      await _settleUi(tester);
      await startVoiceViaMic(tester, phone);

      Future<_AgentProcessHandle> beginVoiceTurn(String spoken) async {
        phone.listen!.complete((ok: true, text: spoken));
        final proc = await _waitReal(
          tester,
          bridge.nextAgent('claude'),
          'claude process',
        );
        await _waitBlobState(
          tester,
          ActivityState.thinking,
          title: 'thinking',
          detail: 'claude',
        );
        return proc;
      }

      Future<void> finishSpeaking() async {
        if (phone.say != null && !phone.say!.isCompleted) {
          phone.say!.complete((ok: true, text: 'said'));
        }
        await _settleUi(tester, 40, 300);
      }

      // Turn 1: thinking -> running -> reading -> editing -> copying -> web -> subAgent -> done.
      var p = await beginVoiceTurn('check everything');
      _expectAgentBlob(
        tester,
        ActivityState.thinking,
        title: 'thinking',
        detail: 'claude',
      );
      _expectPillState(
        phone.pills.last,
        working: false,
        label: 'thinking',
        tone: VoiceColours.thinking,
      );

      p.sendLine('{"type":"system","subtype":"init","session_id":"c-1"}');
      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"flutter test"}}]}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.running,
        title: r'$ flutter test',
        detail: 'Bash',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );
      // The open pill shows what the agent is doing (round 5).
      expect(phone.pills.last['activity'], 'running');
      expect(phone.pills.last['activityTitle'], r'$ flutter test');
      expect(phone.pills.last['activityDetail'], 'Bash');

      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"lib/main.dart"}}]}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.reading,
        title: 'reading',
        detail: 'lib/main.dart',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );
      expect(
        phone.pills.last['activityTone'],
        const Color(0xff7cc0ff).toARGB32(),
        reason: "reading's blue",
      );

      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"lib/app.dart"}}]}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.editing,
        title: 'editing',
        detail: 'lib/app.dart',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"cp a.txt b.txt"}}]}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.copying,
        title: 'copying',
        detail: 'cp a.txt b.txt',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"WebSearch","input":{"query":"flutter docs"}}]}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.web,
        title: 'searching web',
        detail: 'flutter docs',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Task","input":{"description":"check logs"}}]}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.subAgent,
        title: 'helper working',
        detail: 'check logs',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      final pillsBeforeDone = phone.pills.length;
      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"text","text":"All set."}]}}',
      );
      p.sendLine(
        '{"type":"result","subtype":"success","is_error":false,"session_id":"c-1","result":"All set."}',
      );
      p.exitWith(0);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.done,
        title: 'done',
        detail: 'All set.',
      );
      expect(
        phone.pills.skip(pillsBeforeDone),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await _expectAutoDismissDone(tester);
      // Gone idle, the pill keeps the last thing the agent did.
      expect(phone.pills.last['activity'], 'done');
      expect(phone.pills.last['activityDetail'], 'All set.');
      await finishSpeaking();

      // Verify each remaining working state individually transitions voicePill from thinking -> working.
      for (final (toolJson, state, title, detail) in [
        (
          '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"README.md"}}]}}',
          ActivityState.reading,
          'reading',
          'README.md',
        ),
        (
          '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"pubspec.yaml"}}]}}',
          ActivityState.editing,
          'editing',
          'pubspec.yaml',
        ),
        (
          '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"mv x y"}}]}}',
          ActivityState.copying,
          'copying',
          'mv x y',
        ),
        (
          '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"WebFetch","input":{"url":"https://dart.dev"}}]}}',
          ActivityState.web,
          'searching web',
          'https://dart.dev',
        ),
        (
          '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Task","input":{"description":"sub job"}}]}}',
          ActivityState.subAgent,
          'helper working',
          'sub job',
        ),
      ]) {
        p = await beginVoiceTurn('step');
        final before = phone.pills.length;
        p.sendLine(toolJson);
        await _settleUi(tester);
        _expectAgentBlob(tester, state, title: title, detail: detail);
        expect(phone.pills.length, greaterThan(before));
        _expectPillState(
          phone.pills.last,
          working: true,
          label: 'working',
          tone: VoiceColours.working,
        );
        p.sendLine(
          '{"type":"result","subtype":"success","is_error":false,"session_id":"c-1","result":"Ok."}',
        );
        p.exitWith(0);
        await _settleUi(tester, 40, 300);
        await finishSpeaking();
      }

      // A question in ordinary output is a completed turn, not a phone ask.
      p = await beginVoiceTurn('deploy');
      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"deploy.sh"}}]}}',
      );
      await _settleUi(tester);
      final pillsBeforeNeedsYou = phone.pills.length;
      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"text","text":"Should I deploy now?"}]}}',
      );
      p.sendLine(
        '{"type":"result","subtype":"success","is_error":false,"session_id":"c-1","result":"Should I deploy now?"}',
      );
      p.exitWith(0);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.done,
        title: 'done',
        detail: 'Should I deploy now?',
      );
      expect(
        phone.pills.skip(pillsBeforeNeedsYou),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await finishSpeaking();

      // Turn for failed: stays open past 2s until tapped.
      p = await beginVoiceTurn('break');
      p.sendLine(
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"false"}}]}}',
      );
      await _settleUi(tester);
      final pillsBeforeFailed = phone.pills.length;
      p.sendLine(
        '{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"c-1","result":"claude boom"}',
      );
      p.exitWith(1);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.failed,
        title: 'failed',
        detail: 'claude boom',
      );
      expect(
        phone.pills.skip(pillsBeforeFailed),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await _expectStickyUntilTapped(tester, 'failed');
      await finishSpeaking();

      await stopVoiceViaMic(tester, phone);
      await tester.pumpWidget(const SizedBox());
      await _settleUi(tester);
      await tester.pump(const Duration(seconds: 7));
    },
  );

  testWidgets(
    'codex: real fake stream renders supported states in RailBlob, syncs VoicePillSync, and auto-dismisses done / keeps sticky',
    (tester) async {
      final (phone, shell) = await pumpShell(tester);
      await shell.run('agent use codex');
      await _settleUi(tester);
      await startVoiceViaMic(tester, phone);

      Future<_AgentProcessHandle> beginVoiceTurn(String spoken) async {
        phone.listen!.complete((ok: true, text: spoken));
        final proc = await _waitReal(
          tester,
          bridge.nextAgent('codex'),
          'codex process',
        );
        await _waitBlobState(
          tester,
          ActivityState.thinking,
          title: 'thinking',
          detail: 'codex',
        );
        return proc;
      }

      Future<void> finishSpeaking() async {
        if (phone.say != null && !phone.say!.isCompleted) {
          phone.say!.complete((ok: true, text: 'said'));
        }
        await _settleUi(tester, 40, 300);
      }

      String codexCmd(String id, String cmd) => jsonEncode({
        'type': 'item.started',
        'item': {
          'id': id,
          'type': 'command_execution',
          'command': "/usr/bin/bash -lc '$cmd'",
        },
      });

      // Turn 1: thinking -> running -> copying -> done.
      var p = await beginVoiceTurn('check status');
      _expectAgentBlob(
        tester,
        ActivityState.thinking,
        title: 'thinking',
        detail: 'codex',
      );
      _expectPillState(
        phone.pills.last,
        working: false,
        label: 'thinking',
        tone: VoiceColours.thinking,
      );

      p.sendLine('{"type":"thread.started","thread_id":"x-1"}');
      p.sendLine(codexCmd('i1', 'flutter test'));
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.running,
        title: r'$ flutter test',
        detail: 'shell',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(codexCmd('i2', 'cp a.txt b.txt'));
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.copying,
        title: 'copying',
        detail: 'cp a.txt b.txt',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      final pillsBeforeDone = phone.pills.length;
      p.sendLine(
        '{"type":"item.completed","item":{"id":"i3","type":"agent_message","text":"All set."}}',
      );
      p.sendLine('{"type":"turn.completed"}');
      p.exitWith(0);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(tester, ActivityState.done, title: 'done');
      expect(
        phone.pills.skip(pillsBeforeDone),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await _expectAutoDismissDone(tester);
      await finishSpeaking();

      // Individual copying transition to voicePill.
      p = await beginVoiceTurn('copy file');
      final beforeCopy = phone.pills.length;
      p.sendLine(codexCmd('i4', 'rsync a b'));
      await _settleUi(tester);
      expect(phone.pills.length, greaterThan(beforeCopy));
      _expectAgentBlob(
        tester,
        ActivityState.copying,
        title: 'copying',
        detail: 'rsync a b',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );
      p.sendLine('{"type":"turn.completed"}');
      p.exitWith(0);
      await _settleUi(tester, 40, 300);
      await finishSpeaking();

      // Ordinary question output completes normally.
      p = await beginVoiceTurn('ask me');
      p.sendLine(codexCmd('i5', 'ls'));
      await _settleUi(tester);
      final pillsBeforeNeedsYou = phone.pills.length;
      p.sendLine(
        '{"type":"item.completed","item":{"id":"i6","type":"agent_message","text":"Continue with release?"}}',
      );
      p.sendLine('{"type":"turn.completed"}');
      p.exitWith(0);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.done,
        title: 'done',
        detail: 'Continue with release?',
      );
      expect(
        phone.pills.skip(pillsBeforeNeedsYou),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await finishSpeaking();

      // failed.
      p = await beginVoiceTurn('fail now');
      p.sendLine(codexCmd('i7', 'false'));
      await _settleUi(tester);
      final pillsBeforeFailed = phone.pills.length;
      p.sendLine('{"type":"turn.failed","error":{"message":"codex boom"}}');
      p.exitWith(1);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.failed,
        title: 'failed',
        detail: 'codex boom',
      );
      expect(
        phone.pills.skip(pillsBeforeFailed),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await _expectStickyUntilTapped(tester, 'codex failed');
      await finishSpeaking();

      await stopVoiceViaMic(tester, phone);
      await tester.pumpWidget(const SizedBox());
      await _settleUi(tester);
      await tester.pump(const Duration(seconds: 7));
    },
  );

  testWidgets(
    'grok: real fake stream renders all 10 states in RailBlob, syncs VoicePillSync, and auto-dismisses done / keeps sticky',
    (tester) async {
      final (phone, shell) = await pumpShell(tester);
      await shell.run('agent use grok');
      await _settleUi(tester);
      await startVoiceViaMic(tester, phone);

      Future<_AgentProcessHandle> beginVoiceTurn(String spoken) async {
        phone.listen!.complete((ok: true, text: spoken));
        final proc = await _waitReal(
          tester,
          bridge.nextAgent('grok'),
          'grok process',
        );
        await _waitBlobState(
          tester,
          ActivityState.thinking,
          title: 'thinking',
          detail: 'grok',
        );
        return proc;
      }

      Future<void> finishSpeaking() async {
        if (phone.say != null && !phone.say!.isCompleted) {
          phone.say!.complete((ok: true, text: 'said'));
        }
        await _settleUi(tester, 40, 300);
      }

      // Turn 1: thinking -> running -> reading -> editing -> copying -> web -> subAgent -> done.
      var p = await beginVoiceTurn('inspect project');
      _expectAgentBlob(
        tester,
        ActivityState.thinking,
        title: 'thinking',
        detail: 'grok',
      );
      _expectPillState(
        phone.pills.last,
        working: false,
        label: 'thinking',
        tone: VoiceColours.thinking,
      );

      p.sendLine('{"type":"system","subtype":"init","session_id":"g-1"}');
      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"shellToolCall":{"args":{"command":"flutter test"}}}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.running,
        title: r'$ flutter test',
        detail: 'shell',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"readToolCall":{"args":{"path":"lib/main.dart"}}}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.reading,
        title: 'reading',
        detail: 'lib/main.dart',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"editToolCall":{"args":{"path":"lib/app.dart"}}}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.editing,
        title: 'editing',
        detail: 'lib/app.dart',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"shellToolCall":{"args":{"command":"cp a.txt b.txt"}}}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.copying,
        title: 'copying',
        detail: 'cp a.txt b.txt',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"webSearchToolCall":{"args":{"query":"flutter docs"}}}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.web,
        title: 'searching web',
        detail: 'flutter docs',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"taskToolCall":{"args":{"description":"check logs"}}}}',
      );
      await _settleUi(tester);
      _expectAgentBlob(
        tester,
        ActivityState.subAgent,
        title: 'helper working',
        detail: 'check logs',
      );
      _expectPillState(
        phone.pills.last,
        working: true,
        label: 'working',
        tone: VoiceColours.working,
      );

      final pillsBeforeDone = phone.pills.length;
      p.sendLine(
        '{"type":"assistant","timestamp_ms":1,"message":{"content":[{"type":"text","text":"All set."}]}}',
      );
      p.sendLine(
        '{"type":"result","subtype":"success","is_error":false,"session_id":"g-1"}',
      );
      p.exitWith(0);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(tester, ActivityState.done, title: 'done');
      expect(
        phone.pills.skip(pillsBeforeDone),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await _expectAutoDismissDone(tester);
      await finishSpeaking();

      // Individual tool transitions for voicePill.
      for (final (toolJson, state, title, detail) in [
        (
          '{"type":"tool_call","subtype":"started","tool_call":{"readToolCall":{"args":{"path":"README.md"}}}}',
          ActivityState.reading,
          'reading',
          'README.md',
        ),
        (
          '{"type":"tool_call","subtype":"started","tool_call":{"editToolCall":{"args":{"path":"pubspec.yaml"}}}}',
          ActivityState.editing,
          'editing',
          'pubspec.yaml',
        ),
        (
          '{"type":"tool_call","subtype":"started","tool_call":{"shellToolCall":{"args":{"command":"mv x y"}}}}',
          ActivityState.copying,
          'copying',
          'mv x y',
        ),
        (
          '{"type":"tool_call","subtype":"started","tool_call":{"webSearchToolCall":{"args":{"query":"dart.dev"}}}}',
          ActivityState.web,
          'searching web',
          'dart.dev',
        ),
        (
          '{"type":"tool_call","subtype":"started","tool_call":{"taskToolCall":{"args":{"description":"sub job"}}}}',
          ActivityState.subAgent,
          'helper working',
          'sub job',
        ),
      ]) {
        p = await beginVoiceTurn('step');
        final before = phone.pills.length;
        p.sendLine(toolJson);
        await _settleUi(tester);
        _expectAgentBlob(tester, state, title: title, detail: detail);
        expect(phone.pills.length, greaterThan(before));
        _expectPillState(
          phone.pills.last,
          working: true,
          label: 'working',
          tone: VoiceColours.working,
        );
        p.sendLine(
          '{"type":"result","subtype":"success","is_error":false,"session_id":"g-1"}',
        );
        p.exitWith(0);
        await _settleUi(tester, 40, 300);
        await finishSpeaking();
      }

      // needsYou.
      p = await beginVoiceTurn('deploy');
      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"readToolCall":{"args":{"path":"deploy.sh"}}}}',
      );
      await _settleUi(tester);
      final pillsBeforeNeedsYou = phone.pills.length;
      p.sendLine(
        '{"type":"assistant","timestamp_ms":2,"message":{"content":[{"type":"text","text":"Should I deploy now?"}]}}',
      );
      p.sendLine(
        '{"type":"result","subtype":"success","is_error":false,"session_id":"g-1"}',
      );
      p.exitWith(0);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.done,
        title: 'done',
        detail: 'Should I deploy now?',
      );
      expect(
        phone.pills.skip(pillsBeforeNeedsYou),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await finishSpeaking();

      // failed.
      p = await beginVoiceTurn('break');
      p.sendLine(
        '{"type":"tool_call","subtype":"started","tool_call":{"shellToolCall":{"args":{"command":"false"}}}}',
      );
      await _settleUi(tester);
      final pillsBeforeFailed = phone.pills.length;
      p.sendLine(
        '{"type":"result","subtype":"error","is_error":true,"session_id":"g-1","result":"grok boom"}',
      );
      p.exitWith(1);
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.failed,
        title: 'failed',
        detail: 'grok boom',
      );
      expect(
        phone.pills.skip(pillsBeforeFailed),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await _expectStickyUntilTapped(tester, 'grok failed');
      await finishSpeaking();

      await stopVoiceViaMic(tester, phone);
      await tester.pumpWidget(const SizedBox());
      await _settleUi(tester);
      await tester.pump(const Duration(seconds: 7));
    },
  );

  testWidgets(
    'agy: real fake stream renders all 10 states in RailBlob, syncs VoicePillSync (via voice server), and auto-dismisses done / keeps sticky',
    (tester) async {
      final (phone, shell) = await pumpShell(tester);
      // Switch to agy via prompt so HomeAgent.wake() starts the live agy process.
      await _enterAndSubmit(tester, 'agent use agy');
      final agyProc = await _waitReal(
        tester,
        bridge.nextAgent('agy'),
        'agy process',
      );
      await _settleUi(tester, 30, 300);

      String stepTool(String tool, {String? command}) => jsonEncode({
        'event': 'step_update',
        'step_update': {
          'step_type': 'tool',
          'state': 'ACTIVE',
          'tool_name': tool,
          if (command != null)
            'tool_info': {
              'parameters': {'CommandLine': command},
            },
        },
      });
      String stepDelta(String text) => jsonEncode({
        'event': 'step_update',
        'step_update': {'step_type': 'agent_response', 'text_delta': text},
      });
      String stepResult(String status, {String? response, String? error}) =>
          jsonEncode({
            'event': 'result',
            'result': {
              'conversation_id': 'a-1',
              'status': status,
              'response': ?response,
              'error': ?error,
            },
          });

      // Part 1: typed prompts on agy cover all 10 states in RailBlob (including needsYou), plus done/sticky behavior.
      await _enterAndSubmit(tester, 'check everything');
      await _waitReal(tester, agyProc.nextStdinLine(), 'agy typed stdin');
      _expectAgentBlob(
        tester,
        ActivityState.thinking,
        title: 'thinking',
        detail: 'agy',
      );

      for (final (line, state, title, detail) in [
        (
          stepTool('run_command', command: 'flutter test'),
          ActivityState.running,
          r'$ flutter test',
          'run_command',
        ),
        (stepTool('view_file'), ActivityState.reading, 'reading', null),
        (
          stepTool('replace_file_content'),
          ActivityState.editing,
          'editing',
          null,
        ),
        (
          stepTool('run_command', command: 'cp a.txt b.txt'),
          ActivityState.copying,
          'copying',
          'cp a.txt b.txt',
        ),
        (stepTool('search_web'), ActivityState.web, 'searching web', null),
        (stepTool('subagent'), ActivityState.subAgent, 'helper working', null),
      ]) {
        agyProc.sendLine(line);
        await _settleUi(tester);
        _expectAgentBlob(tester, state, title: title, detail: detail);
      }

      agyProc.sendLine(stepDelta('All set.'));
      agyProc.sendLine(stepResult('SUCCESS', response: 'All set.'));
      await _settleUi(tester, 40, 300);
      await _waitAgentIdle(tester);
      _expectAgentBlob(
        tester,
        ActivityState.done,
        title: 'done',
        detail: 'All set.',
      );
      await _expectAutoDismissDone(tester);

      // Typed question output completes normally.
      await _enterAndSubmit(tester, 'deploy?');
      await _waitReal(tester, agyProc.nextStdinLine(), 'agy needsYou stdin');
      agyProc.sendLine(stepTool('view_file'));
      await _settleUi(tester);
      agyProc.sendLine(stepDelta('Should I deploy now?'));
      agyProc.sendLine(stepResult('SUCCESS', response: 'Should I deploy now?'));
      await _settleUi(tester, 40, 300);
      await _waitAgentIdle(tester);
      _expectAgentBlob(
        tester,
        ActivityState.done,
        title: 'done',
        detail: 'Should I deploy now?',
      );

      // Typed failed.
      await _enterAndSubmit(tester, 'fail');
      await _waitReal(tester, agyProc.nextStdinLine(), 'agy failed stdin');
      agyProc.sendLine(stepTool('run_command', command: 'false'));
      await _settleUi(tester);
      agyProc.sendLine(stepResult('ERROR', error: 'agy boom'));
      await _settleUi(tester, 40, 300);
      await _waitAgentIdle(tester);
      _expectAgentBlob(
        tester,
        ActivityState.failed,
        title: 'failed',
        detail: 'agy boom',
      );
      await _expectStickyUntilTapped(tester, 'agy failed');

      // Part 2: voice mode on agy via custom voice server (SSH) verifies VoicePillSync for every agy state.
      await shell.run('voice server me@box speech-server');
      await shell.run('voice provider server');
      await _settleUi(tester);

      await tester.tap(find.byKey(const ValueKey('voice-button')));
      final ssh = await _waitReal(tester, bridge.nextSsh(), 'ssh voice server');
      await _settleUi(tester, 40, 300);
      _expectPillState(
        phone.pills.last,
        working: false,
        label: 'connecting',
        tone: VoiceColours.connecting,
      );

      ssh.sendJson({'type': 'ready', 'load_s': 1.0});
      await _settleUi(tester, 40, 300);
      _expectPillState(
        phone.pills.last,
        working: false,
        label: 'listening',
        tone: VoiceColours.listening,
      );

      // Each working tool state in voice mode transitions voicePill from thinking -> working and back on done/failed.
      for (final (line, state, title, detail) in [
        (
          stepTool('run_command', command: 'flutter test'),
          ActivityState.running,
          r'$ flutter test',
          'run_command',
        ),
        (stepTool('view_file'), ActivityState.reading, 'reading', null),
        (
          stepTool('replace_file_content'),
          ActivityState.editing,
          'editing',
          null,
        ),
        (
          stepTool('run_command', command: 'cp a.txt b.txt'),
          ActivityState.copying,
          'copying',
          'cp a.txt b.txt',
        ),
        (stepTool('search_web'), ActivityState.web, 'searching web', null),
        (stepTool('subagent'), ActivityState.subAgent, 'helper working', null),
      ]) {
        ssh.sendJson({'type': 'transcript', 'text': 'do ${state.name}'});
        await _waitReal(
          tester,
          agyProc.nextStdinLine(),
          'agy voice stdin (${state.name})',
        );
        await _settleUi(tester, 30, 300);
        _expectAgentBlob(
          tester,
          ActivityState.thinking,
          title: 'thinking',
          detail: 'agy',
        );
        _expectPillState(
          phone.pills.last,
          working: false,
          label: 'thinking',
          tone: VoiceColours.thinking,
        );

        final before = phone.pills.length;
        agyProc.sendLine(line);
        await _settleUi(tester);
        _expectAgentBlob(tester, state, title: title, detail: detail);
        expect(phone.pills.length, greaterThan(before));
        _expectPillState(
          phone.pills.last,
          working: true,
          label: 'working',
          tone: VoiceColours.working,
        );

        final beforeDone = phone.pills.length;
        agyProc.sendLine(stepDelta('Done.'));
        agyProc.sendLine(stepResult('SUCCESS', response: 'Done.'));
        await _settleUi(tester, 40, 300);
        _expectAgentBlob(tester, ActivityState.done, title: 'done');
        expect(
          phone.pills.skip(beforeDone),
          contains(
            predicate<Map<String, Object?>>(
              (m) =>
                  m['working'] == false &&
                  m['label'] == 'thinking' &&
                  m['tone'] == VoiceColours.thinking.toARGB32(),
            ),
          ),
        );
        await _expectAutoDismissDone(tester);
      }

      // Voice mode failed on agy.
      ssh.sendJson({'type': 'transcript', 'text': 'break'});
      await _waitReal(
        tester,
        agyProc.nextStdinLine(),
        'agy voice failed stdin',
      );
      await _settleUi(tester, 30, 300);
      agyProc.sendLine(stepTool('run_command', command: 'false'));
      await _settleUi(tester);
      final beforeFailed = phone.pills.length;
      agyProc.sendLine(stepResult('ERROR', error: 'agy voice boom'));
      await _settleUi(tester, 40, 300);
      _expectAgentBlob(
        tester,
        ActivityState.failed,
        title: 'failed',
        detail: 'agy voice boom',
      );
      expect(
        phone.pills.skip(beforeFailed),
        contains(
          predicate<Map<String, Object?>>(
            (m) =>
                m['working'] == false &&
                m['label'] == 'thinking' &&
                m['tone'] == VoiceColours.thinking.toARGB32(),
          ),
        ),
      );
      await _expectStickyUntilTapped(tester, 'agy voice failed');

      await stopVoiceViaMic(tester, phone);
      await tester.pumpWidget(const SizedBox());
      await _settleUi(tester);
      await tester.pump(const Duration(seconds: 7));
    },
  );
}
