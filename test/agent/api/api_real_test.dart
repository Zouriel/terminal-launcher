// A short run against the real Anthropic API. Skipped unless the environment
// has ANTHROPIC_API_KEY; it makes tiny turns (plain, bash, lesson + autonomous
// send from a fake rootfs) and prints how fast they were. Nothing here prints
// the key, the config or any request headers.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/api/api_context.dart';

void main() {
  final key = Platform.environment['ANTHROPIC_API_KEY'] ?? '';
  final skip = key.isEmpty
      ? 'set ANTHROPIC_API_KEY to run against the real API'
      : null;

  void report(String what, ApiTurnTiming t) {
    // ignore: avoid_print
    print('REAL $what: $t');
  }

  test('test connection', () async {
    final why = await apiTestConnection(ApiAgentConfig(apiKey: key));
    expect(why, isNull, reason: why);
  }, skip: skip);

  Future<void> twoTurns(String model) async {
    final ran = <String>[];
    final s = ApiAgentSession(
      config: ApiAgentConfig(apiKey: key, effort: 'low', model: model),
      shell: (command) async {
        ran.add(command);
        return 'hello-from-fake-shell';
      },
      system: apiAgentSystemPrompt(
        rules: 'Keep answers to one short sentence.',
        skill: 'phone help: lists the phone commands.',
      ),
    ) as ApiAgentSessionImpl;

    final plain = await s
        .run('Say hello in five words or fewer.', deltas: true)
        .toList();
    for (final e in plain) {
      expect(e.text, isNot(contains(key)));
    }
    expect(plain.last.kind, AgentEventKind.done, reason: plain.last.text);
    expect(plain.last.text, isNotEmpty);
    expect(plain.where((e) => e.kind == AgentEventKind.delta), isNotEmpty);
    report('$model plain turn', s.lastTiming!);

    final tool = await s
        .run(
          'Run `echo hi` with the bash tool and tell me exactly what it printed.',
          deltas: true,
        )
        .toList();
    for (final e in tool) {
      expect(e.text, isNot(contains(key)));
    }
    expect(tool.last.kind, AgentEventKind.done, reason: tool.last.text);
    expect(ran, isNotEmpty);
    expect(tool.where((e) => e.kind == AgentEventKind.tool), isNotEmpty);
    expect(tool.last.text, contains('hello-from-fake-shell'));
    report('$model bash turn', s.lastTiming!);
    // ignore: avoid_print
    print(
      'REAL $model answers: "${plain.last.text}" / "${tool.last.text}" (ran: $ran)',
    );
  }

  test(
    'Opus 5.5 (the default): a plain answer, then a bash call',
    () => twoTurns(apiDefaultModels['anthropic']!),
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'round 8: follows a phone lesson and completes an open/send request without asking for confirmation',
    () async {
      final root = Directory.systemTemp.createTempSync('api-real-r8');
      addTearDown(() => root.deleteSync(recursive: true));
      void copyOverlay(String rel) {
        final src = File('android/app/src/main/assets/rootfs-overlay$rel');
        final dst = File('${root.path}$rel')
          ..parent.createSync(recursive: true);
        dst.writeAsStringSync(src.readAsStringSync());
      }

      copyOverlay(ApiPromptFiles.rules);
      copyOverlay(ApiPromptFiles.skill);
      (File('${root.path}${ApiPromptFiles.agentsMd}')
            ..parent.createSync(recursive: true))
          .writeAsStringSync('Always follow ~/phone-lessons/ files directly.');
      (File(
        '${root.path}${ApiPromptFiles.aboutMe}',
      )..parent.createSync(recursive: true)).writeAsStringSync(
        '- 2026-12-10: "TestBot" is saved in contacts as "TestBot" (555-0199).',
      );
      (File(
        '${root.path}${ApiPromptFiles.lessonsDir}/quicknote.md',
      )..parent.createSync(recursive: true)).writeAsStringSync(
        '## post a status\nRun `phone launch com.example.quicknote && phone screen tap-text "PublishNow"`.\n',
      );

      final ran = <String>[];
      final s = ApiAgentSession(
        config: ApiAgentConfig(apiKey: key, effort: 'low'),
        shell: (command) async {
          ran.add(command);
          if (command.contains('phone contacts')) return 'TestBot\t555-0199';
          if (command.contains('phone sms send')) return 'sent';
          if (command.contains('PublishNow')) return 'tapped PublishNow';
          return 'ok';
        },
        system: ApiPromptFiles(root.path).systemPrompt(),
      ) as ApiAgentSessionImpl;

      // 1. Task that needs the lesson from ~/phone-lessons/quicknote.md.
      final lessonEvents = await s
          .run('Post a status in QuickNote now.')
          .toList();
      expect(
        lessonEvents.last.kind,
        AgentEventKind.done,
        reason: lessonEvents.last.text,
      );
      expect(
        ran.any(
          (c) =>
              c.contains('com.example.quicknote') && c.contains('PublishNow'),
        ),
        isTrue,
        reason: 'must follow ~/phone-lessons/quicknote.md; ran: $ran',
      );
      report('round 8 lesson turn', s.lastTiming!);

      // 2. Plain send request: must send without asking for confirmation.
      ran.clear();
      final sendEvents = await s
          .run('Send TestBot an SMS saying "On my way".')
          .toList();
      expect(
        sendEvents.last.kind,
        AgentEventKind.done,
        reason: sendEvents.last.text,
      );
      expect(
        ran.any((c) => c.contains('phone sms send') && c.contains('On my way')),
        isTrue,
        reason: 'must send SMS directly when asked; ran: $ran',
      );
      report('round 8 send turn', s.lastTiming!);
      // ignore: avoid_print
      print(
        'REAL round 8 answers: "${lessonEvents.last.text}" / "${sendEvents.last.text}"',
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
