import 'package:flutter_test/flutter_test.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';

void main() {
  test('voice off: a mic that turns voice on', () {
    expect(voiceButton(VoicePhase.off).icon, HugeIcons.strokeRoundedMic01);
    expect(voiceButton(VoicePhase.off).label, 'Voice mode on');
  });

  test('voice on: a stop button in every phase, never a brain or chat icon', () {
    for (final phase in [VoicePhase.listening, VoicePhase.thinking, VoicePhase.speaking]) {
      expect(voiceButton(phase).icon, HugeIcons.strokeRoundedStopCircle, reason: '$phase');
      expect(voiceButton(phase).label, 'Stop voice mode', reason: '$phase');
    }
  });
}
