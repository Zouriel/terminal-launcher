import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/settings_sheet.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

Finder _field(String key) =>
    find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText));

/// Every string on screen: texts, and what the text fields hold.
String _screenText(WidgetTester tester) => [
      for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? t.textSpan?.toPlainText() ?? '',
      for (final r in tester.widgetList<RichText>(find.byType(RichText))) r.text.toPlainText(),
      for (final e in tester.widgetList<EditableText>(find.byType(EditableText))) e.controller.text,
    ].join('\n');

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
  await tester.enterText(_field(key), text);
  await tester.pumpAndSettle();
}

/// The drawer on a phone-sized screen, with an in-memory key store.
Future<Shell> _open(
  WidgetTester tester, {
  required Map<String, String> keys,
  Settings? settings,
  List<ApiAgentConfig>? tested,
  Future<String?> Function(ApiAgentConfig)? test,
  bool failWrite = false,
}) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
  await shell.init();
  if (settings != null) await shell.updateSettings(settings);
  await tester.pumpWidget(UiApp(
    theme: UiThemeName.dark,
    home: SettingsSheet(
      category: SettingsCategory.agent,
      shell: shell,
      apiKeyRead: (name) async => keys[name],
      apiKeyWrite: (name, key) async {
        // A platform error that (wrongly) carries the key in its text.
        if (failWrite) throw StateError('keystore refused $key');
        keys[name] = key;
      },
      apiKeyDelete: (name) async => keys.remove(name),
      apiConnectionTest: (config) async {
        tested?.add(config);
        return test == null ? null : await test(config);
      },
    ),
  ));
  await tester.pumpAndSettle();
  return shell;
}

