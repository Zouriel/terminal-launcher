import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';
import 'package:terminal_launcher/core/contracts.dart';

void main() {
  test('new installs: Claude on opus answers the home chat and voice', () {
    const s = Settings();
    expect(s.agentBackend, 'claude');
    expect(s.agentModel, '');
    expect(s.voiceProvider, 'agent', reason: 'voice is answered by the same agent');
    final chat = AgentCli.byName(s.agentBackend, model: s.agentModel);
    expect(chat, isA<ClaudeCli>());
    expect((chat as ClaudeCli).model, 'opus');
    // Voice through the SSH server uses the kept-running form of the same agent.
    final voice = chat.streaming();
    expect(voice, isA<ClaudeCli>());
    expect((voice as ClaudeCli).model, 'opus');
    expect(voice.live, isTrue);
    // A first start with nothing saved, or a broken save, is the same.
    expect(Settings.fromJson(const {}).agentBackend, 'claude');
    expect(Settings.fromJson(const {'agentBackend': 'nonsense'}).agentBackend, 'claude');
  });

  test('a user who chose another agent or model keeps it', () {
    for (final b in ['codex', 'agy', 'grok']) {
      final s = Settings.fromJson({'agentBackend': b, 'agentModel': 'm1', 'voiceProvider': 'server'});
      expect(s.agentBackend, b);
      expect(s.agentModel, 'm1');
      expect(s.voiceProvider, 'server');
    }
    final sonnet = Settings.fromJson(const {'agentBackend': 'claude', 'agentModel': 'sonnet'});
    expect((AgentCli.byName(sonnet.agentBackend, model: sonnet.agentModel) as ClaudeCli).model, 'sonnet');
  });
}
