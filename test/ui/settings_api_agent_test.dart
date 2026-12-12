import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/settings_sheet.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

void main() {
  testWidgets('API drawer: Anthropic + Opus 5.5 preselected, key saved trimmed and hidden, fast only for opus, test connection', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
    await shell.init();
    String? saved;
    ApiAgentConfig? tested;
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: SettingsSheet(
        category: SettingsCategory.agent,
        shell: shell,
        controller: scrollController,
        apiKeyRead: (_) async => saved,
        apiKeyWrite: (_, key) async => saved = key,
        apiConnectionTest: (config) async {
          tested = config;
          return null;
        },
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey('api-provider')), findsNothing);
    // Five built-in agents: the picker is a list (a row of five would not fit).
    await tester.tap(find.byKey(const ValueKey('agent-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('api').last);
    await tester.pumpAndSettle();
    expect(shell.settings.agentBackend, 'api');
    expect(find.text('Anthropic'), findsOneWidget);
    expect(find.text('opus 5.5'), findsOneWidget);
    expect(find.text('using: claude-opus-5-5'), findsOneWidget, reason: 'Opus 5.5 is the default (round 8)');
    expect(find.byKey(const ValueKey('api-fast')), findsOneWidget, reason: 'fast mode exists on Opus');
    final keyField = find.descendant(of: find.byKey(const ValueKey('api-key')), matching: find.byType(EditableText));
    // Any non-empty key is accepted (no prefix check).
    await tester.enterText(keyField, '  made-up-usr-key-1234\n');
    await tester.tap(find.byKey(const ValueKey('api-key-save')));
    await tester.pumpAndSettle();
    expect(saved, 'made-up-usr-key-1234');
    expect(find.textContaining('····1234'), findsWidgets);
    expect(find.textContaining('made-up-usr-key'), findsNothing);
    expect(shell.settings.toJson().toString(), isNot(contains('made-up-usr-key')));
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('api-test')));
    await tester.pumpAndSettle();
    expect(find.text('ok: connected'), findsOneWidget);
    expect(tested!.effectiveModel, 'claude-opus-5-5');
    expect(tested!.apiKey, 'made-up-usr-key-1234');
    expect(tested!.effort, 'low');
    // Haiku: saved as picked (a later default change never moves it); no fast toggle.
    await tester.drag(find.byType(Scrollable).last, const Offset(0, 600));
    await tester.pumpAndSettle();
    final haiku = find.descendant(of: find.byKey(const ValueKey('api-model-choice')), matching: find.text('haiku 5.5'));
    await tester.ensureVisible(haiku);
    await tester.pumpAndSettle();
    await tester.tap(haiku);
    await tester.pumpAndSettle();
    expect(shell.settings.apiModel, 'claude-haiku-5-5');
    expect(find.byKey(const ValueKey('api-fast')), findsNothing);
    // Picking the default model saves it too, not an empty "default".
    final opus = find.descendant(of: find.byKey(const ValueKey('api-model-choice')), matching: find.text('opus 5.5'));
    await tester.ensureVisible(opus);
    await tester.pumpAndSettle();
    await tester.tap(opus);
    await tester.pumpAndSettle();
    expect(shell.settings.apiModel, 'claude-opus-5-5');
  });

  testWidgets('API drawer: a failed connection test shows the reason', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(agentBackend: 'api'));
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: SettingsSheet(
        category: SettingsCategory.agent,
        shell: shell,
        controller: scrollController,
        apiKeyRead: (_) async => 'x',
        apiConnectionTest: (config) async => 'the API key was refused',
      ),
    ));
    await tester.pumpAndSettle();
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('api-test')));
    await tester.pumpAndSettle();
    expect(find.text('the API key was refused'), findsOneWidget);
  });

  testWidgets('API drawer: a failed key save or clear says so in the key row, without the key', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
    await shell.init();
    await shell.updateSettings(shell.settings.copyWith(agentBackend: 'api'));
    var failWrite = true;
    String? saved;
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: SettingsSheet(
        category: SettingsCategory.agent,
        shell: shell,
        apiKeyRead: (_) async => saved,
        apiKeyWrite: (_, key) async {
          // A platform error that (wrongly) carries the key in its text.
          if (failWrite) throw StateError('keystore refused $key');
          saved = key;
        },
        apiKeyDelete: (_) async => throw StateError('keystore refused'),
      ),
    ));
    await tester.pumpAndSettle();
    final keyField = find.descendant(of: find.byKey(const ValueKey('api-key')), matching: find.byType(EditableText));
    await tester.enterText(keyField, 'made-up-usr-key-5678');
    await tester.tap(find.byKey(const ValueKey('api-key-save')));
    await tester.pumpAndSettle();
    expect(find.text("couldn't save the key; try again"), findsOneWidget);
    expect(find.text('kept encrypted on this phone only'), findsNothing);
    expect(find.textContaining('keystore refused'), findsNothing);
    expect(saved, isNull);
    // A retry that works clears the message.
    failWrite = false;
    await tester.tap(find.byKey(const ValueKey('api-key-save')));
    await tester.pumpAndSettle();
    expect(saved, 'made-up-usr-key-5678');
    expect(find.text("couldn't save the key; try again"), findsNothing);
    expect(find.textContaining('····5678'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('api-key-clear')));
    await tester.pumpAndSettle();
    expect(find.text("couldn't clear the key; try again"), findsOneWidget);
    expect(find.textContaining('made-up-usr-key'), findsNothing);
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
