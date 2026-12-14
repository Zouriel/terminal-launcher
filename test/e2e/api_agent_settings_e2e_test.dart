// The direct-API agent end to end: the owner adds API profiles in the agent
// drawer (a new one is Claude with claude-opus-5-5), pastes a key, tests the
// connection, saves, and then chats from the home bar; switching profiles
// sends each request to that profile's own address, key and model.
//
// No API seams are injected: the real apiTestConnection and the real
// ApiAgentSession talk HTTP to local fake servers on 127.0.0.1 that record
// every request. The only fake is the platform: its ApiKeyStore is an in-memory
// map standing in for the Android keystore, and its userlandExec runs the
// agent's bash tool on this computer (a harmless `echo`).
//
// Widget tests run in fake async, where real sockets only make progress inside
// tester.runAsync (see _pumpUntil); the home chat part does real process and
// socket IO and is a plain test().
import 'dart:io';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/settings_sheet.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../agent/api/fake_api_server.dart';
import '../engine/shell_test.dart' show FakePlatform;

/// Made up; a non-standard prefix proves there is no prefix check.
const _key = 'sk-ant-usr-made-up-0000-e2e-wxyz';
const _pasted = '  $_key\n';
const _badKey = 'sk-ant-usr-made-up-bad-9999-qrst';
const _compatKey = 'made-up-compat-key-5555-mnop';

/// A phone with a keystore and an Arch userland, as far as the API agent needs.
class _Phone extends FakePlatform implements AgentPlatform, ApiKeyStore {
  _Phone(this.root);
  final String root;

  /// The Android keystore stand-in: provider -> key.
  final keys = <String, String>{};
  final ran = <List<String>>[];

  @override Future<String?> getApiKey(String provider) async => keys[provider];
  @override Future<void> setApiKey(String provider, String key) async => keys[provider] = key;
  @override Future<void> deleteApiKey(String provider) async => keys.remove(provider);
  @override Future<bool> hasApiKey(String provider) async => (keys[provider] ?? '').isNotEmpty;

  @override Future<bool> bootstrapInstalled() async => true;
  @override Future<String> privateDir() async => root;

  /// `bash -lc <command>` (the agent's tool) runs here; anything else (agent
  /// installs, logins) is a no-op.
  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async {
    ran.add(argv);
    final bash = argv.isNotEmpty && argv.first == 'bash';
    return AslCommand(
      executable: bash ? 'bash' : 'true',
      arguments: bash ? argv.sublist(1) : const [],
      environment: {'HOME': root, 'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin', 'LANG': 'C.UTF-8'},
      workingDirectory: root,
    );
  }

  @override Future<void> speechStop() async {}
  @override Future<void> agyAudioMute(bool on) async {}
  @override Future<bool> agyAudio(bool on) async => true;
  @override Future<void> voiceReadyTone() async {}
  @override Future<bool> screenInteractive() async => true;
  @override Future<({bool ok, String text})> speech(List<String> args) async => (ok: true, text: '');
}

/// Pumps, letting real IO run between frames, until [done] or [max].
Future<void> _pumpUntil(WidgetTester tester, bool Function() done, {Duration max = const Duration(seconds: 15)}) async {
  final end = DateTime.now().add(max);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

Finder _field(String key) =>
    find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText));

/// Every string on screen: texts, and what the text fields hold. [fields]
/// false: not the fields (a key being typed sits, masked, in its field).
String _screenText(WidgetTester tester, {bool fields = true}) => [
      for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? t.textSpan?.toPlainText() ?? '',
      for (final r in tester.widgetList<RichText>(find.byType(RichText))) r.text.toPlainText(),
      if (fields)
        for (final e in tester.widgetList<EditableText>(find.byType(EditableText))) e.controller.text,
    ].join('\n');

Future<void> _open(WidgetTester tester, Shell shell, _Phone phone) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UiApp(
    theme: UiThemeName.dark,
    home: SettingsSheet(category: SettingsCategory.agent, shell: shell, platform: phone),
  ));
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
  await tester.enterText(_field(key), text);
  await tester.pumpAndSettle();
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

