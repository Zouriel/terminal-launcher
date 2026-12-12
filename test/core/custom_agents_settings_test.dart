import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';

import '../engine/shell_test.dart' show FakePlatform;

void main() {
  const ollama = CustomAgent(name: 'ollama', command: 'ollama run llama3 {prompt}', workdir: '~/ai');
  const echo = CustomAgent(name: 'echo-bot', command: 'cat');

  group('settings: custom agents', () {
    test('defaults: no custom agents, and no cloud voice', () {
      const s = Settings();
      expect(s.customAgents, isEmpty);
      expect(s.agentChoices, ['claude', 'codex', 'agy', 'grok', 'api']);
      expect(Settings.voiceProviders, isNot(contains('iris')));
    });

    test('round trip through JSON (as saved and exported)', () {
      final s = const Settings().copyWith(
        customAgents: const [ollama, echo],
        agentBackend: 'ollama',
        voiceProvider: 'server',
      );
      final back = Settings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>);
      expect(back.customAgents, const [ollama, echo]);
      expect(back.agentBackend, 'ollama');
      expect(back.voiceProvider, 'server');
      expect(back.customAgent('ollama')!.workdir, '~/ai');
      expect(back.agentChoices, ['claude', 'codex', 'agy', 'grok', 'api', 'ollama', 'echo-bot']);
      expect(back.customAgent('claude'), isNull);
    });

    test('bad entries are dropped; a choice of an agent that is gone falls back to claude', () {
      final back = Settings.fromJson({
        'customAgents': [
          {'name': 'ok', 'command': 'cat'},
          {'name': 'ok', 'command': 'echo twice'}, // the same name again
          {'name': 'claude', 'command': 'cat'}, // a built-in's name
          {'name': 'Bad Name', 'command': 'cat'},
          {'name': 'empty', 'command': '  '},
          {'name': 'nocommand'},
          'not a map',
        ],
        'agentBackend': 'gone',
        'voiceProvider': 'iris', // an older build's cloud voice
      });
      expect(back.customAgents.map((c) => c.name), ['ok']);
      expect(back.customAgents.single.command, 'cat');
      expect(back.agentBackend, 'claude');
      expect(back.voiceProvider, 'agent');
    });

    test('names: lowercase, short, not a built-in, not taken', () {
      expect(CustomAgent.nameProblem('my-agent_2', const []), isNull);
      expect(CustomAgent.nameProblem('', const []), isNotNull);
      expect(CustomAgent.nameProblem('Caps', const []), isNotNull);
      expect(CustomAgent.nameProblem('has space', const []), isNotNull);
      expect(CustomAgent.nameProblem('-dash', const []), isNotNull);
      expect(CustomAgent.nameProblem('a' * 25, const []), isNotNull);
      for (final b in ['claude', 'codex', 'agy', 'agent']) {
        expect(CustomAgent.nameProblem(b, const []), contains('built-in'));
      }
      expect(CustomAgent.nameProblem('mine', const ['mine']), contains('already'));
    });

    test('the prompt goes by placeholder or on the input', () {
      expect(ollama.promptInCommand, isTrue);
      expect(echo.promptInCommand, isFalse);
    });
  });

  group('the shell', () {
    Future<Shell> shell() async {
      final s = Shell(platform: FakePlatform(), store: MemoryFileStore());
      await s.init();
      return s;
    }

    test('agent use takes a custom agent; an unknown name is refused', () async {
      final sh = await shell();
      expect((await sh.updateSettings(sh.settings.copyWith(customAgents: const [ollama]))).lines.single.kind,
          isNot(LineKind.error));
      final r = await sh.run('agent use ollama');
      expect(sh.settings.agentBackend, 'ollama');
      expect(r.lines.single.text, contains('your command: ollama run llama3 {prompt}'));
      final bad = await sh.run('agent use nobody');
      expect(bad.lines.single.text, contains('claude|codex|agy|grok|api|ollama'));
      expect(sh.settings.agentBackend, 'ollama');
    });

    test('settings that name a missing agent, or a bad one, are refused', () async {
      final sh = await shell();
      var r = await sh.updateSettings(sh.settings.copyWith(agentBackend: 'ghost'));
      expect(r.lines.single.kind, LineKind.error);
      r = await sh.updateSettings(sh.settings.copyWith(customAgents: const [CustomAgent(name: 'codex', command: 'x')]));
      expect(r.lines.single.text, contains('built-in'));
      r = await sh.updateSettings(sh.settings.copyWith(customAgents: const [ollama, ollama]));
      expect(r.lines.single.text, contains('already'));
      expect(sh.settings.customAgents, isEmpty);
      r = await sh.updateSettings(sh.settings.copyWith(customAgents: const [ollama], agentBackend: 'ollama'));
      expect(r.lines.single.kind, isNot(LineKind.error));
      expect(sh.settings.agentBackend, 'ollama');
    });

    test('there is no cloud voice provider any more; completions offer the custom agents', () async {
      final sh = await shell();
      await sh.updateSettings(sh.settings.copyWith(customAgents: const [ollama]));
      final r = await sh.run('voice provider iris');
      expect(sh.settings.voiceProvider, 'agent');
      expect(r.lines.single.kind, LineKind.error);
      final s = sh.suggest('agent use ol');
      expect(s.map((x) => x.replacement), contains('agent use ollama'));
    });
  });
}