void main() {
  testWidgets('API profiles: empty state, add Claude (Opus 5.5 preselected), key saved trimmed and hidden, test, save', (tester) async {
    final keys = <String, String>{};
    final tested = <ApiAgentConfig>[];
    final shell = await _open(tester, keys: keys, tested: tested);
    expect(find.byKey(const ValueKey('api-profiles-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('api-provider')), findsNothing, reason: 'no editor until asked');

    await _tap(tester, find.byKey(const ValueKey('api-profile-add')));
    expect(find.byKey(const ValueKey('api-profiles-empty')), findsNothing);
    // A new profile: Claude, Anthropic, Opus 5.5 by default, fast mode offered.
    expect(tester.widget<EditableText>(_field('api-profile-name')).controller.text, 'Claude');
    expect(find.descendant(of: find.byKey(const ValueKey('api-model-choice')), matching: find.text('opus 5.5')), findsOneWidget);
    expect(find.text('using: claude-opus-5-5'), findsOneWidget);
    expect(find.byKey(const ValueKey('api-fast')), findsOneWidget);
    expect(find.text('empty: https://api.anthropic.com'), findsOneWidget);

    await _type(tester, 'api-key', '  made-up-usr-key-1234\n');
    await _tap(tester, find.byKey(const ValueKey('api-test')));
    expect(tested.single.effectiveModel, 'claude-opus-5-5');
    expect(tested.single.effectiveBaseUrl, 'https://api.anthropic.com');
    expect(tested.single.apiKey, 'made-up-usr-key-1234');
    expect(find.text('ok: connected to api.anthropic.com, claude-opus-5-5'), findsOneWidget);
    expect(keys, isEmpty, reason: 'nothing saved before "save"');

    await _tap(tester, find.byKey(const ValueKey('api-profile-save')));
    final p = shell.settings.apiProfiles.single;
    expect(p.name, 'Claude');
    expect(p.provider, 'anthropic');
    expect(p.baseUrl, '');
    expect(p.keyName, ApiProfile.keyNameFor(p.id));
    expect(keys[p.keyName], 'made-up-usr-key-1234');
    expect(shell.settings.apiActiveProfile, p.id, reason: 'the first profile is the one in use');
    expect(find.byKey(ValueKey('api-profile-${p.id}')), findsOneWidget);
    expect(find.textContaining('····1234'), findsWidgets);
    expect(_screenText(tester), isNot(contains('made-up-usr-key')));
    expect(shell.settings.toJson().toString(), isNot(contains('made-up-usr-key')));
  });

  testWidgets('thinking: compatible profiles only; hint per endpoint; saved; effort with OpenRouter on', (tester) async {
    final shell = await _open(
      tester,
      keys: {},
      settings: const Settings(
        agentBackend: 'api',
        apiProfiles: [
          ApiProfile(id: 'claude', name: 'Claude', keyName: 'anthropic'),
          ApiProfile(id: 'r', name: 'Router', provider: 'compatible', baseUrl: 'https://openrouter.ai/api/v1', model: 'm', keyName: 'r'),
        ],
        apiActiveProfile: 'r',
      ),
    );
    final row = find.byKey(const ValueKey('api-thinking'));
    Finder choice(String label) => find.descendant(of: row, matching: find.text(label));

    await _tap(tester, find.byKey(const ValueKey('api-profile-edit-claude')));
    expect(row, findsNothing);
    await _tap(tester, find.byKey(const ValueKey('api-profile-cancel')));

    await _tap(tester, find.byKey(const ValueKey('api-profile-edit-r')));
    expect(row, findsOneWidget);
    expect(find.text("the model's own default"), findsOneWidget);
    expect(find.byKey(const ValueKey('api-effort')), findsNothing);
    await _tap(tester, choice('on'));
    expect(find.byKey(const ValueKey('api-effort')), findsOneWidget);
    await _tap(tester, choice('off'));
    expect(find.byKey(const ValueKey('api-effort')), findsNothing);
    expect(find.text('this endpoint may ignore it'), findsNothing);
    await _type(tester, 'api-base-url', 'http://192.0.2.7:8080/v1');
    expect(find.text('this endpoint may ignore it'), findsOneWidget);
    await _type(tester, 'api-base-url', 'https://openrouter.ai/api/v1');
    await _tap(tester, find.byKey(const ValueKey('api-profile-save')));
    expect(shell.settings.apiProfile('r')!.thinking, 'off');
    expect(shell.settings.apiProfile('claude')!.thinking, 'default');
  });

  testWidgets('API profiles: a local OpenAI-compatible profile next to Claude; each keeps its own address, key and model; one tap switches', (tester) async {
    final keys = <String, String>{'anthropic': 'made-up-claude-key-aaaa'};
    final shell = await _open(
      tester,
      keys: keys,
      settings: const Settings(
        agentBackend: 'claude',
        apiProfiles: [ApiProfile(id: 'claude', name: 'Claude', model: 'claude-sonnet-5-5', keyName: 'anthropic')],
        apiActiveProfile: 'claude',
      ),
    );
    expect(find.textContaining('(picked)'), findsOneWidget, reason: 'home chat is not the API agent yet');
    await _tap(tester, find.byKey(const ValueKey('api-profile-add')));
    await _tap(tester, find.descendant(of: find.byKey(const ValueKey('api-provider')), matching: find.text('OpenAI-compatible')));
    expect(tester.widget<EditableText>(_field('api-profile-name')).controller.text, 'OpenAI-compatible');
    expect(find.byKey(const ValueKey('api-model-choice')), findsNothing);
    expect(find.byKey(const ValueKey('api-effort')), findsNothing);
    await _type(tester, 'api-profile-name', 'PC model');
    // Saving needs an address and a model.
    await _tap(tester, find.byKey(const ValueKey('api-profile-save')));
    expect(find.text("add your server's address (base URL)"), findsOneWidget);
    await _type(tester, 'api-base-url', 'http://192.0.2.7:8080/v1');
    await _tap(tester, find.byKey(const ValueKey('api-profile-save')));
    expect(find.text('add the model id your server runs'), findsOneWidget);
    await _type(tester, 'api-model', 'made-up-model-7b');
    await _type(tester, 'api-key', 'made-up-pc-token-bbbb');
    await _tap(tester, find.byKey(const ValueKey('api-profile-save')));

    final local = shell.settings.apiProfiles.firstWhere((p) => p.name == 'PC model');
    expect(local.provider, 'compatible');
    expect(local.baseUrl, 'http://192.0.2.7:8080/v1');
    expect(local.model, 'made-up-model-7b');
    expect(keys[local.keyName], 'made-up-pc-token-bbbb');
    // Claude is untouched: no shared address, model or key.
    final claude = shell.settings.apiProfile('claude')!;
    expect(claude.baseUrl, '');
    expect(claude.model, 'claude-sonnet-5-5');
    expect(keys['anthropic'], 'made-up-claude-key-aaaa');
    expect(shell.settings.apiActiveProfile, 'claude', reason: 'adding one does not switch');

    // One tap on a row: that profile answers the home chat.
    await _tap(tester, find.byKey(ValueKey('api-profile-${local.id}')));
    expect(shell.settings.agentBackend, 'api');
    expect(shell.settings.apiActiveProfile, local.id);
    expect(find.text('PC model  (in use)'), findsOneWidget);
    expect(find.text('API profile: PC model'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('api-profile-claude')));
    expect(shell.settings.apiActiveProfile, 'claude');
    expect(find.text('Claude  (in use)'), findsOneWidget);
    expect(shell.settings.apiProfile('claude'), claude);
    expect(_screenText(tester), isNot(contains('made-up-claude-key')));
    expect(_screenText(tester), isNot(contains('made-up-pc-token')));
  });

  testWidgets('API profiles: edit, rename, duplicate (key copied), delete asks first and removes the key', (tester) async {
    final keys = <String, String>{'anthropic': 'made-up-claude-key-aaaa'};
    final shell = await _open(
      tester,
      keys: keys,
      settings: const Settings(
        agentBackend: 'api',
        apiProfiles: [ApiProfile(id: 'claude', name: 'Claude', keyName: 'anthropic')],
        apiActiveProfile: 'claude',
      ),
    );
    await _tap(tester, find.byKey(const ValueKey('api-profile-edit-claude')));
    expect(find.text('saved ····aaaa (encrypted)'), findsOneWidget);
    await _type(tester, 'api-profile-name', 'Claude work');
    await _tap(tester, find.byKey(const ValueKey('api-profile-save')));
    expect(shell.settings.apiProfile('claude')!.name, 'Claude work');

    await _tap(tester, find.byKey(const ValueKey('api-profile-edit-claude')));
    await _tap(tester, find.byKey(const ValueKey('api-profile-duplicate')));
    expect(shell.settings.apiProfiles, hasLength(2));
    final copy = shell.settings.apiProfiles.last;
    expect(copy.name, 'Claude work copy');
    expect(copy.keyName, isNot('anthropic'));
    expect(keys[copy.keyName], 'made-up-claude-key-aaaa');
    // The copy is open; delete asks once more.
    await _tap(tester, find.byKey(const ValueKey('api-profile-delete')));
    expect(find.text('really delete?'), findsOneWidget);
    expect(shell.settings.apiProfiles, hasLength(2));
    await _tap(tester, find.byKey(const ValueKey('api-profile-delete')));
    expect(shell.settings.apiProfiles.map((p) => p.id), ['claude']);
    expect(keys.containsKey(copy.keyName), isFalse);
    expect(keys['anthropic'], 'made-up-claude-key-aaaa');
    // Deleting the one in use leaves none in use.
    await _tap(tester, find.byKey(const ValueKey('api-profile-edit-claude')));
    await _tap(tester, find.byKey(const ValueKey('api-profile-delete')));
    await _tap(tester, find.byKey(const ValueKey('api-profile-delete')));
    expect(shell.settings.apiProfiles, isEmpty);
    expect(shell.settings.apiActiveProfile, '');
    expect(find.byKey(const ValueKey('api-profiles-empty')), findsOneWidget);
    expect(find.text('API profile: none yet'), findsOneWidget);
  });

  testWidgets('API profiles: a failed connection test shows the reason inline', (tester) async {
    await _open(
      tester,
      keys: {'anthropic': 'x'},
      settings: const Settings(
        agentBackend: 'api',
        apiProfiles: [ApiProfile(id: 'claude', name: 'Claude', keyName: 'anthropic')],
        apiActiveProfile: 'claude',
      ),
      test: (config) async => 'the API key was refused',
    );
    await _tap(tester, find.byKey(const ValueKey('api-profile-edit-claude')));
    await _tap(tester, find.byKey(const ValueKey('api-test')));
    expect(find.text('failed: the API key was refused'), findsOneWidget);
  });

  testWidgets('API profiles: a failed key save says so, without the key, and saves nothing', (tester) async {
    final keys = <String, String>{};
    final shell = await _open(tester, keys: keys, failWrite: true);
    await _tap(tester, find.byKey(const ValueKey('api-profile-add')));
    await _type(tester, 'api-key', 'made-up-usr-key-5678');
    await _tap(tester, find.byKey(const ValueKey('api-profile-save')));
    expect(find.text("couldn't save the key; try again"), findsOneWidget);
    expect(find.textContaining('keystore refused'), findsNothing);
    expect(keys, isEmpty);
    expect(shell.settings.apiProfiles, isEmpty);
  });

  testWidgets('API profiles: a profile with no key says so when tested, without a request', (tester) async {
    final tested = <ApiAgentConfig>[];
    await _open(tester, keys: {}, tested: tested);
    await _tap(tester, find.byKey(const ValueKey('api-profile-add')));
    await _tap(tester, find.byKey(const ValueKey('api-test')));
    expect(find.text('failed: no API key'), findsOneWidget);
    expect(tested, isEmpty);
  });

  test('round 8: an API user who had the old default (Haiku, saved empty) keeps Haiku; new setups get Opus', () {
    // Saved by 1.10.35 or earlier with the API agent in use and no model picked
    // (or Haiku picked, which saved an empty model): still Haiku.
    expect(Settings.fromJson({'agentBackend': 'api', 'apiProvider': 'anthropic', 'apiModel': ''}).apiModel, 'claude-haiku-5-5');
    expect(Settings.fromJson({'agentBackend': 'api', 'apiProvider': 'anthropic'}).apiModel, 'claude-haiku-5-5');
    // An explicit pick stays as it was.
    expect(Settings.fromJson({'agentBackend': 'api', 'apiProvider': 'anthropic', 'apiModel': 'claude-sonnet-5-5'}).apiModel,
        'claude-sonnet-5-5');
    // Not using the API agent, another provider, or a fresh install: the new default.
    expect(Settings.fromJson({'agentBackend': 'claude', 'apiProvider': 'anthropic', 'apiModel': ''}).apiModel, '');
    expect(Settings.fromJson({'agentBackend': 'api', 'apiProvider': 'openai', 'apiModel': ''}).apiModel, '');
    expect(Settings.fromJson(const {}).apiModel, '');
    // Saved from now on: the empty default stays the default (no pin on reload).
    final now = const Settings(agentBackend: 'api').toJson();
    expect(Settings.fromJson(now).apiModel, '');
    final pinned = Settings.fromJson({'agentBackend': 'api', 'apiModel': ''});
    expect(Settings.fromJson(pinned.toJson()).apiModel, 'claude-haiku-5-5');
  });

  test('API settings round-trip and never contain the key', () {
    final settings = const Settings(apiProvider: 'openai', apiModel: 'gpt-5', apiEffort: 'high', apiFast: true);
    final json = settings.toJson();
    expect(json['apiProvider'], 'openai');
    expect(Settings.fromJson(json).apiModel, 'gpt-5');
    expect(json.containsKey('apiKey'), isFalse);
    expect(Settings().agentBackend, 'claude');
    expect(const Settings().apiProvider, 'anthropic');
    expect(const Settings().apiModel, '');
    expect(const Settings().apiEffort, 'low');
    expect(const Settings().askBeforeActing, isFalse);
    expect(Settings.fromJson(const Settings(askBeforeActing: true).toJson()).askBeforeActing, isTrue);
    expect(apiDefaultModels['anthropic'], 'claude-opus-5-5');
  });

  group('upgrade from 1.10.51 (one shared base URL and model)', () {
    test('the reported state: Claude in use, the local server address left behind; Claude gets its own default address back', () {
      final s = Settings.fromJson({
        'agentBackend': 'api',
        'apiProvider': 'anthropic',
        'apiModel': 'claude-sonnet-5-5',
        'apiModelDefaults': 2,
        'apiBaseUrl': 'http://192.0.2.7:8080/v1',
        'apiEffort': 'medium',
        'apiFast': false,
      });
      expect(s.apiProfiles.map((p) => p.id), ['anthropic', 'compatible']);
      final claude = s.activeApiProfile!;
      expect(claude.name, 'Claude');
      expect(claude.provider, 'anthropic');
      expect(claude.baseUrl, '', reason: 'the shared address belonged to OpenAI-compatible');
      expect(claude.model, 'claude-sonnet-5-5');
      expect(claude.effort, 'medium');
      expect(claude.keyName, 'anthropic', reason: 'the key stays where 1.10.51 saved it');
      final local = s.apiProfile('compatible')!;
      expect(local.baseUrl, 'http://192.0.2.7:8080/v1');
      expect(local.keyName, 'compatible');
      expect(s.apiKeysToAdopt, isTrue);
      final config = apiConfigForProfile(claude, 'k');
      expect(config.effectiveBaseUrl, 'https://api.anthropic.com');
    });

    test('OpenAI-compatible in use keeps its address and model; a saved Claude key gets its own profile', () async {
      final s = Settings.fromJson({
        'agentBackend': 'api',
        'apiProvider': 'compatible',
        'apiModel': 'made-up-model-7b',
        'apiModelDefaults': 2,
        'apiBaseUrl': 'http://192.0.2.7:8080/v1',
      });
      expect(s.apiProfiles.single.provider, 'compatible');
      expect(s.apiProfiles.single.model, 'made-up-model-7b');
      expect(s.apiProfiles.single.baseUrl, 'http://192.0.2.7:8080/v1');
      final keys = {'anthropic': 'made-up-claude-key', 'compatible': 'made-up-token'};
      final adopted = await s.adoptLegacyApiKeys((name) async => keys.containsKey(name));
      expect(adopted.apiProfiles.map((p) => '${p.name}/${p.keyName}/${p.baseUrl}'),
          ['Claude/anthropic/', 'OpenAI-compatible/compatible/http://192.0.2.7:8080/v1']);
      expect(adopted.activeApiProfile!.provider, 'compatible', reason: 'active = whatever was active');
      expect(adopted.apiKeysToAdopt, isFalse);
      // Saved and read again: no second migration.
      final again = Settings.fromJson(adopted.toJson());
      expect(again.apiProfiles, adopted.apiProfiles);
      expect(again.apiActiveProfile, adopted.apiActiveProfile);
      expect(again.apiKeysToAdopt, isFalse);
      expect(adopted.toJson().toString(), isNot(contains('made-up-claude-key')));
    });

    test('never used the API agent: no profile unless a key was saved', () async {
      final s = Settings.fromJson({'agentBackend': 'claude', 'apiProvider': 'anthropic', 'apiModel': '', 'apiModelDefaults': 2, 'apiBaseUrl': ''});
      expect(s.apiProfiles, isEmpty);
      expect(s.activeApiProfile, isNull);
      final none = await s.adoptLegacyApiKeys((_) async => false);
      expect(none.apiProfiles, isEmpty);
      expect(none.apiKeysToAdopt, isFalse);
      final keyed = await s.adoptLegacyApiKeys((name) async => name == 'anthropic');
      expect(keyed.apiProfiles.single.keyName, 'anthropic');
      expect(keyed.apiActiveProfile, 'anthropic');
    });

    test('a key store that fails leaves the adoption for next time', () async {
      final s = Settings.fromJson({'agentBackend': 'claude'});
      final r = await s.adoptLegacyApiKeys((_) async => throw StateError('locked'));
      expect(r.apiKeysToAdopt, isTrue);
    });

    test('fresh install: nothing to adopt', () {
      expect(const Settings().apiKeysToAdopt, isFalse);
      expect(Settings.fromJson(const Settings().toJson()).apiKeysToAdopt, isFalse);
    });

    test('profiles are read tolerantly', () {
      final s = Settings.fromJson({
        'apiProfiles': [
          {'id': 'a', 'name': 'A', 'provider': 'anthropic'},
          {'id': 'a', 'name': 'dup', 'provider': 'anthropic'},
          {'id': 'b', 'name': 'B', 'provider': 'nope'},
          'junk',
          {'id': 'c', 'provider': 'compatible', 'baseUrl': ' http://x/v1 ', 'effort': 'wild'},
        ],
        'apiActiveProfile': 'gone',
      });
      expect(s.apiProfiles.map((p) => p.id), ['a', 'c']);
      expect(s.apiProfile('a')!.keyName, 'profile.a');
      expect(s.apiProfile('c')!.baseUrl, 'http://x/v1');
      expect(s.apiProfile('c')!.effort, 'low');
      expect(s.apiActiveProfile, '');
    });
  });

  testWidgets('round 8: Ask before acting switch defaults off and toggles on in agent drawer', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
    await shell.init();
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: SettingsSheet(category: SettingsCategory.agent, shell: shell),
    ));
    await tester.pump();
    expect(shell.settings.askBeforeActing, isFalse);
    final row = find.byKey(const ValueKey('ask-before-acting'));
    expect(row, findsOneWidget);
    final sw = find.descendant(of: row, matching: find.byType(UiSwitch));
    await tester.tap(sw);
    await tester.pumpAndSettle();
    expect(shell.settings.askBeforeActing, isTrue);
  });
}