/// A Claude profile at [base] (a fake server; on a phone it stays empty).
ApiProfile _claudeAt(String base, {String keyName = 'anthropic'}) =>
    ApiProfile(id: 'claude', name: 'Claude', baseUrl: base, keyName: keyName);

/// The drawer's result line (test connection, or a save problem).
String _result(WidgetTester tester) => tester
    .widget<Text>(find.descendant(of: find.byKey(const ValueKey('api-test-result')), matching: find.byType(Text)))
    .data!;

Future<void> _testConnection(WidgetTester tester, FakeApiServer server, int requestsBefore) async {
  await tester.ensureVisible(find.byKey(const ValueKey('api-test')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('api-test')));
  await tester.pump();
  // The answer arrives and the hint leaves "testing...".
  await _pumpUntil(
    tester,
    () => server.requests.length > requestsBefore && find.text('testing...').evaluate().isEmpty,
  );
  await tester.pumpAndSettle();
}

void main() {
  late FakeApiServer anthropic;
  late FakeApiServer compatible;
  late Directory root;

  // Carried from the settings drawer to the home chat: the keystore and the
  // saved settings, as on the phone.
  final keystore = <String, String>{};
  Map<String, Object?>? savedSettings;

  setUpAll(() async {
    anthropic = await FakeApiServer.start();
    compatible = await FakeApiServer.start();
    root = Directory.systemTemp.createTempSync('tl-api-e2e');
  });

  tearDownAll(() async {
    await anthropic.close();
    await compatible.close();
    root.deleteSync(recursive: true);
  });

  setUp(() {
    // flutter_test answers every HttpClient request with 400 unless this is
    // undone; these tests talk to real local servers.
    HttpOverrides.global = null;
  });

  _Phone phone() => _Phone(root.path)..keys.addAll(keystore);

  testWidgets('settings: add a Claude profile (opus 5.5 preselected) at its own address, paste key, test hits the server, save, use it',
      (tester) async {
    final p = phone();
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    await _open(tester, shell, p);

    expect(find.byKey(const ValueKey('api-profiles-empty')), findsOneWidget);
    await _tapKey(tester, 'api-profile-add');
    // Preselected without touching anything.
    expect(find.descendant(of: find.byKey(const ValueKey('api-provider')), matching: find.text('Anthropic')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('api-model-choice')), matching: find.text('opus 5.5')), findsOneWidget);
    expect(find.text('using: claude-opus-5-5'), findsOneWidget);
    expect(find.byKey(const ValueKey('api-fast')), findsOneWidget, reason: 'Opus has fast mode');
    // Each profile has its own address; this one is the fake server (on a
    // phone it stays empty = https://api.anthropic.com).
    await _type(tester, 'api-base-url', anthropic.base);
    await _type(tester, 'api-key', _pasted);

    anthropic.replies.add(FakeReply.json({
      'type': 'model',
      'id': 'claude-opus-5-5',
      'display_name': 'Claude Opus 5.5',
      'created_at': '2026-10-01T00:00:00Z',
    }));
    final before = anthropic.requests.length;
    await _testConnection(tester, anthropic, before);
    expect(anthropic.requests, hasLength(before + 1));
    final r = anthropic.requests.last;
    // The test is one free request: the model's own entry, with the key.
    expect(r.method, 'GET');
    expect(r.path, '/v1/models/claude-opus-5-5');
    expect(r.headers['x-api-key'], _key);
    expect(r.headers['anthropic-version'], isNotEmpty);
    expect(r.headers.containsKey('authorization'), isFalse);
    expect(_result(tester), startsWith('ok: connected to 127.0.0.1'));
    expect(_screenText(tester, fields: false), isNot(contains('made-up-0000')));
    expect(tester.widget<EditableText>(_field('api-key')).obscureText, isTrue);

    await _tapKey(tester, 'api-profile-save');
    final profile = shell.settings.apiProfiles.single;
    expect(p.keys[profile.keyName], _key, reason: 'saved trimmed');
    expect(profile.baseUrl, anthropic.base);
    expect(find.textContaining('····wxyz'), findsWidgets);
    // One tap on it: the home chat is the API agent with this profile.
    await _tapKey(tester, 'api-profile-${profile.id}');
    expect(shell.settings.agentBackend, 'api');
    expect(shell.settings.apiActiveProfile, profile.id);
    expect(_screenText(tester), isNot(contains('made-up-0000')));
    expect(shell.settings.toJson().toString(), isNot(contains('made-up-0000')));

    keystore.addAll(p.keys);
    savedSettings = shell.settings.toJson();
    expect(savedSettings.toString(), isNot(contains('made-up-0000')));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('settings: a refused key shows a short reason without the key', (tester) async {
    final p = phone();
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
      agentBackend: 'api',
      apiProfiles: [_claudeAt(anthropic.base)],
      apiActiveProfile: 'claude',
    ));
    await _open(tester, shell, p);
    await _tapKey(tester, 'api-profile-edit-claude');
    await _type(tester, 'api-key', _badKey);
    // A server that quotes the key back in its error.
    anthropic.replies.add(FakeReply.json(
      anthropicError('authentication_error', 'invalid x-api-key: $_badKey'),
      status: 401,
    ));
    final before = anthropic.requests.length;
    await _testConnection(tester, anthropic, before);
    expect(anthropic.requests.last.headers['x-api-key'], _badKey);
    final hint = _result(tester);
    expect(hint, contains('refused'));
    expect(hint.length, lessThan(90));
    expect(hint, isNot(contains('bad-9999')));
    expect(find.textContaining('ok: connected'), findsNothing);
    expect(_screenText(tester, fields: false), isNot(contains('bad-9999')));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('home chat: the real API session streams a bash call, sends the tool result, answers; a question needs you',
      () async {
    final p = phone();
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    if (savedSettings == null) {
      // When run alone.
      p.keys['anthropic'] = _key;
      await shell.updateSettings(shell.settings.copyWith(
        agentBackend: 'api',
        apiProfiles: [_claudeAt(anthropic.base)],
        apiActiveProfile: 'claude',
      ));
    } else {
      await shell.updateSettings(Settings.fromJson(savedSettings!));
    }
    expect(shell.settings.agentBackend, 'api');
    expect(shell.settings.activeApiProfile!.model, '');
    expect(shell.settings.activeApiProfile!.effort, 'low');
    final lines = <LogLine>[];
    // No apiSessionFactory: the real ApiAgentSession.
    final agent = HomeAgent(platform: p, shell: shell, log: lines.addAll, openTab: (_) async {}, submit: (_) async => null);
    addTearDown(agent.dispose);
    await agent.init();
    final states = <ActivityState>[];
    agent.activity.addListener(() => states.add(agent.activity.value.state));

    anthropic.replies
      ..add(FakeReply.sse(anthropicToolCall('echo tl-e2e-hello')))
      ..add(FakeReply.sse(anthropicAnswer(['The shell said ', 'tl-e2e-hello.'])));
    final before = anthropic.requests.length;
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'say hello from the shell'));

    final turn = anthropic.requests.sublist(before);
    expect(turn, hasLength(2));
    for (final r in turn) {
      expect(r.method, 'POST');
      expect(r.path, '/v1/messages');
      expect(r.headers['x-api-key'], _key);
      expect(r.headers['anthropic-version'], isNotEmpty);
      expect(r.body!['model'], 'claude-opus-5-5');
      expect(r.body!['stream'], isTrue);
      expect((r.body!['output_config'] as Map)['effort'], 'low');
      expect(r.body!.containsKey('speed'), isFalse);
      expect(r.body.toString(), isNot(contains('made-up-0000')));
    }
    final first = turn.first.body!['messages'] as List;
    expect(first.toString(), contains('say hello from the shell'));
    // The second request: the assistant's tool call (with its thinking), then
    // the tool's real output as a tool_result.
    final messages = turn.last.body!['messages'] as List;
    final assistant = messages[messages.length - 2] as Map;
    expect(assistant['role'], 'assistant');
    final blocks = (assistant['content'] as List).cast<Map>();
    expect(blocks.any((b) => b['type'] == 'thinking' && b['signature'] == signature1), isTrue);
    expect(blocks.any((b) => b['type'] == 'tool_use' && b['id'] == 'toolu_01Bash' && (b['input'] as Map)['command'] == 'echo tl-e2e-hello'), isTrue);
    final user = messages.last as Map;
    expect(user['role'], 'user');
    final result = (user['content'] as List).cast<Map>().singleWhere((b) => b['type'] == 'tool_result');
    expect(result['tool_use_id'], 'toolu_01Bash');
    expect('${result['content']}'.trim(), 'tl-e2e-hello');
    expect(result.containsKey('is_error'), isFalse);
    // The bash tool went through the platform's userland.
    expect(p.ran, contains(equals(['bash', '-lc', 'echo tl-e2e-hello'])));

    final log = lines.map((l) => l.text).toList();
    expect(log, contains('  › bash: echo tl-e2e-hello'));
    expect(log, contains('The shell said tl-e2e-hello.'));
    expect(log.indexOf('  › bash: echo tl-e2e-hello'), lessThan(log.indexOf('The shell said tl-e2e-hello.')));
    expect(states, contains(ActivityState.running));
    expect(states.indexOf(ActivityState.running), lessThan(states.lastIndexOf(ActivityState.done)));
    expect(agent.activity.value.state, ActivityState.done);

    // A rhetorical question in a reply is not a pending `phone ask`.
    anthropic.replies.add(FakeReply.sse(anthropicAnswer(['Done. Shall I ', 'also list the files?'])));
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'thanks'));
    expect(anthropic.requests, hasLength(before + 3));
    final third = anthropic.requests.last.body!['messages'] as List;
    expect(third.toString(), contains('say hello from the shell'));
    expect(third.toString(), contains('tool_result'));
    expect(agent.activity.value.state, ActivityState.done);

    // A key refused mid-chat, by a server quoting it: the error line hides it.
    anthropic.replies.add(FakeReply.json(anthropicError('authentication_error', 'invalid x-api-key $_key'), status: 401));
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'one more'));
    // A 400 whose message the app shows: the quoted key is hidden in it.
    anthropic.replies.add(FakeReply.json(anthropicError('invalid_request_error', 'bad header x-api-key=$_key'), status: 400));
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'and again'));
    final errors = lines.where((l) => l.kind == LineKind.error).map((l) => l.text).toList();
    expect(errors.any((e) => e.contains('refused (HTTP 401)')), isTrue);
    expect(errors.any((e) => e.contains('HTTP 400') && e.contains('bad header x-api-key=[key]')), isTrue);
    expect(errors.join('\n'), isNot(contains('made-up-0000')));

    expect(lines.map((l) => l.text).join('\n'), isNot(contains('made-up-0000')));
    expect(shell.settings.toJson().toString(), isNot(contains('made-up-0000')));
    expect(agent.activity.value.toString(), isNot(contains('made-up-0000')));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('settings: OpenAI-compatible, typed base URL with /v1, pasted key, typed model, test connection', (tester) async {
    final p = phone();
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    await _open(tester, shell, p);
    await _tapKey(tester, 'api-profile-add');

    // Three providers don't fit a phone's width: the row scrolls sideways.
    final compat = find.descendant(of: find.byKey(const ValueKey('api-provider')), matching: find.text('OpenAI-compatible'));
    await tester.ensureVisible(compat);
    await tester.pumpAndSettle();
    await tester.tap(compat);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('api-model-choice')), findsNothing);
    expect(find.byKey(const ValueKey('api-effort')), findsNothing);

    await _type(tester, 'api-base-url', '${compatible.base}/v1');
    await _type(tester, 'api-model', 'made-up-model-7b');
    expect(find.text('using: made-up-model-7b'), findsOneWidget);
    await _type(tester, 'api-key', '\n$_compatKey  ');

    compatible.replies.add(FakeReply.json({
      'id': 'chatcmpl-e2e',
      'object': 'chat.completion',
      'created': 1765400000,
      'model': 'made-up-model-7b',
      'choices': [
        {
          'index': 0,
          'message': {'role': 'assistant', 'content': 'hi'},
          'finish_reason': 'length',
        },
      ],
    }));
    final before = compatible.requests.length;
    await _testConnection(tester, compatible, before);
    final r = compatible.requests.last;
    expect(r.method, 'POST');
    expect(r.path, '/v1/chat/completions');
    expect(r.headers['authorization'], 'Bearer $_compatKey');
    expect(r.body!['model'], 'made-up-model-7b');
    expect(_result(tester), startsWith('ok: connected to 127.0.0.1'));
    await _tapKey(tester, 'api-profile-save');
    final local = shell.settings.apiProfiles.single;
    expect(local.provider, 'compatible');
    expect(local.baseUrl, '${compatible.base}/v1');
    expect(local.model, 'made-up-model-7b');
    expect(p.keys[local.keyName], _compatKey);
    expect(find.textContaining('····mnop'), findsWidgets);
    expect(_screenText(tester), isNot(contains('5555')));
    expect(shell.settings.toJson().toString(), isNot(contains('5555')));
    // Nothing went to the Anthropic server.
    expect(anthropic.requests.where((q) => q.path.contains('chat/completions')), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('round 8 e2e: real API session sends cached userland context blocks and reloads on mtime/setting change', () async {
    final userRoot = Directory.systemTemp.createTempSync('api-e2e-r8-');
    addTearDown(() => userRoot.deleteSync(recursive: true));
    File write(String rel, String text) {
      final f = File('${userRoot.path}$rel')..parent.createSync(recursive: true);
      f.writeAsStringSync(text);
      return f;
    }
    write('/usr/share/terminal-launcher/rules.md', 'R8_SHIPPED_RULES');
    write('/usr/share/terminal-launcher/skills/phone/SKILL.md', 'R8_PHONE_SKILL');
    write('/root/AGENTS.md', 'R8_OWNER_AGENTS');
    write('/root/memory/about-me.md', 'R8_ABOUT_ME');
    final lesson = write('/root/phone-lessons/demo.md', 'R8_LESSON_V1');

    final p = _Phone(userRoot.path)..keys['anthropic'] = _key;
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
      agentBackend: 'api',
      apiProfiles: [_claudeAt(anthropic.base)],
      apiActiveProfile: 'claude',
    ));
    final agent = HomeAgent(platform: p, shell: shell, log: (_) {}, openTab: (_) async {}, submit: (_) async => null);
    addTearDown(agent.dispose);
    await agent.init();

    anthropic.replies
      ..add(FakeReply.sse(anthropicAnswer(['ok1'])))
      ..add(FakeReply.sse(anthropicAnswer(['ok2'])))
      ..add(FakeReply.sse(anthropicAnswer(['ok3'])));

    final before = anthropic.requests.length;
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'turn one'));
    final req1 = anthropic.requests[before].body!;
    final sys1 = (req1['system'] as List).cast<Map>();
    expect(sys1, hasLength(2));
    expect(sys1[0]['cache_control'], {'type': 'ephemeral'});
    expect(sys1[1]['cache_control'], {'type': 'ephemeral'});
    expect(sys1[0]['text'], contains('R8_SHIPPED_RULES'));
    expect(sys1[0]['text'], isNot(contains('Ask before acting is on')));
    expect(sys1[1]['text'], contains('R8_OWNER_AGENTS'));
    expect(sys1[1]['text'], contains('R8_ABOUT_ME'));
    expect(sys1[1]['text'], contains('R8_LESSON_V1'));

    // Edit lesson file -> block 1 updates, block 0 stays identical, conversation stays intact.
    lesson.writeAsStringSync('R8_LESSON_V2');
    lesson.setLastModifiedSync(lesson.lastModifiedSync().add(const Duration(seconds: 2)));
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'turn two'));
    final req2 = anthropic.requests[before + 1].body!;
    final sys2 = (req2['system'] as List).cast<Map>();
    expect(sys2[0]['text'], sys1[0]['text']);
    expect(sys2[1]['text'], contains('R8_LESSON_V2'));
    expect((req2['messages'] as List).length, 3, reason: 'history kept across file change');

    // Turn on Ask before acting -> block 0 gains the strict rule, conversation stays intact.
    await shell.updateSettings(shell.settings.copyWith(askBeforeActing: true));
    await agent.handle(const AgentRequest(AgentRequestKind.prompt, 'turn three'));
    final req3 = anthropic.requests[before + 2].body!;
    final sys3 = (req3['system'] as List).cast<Map>();
    expect(sys3[0]['text'], contains('Ask before acting is on'));
    expect((req3['messages'] as List).length, 5);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('switching between a Claude profile and a local OpenAI-compatible one, back and forth: each request goes to its own address with its own key and model',
      () async {
    final p = phone()
      ..keys['anthropic'] = _key
      ..keys['profile.local'] = _compatKey;
    final shell = Shell(platform: p, store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(
      agentBackend: 'api',
      apiProfiles: [
        _claudeAt(anthropic.base).copyWith(model: 'claude-sonnet-5-5'),
        ApiProfile(id: 'local', name: 'PC model', provider: 'compatible', baseUrl: '${compatible.base}/v1',
            model: 'made-up-model-7b', keyName: 'profile.local'),
      ],
      apiActiveProfile: 'claude',
    ));
    final lines = <LogLine>[];
    final agent = HomeAgent(platform: p, shell: shell, log: lines.addAll, openTab: (_) async {}, submit: (_) async => null);
    addTearDown(agent.dispose);
    await agent.init();

    Future<void> ask(String prompt) => agent.handle(AgentRequest(AgentRequestKind.prompt, prompt));
    Future<void> use(String name) async {
      final r = await shell.run('agent profile $name');
      expect(r.lines.map((l) => l.text).join(), contains('profile $name'));
    }

    for (var round = 0; round < 3; round++) {
      anthropic.replies.add(FakeReply.sse(anthropicAnswer(['claude ', 'answer $round'])));
      final a0 = anthropic.requests.length, c0 = compatible.requests.length;
      await use('Claude');
      await ask('to claude $round');
      expect(anthropic.requests, hasLength(a0 + 1));
      expect(compatible.requests, hasLength(c0), reason: 'nothing to the local server');
      final ra = anthropic.requests.last;
      expect(ra.path, '/v1/messages');
      expect(ra.headers['x-api-key'], _key);
      expect(ra.body!['model'], 'claude-sonnet-5-5');
      expect(lines.last.text, 'claude answer $round');

      compatible.replies.add(FakeReply.sse(openAiAnswer(['local ', 'answer $round'])));
      await use('PC model');
      await ask('to local $round');
      expect(compatible.requests, hasLength(c0 + 1));
      expect(anthropic.requests, hasLength(a0 + 1), reason: 'nothing to the Claude server');
      final rc = compatible.requests.last;
      expect(rc.path, '/v1/chat/completions');
      expect(rc.headers['authorization'], 'Bearer $_compatKey');
      expect(rc.headers.containsKey('x-api-key'), isFalse);
      expect(rc.body!['model'], 'made-up-model-7b');
      expect(lines.last.text, 'local answer $round');
    }
    expect(lines.map((l) => l.text).join('\n'), isNot(contains('made-up-0000')));
    expect(lines.map((l) => l.text).join('\n'), isNot(contains('5555')));
  }, timeout: const Timeout(Duration(seconds: 60)));
}
