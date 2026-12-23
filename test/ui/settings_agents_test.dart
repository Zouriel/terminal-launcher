import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/settings_sheet.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

void main() {
  Future<Shell> pumpSheet(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 7000);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.reset);
    final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
    await shell.init();
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: SettingsSheet(category: SettingsCategory.agent, shell: shell),
      ),
    );
    await tester.pump();
    return shell;
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    final field = find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, text);
    await tester.pump();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('add, edit and delete an agent of your own', (tester) async {
    final shell = await pumpSheet(tester);
    expect(find.byKey(const ValueKey('custom-agent-name')), findsNothing);
    await tapKey(tester, 'custom-agent-add');

    // A bad name is refused with the reason, nothing saved.
    await type(tester, 'custom-agent-name', 'My Agent');
    await type(tester, 'custom-agent-command', 'ollama run llama3 {prompt}');
    await tapKey(tester, 'custom-agent-save');
    expect(find.textContaining('lowercase letters, digits'), findsWidgets);
    expect(shell.settings.customAgents, isEmpty);
    await type(tester, 'custom-agent-name', 'claude');
    await tapKey(tester, 'custom-agent-save');
    expect(find.text('claude is a built-in agent'), findsOneWidget);

    await type(tester, 'custom-agent-name', 'ollama');
    await type(tester, 'custom-agent-workdir', '~/ai');
    await tapKey(tester, 'custom-agent-save');
    expect(shell.settings.customAgents, const [
      CustomAgent(
        name: 'ollama',
        command: 'ollama run llama3 {prompt}',
        workdir: '~/ai',
      ),
    ]);
    expect(find.byKey(const ValueKey('custom-agent-ollama')), findsOneWidget);
    expect(find.text('ollama run llama3 {prompt}  (in ~/ai)'), findsOneWidget);
    // With more agents than fit in a row, the home chat picker becomes a list.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('agent-picker')),
        matching: find.byType(EditableText),
      ),
      findsOneWidget,
    );

    // Chosen for the home chat, then renamed: it stays chosen.
    await shell.run('agent use ollama');
    await tapKey(tester, 'custom-agent-ollama');
    expect(find.byKey(const ValueKey('custom-agent-delete')), findsOneWidget);
    await type(tester, 'custom-agent-name', 'llama');
    await type(tester, 'custom-agent-command', 'cat');
    await tapKey(tester, 'custom-agent-save');
    expect(shell.settings.customAgents.single.name, 'llama');
    expect(shell.settings.customAgents.single.command, 'cat');
    expect(shell.settings.agentBackend, 'llama');

    // Deleted: Claude takes over where it was chosen.
    await tapKey(tester, 'custom-agent-llama');
    await tapKey(tester, 'custom-agent-delete');
    expect(shell.settings.customAgents, isEmpty);
    expect(shell.settings.agentBackend, 'claude');
    expect(find.byKey(const ValueKey('custom-agent-llama')), findsNothing);
  });

  testWidgets(
    'voice by a custom voice server: target and command, empty; no API key asked; no cloud voice',
    (tester) async {
      final shell = await pumpSheet(tester);
      expect(find.text('iris'), findsNothing);
      await tapKey(tester, 'settings-tab-voice');
      expect(find.byKey(const ValueKey('speech-server-target')), findsNothing);
      await tester.tap(find.text('server'));
      await tester.pump();
      await tester.pump();
      expect(shell.settings.voiceProvider, 'server');
      expect(find.byKey(const ValueKey('speech-server-target')), findsWidgets);
      expect(
        find.byKey(const ValueKey('speech-server-command')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('voice-key-server')), findsNothing);
      expect(shell.settings.speechServerTarget, isEmpty);
      expect(shell.settings.speechServerCommand, isEmpty);
    },
  );

  testWidgets('deleting a schedule asks first', (tester) async {
    final shell = await pumpSheet(tester);
    await shell.updateSettings(
      shell.settings.copyWith(
        scheduledTasks: [
          const ScheduledTask(
            id: 's1',
            name: 'battery check',
            date: '2026-12-11',
            hour: 9,
            minute: 0,
            prompt: 'how is my battery doing',
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('settings-tab-schedules')));
    await tester.pumpAndSettle();
    await tapKey(tester, 'scheduled-task-delete-s1');
    await tester.pumpAndSettle();
    expect(find.text('Delete "battery check"?'), findsOneWidget);
    await tester.tap(find.text('cancel'));
    await tester.pumpAndSettle();
    expect(shell.settings.scheduledTasks, hasLength(1));
    await tapKey(tester, 'scheduled-task-delete-s1');
    await tester.pumpAndSettle();
    await tester.tap(find.text('delete'));
    await tester.pumpAndSettle();
    expect(shell.settings.scheduledTasks, isEmpty);
  });

  testWidgets(
    'Agent tabs keep tasks and schedules separate; repeating editor has no date field',
    (tester) async {
      final shell = await pumpSheet(tester);
      await shell.updateSettings(
        shell.settings.copyWith(
          namedTasks: [
            const NamedTaskSummary(
              slug: 'long-value',
              name: 'Long value task',
              preview: 'A deliberately long preview which must wrap instead of clipping in settings.',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('agent-settings-tabs')),
          matching: find.text('tasks'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Long value task'), findsOneWidget);
      expect(
        find.textContaining('deliberately long preview which must wrap'),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('agent-settings-tabs')),
          matching: find.text('schedules'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('scheduled-task-add')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('schedule-datetime-picker')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('schedule-repeat-picker')),
          matching: find.text('daily'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('schedule-datetime-picker')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('schedule-time-input')), findsOneWidget);
      expect(find.text('use recorded'), findsNothing);

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('schedule-repeat-picker')),
          matching: find.text('monthly'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('schedule-day-of-month-picker')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('schedule-datetime-picker')),
        findsNothing,
      );
    },
  );
}
