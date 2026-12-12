import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/launcher_palette.dart';
import 'package:terminal_launcher/ui/voice_ui.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
      UiApp(theme: UiThemeName.cocoaDark, home: Center(child: child)),
    );

void main() {
  test('each voice state has its own colour and label; working wins over thinking and listening; muted is grey', () {
    final states = <(VoicePhase, bool, bool)>[
      (VoicePhase.connecting, false, false),
      (VoicePhase.listening, false, false),
      (VoicePhase.hearing, false, false),
      (VoicePhase.thinking, false, false),
      (VoicePhase.thinking, false, true),
      (VoicePhase.speaking, false, false),
      (VoicePhase.listening, true, false),
    ];
    final colours = {for (final (p, m, w) in states) voiceColour(p, muted: m, working: w)};
    final labels = {for (final (p, m, w) in states) voiceLabel(p, muted: m, working: w)};
    expect(colours, hasLength(states.length), reason: 'no two states share a colour');
    expect(labels, hasLength(states.length));
    expect(voiceColour(VoicePhase.hearing), VoiceColours.hearing);
    expect(voiceLabel(VoicePhase.hearing), "you're speaking");
    expect(voiceColour(VoicePhase.thinking, working: true), VoiceColours.working);
    expect(voiceColour(VoicePhase.listening, working: true), VoiceColours.working, reason: 'a helper at work');
    expect(voiceColour(VoicePhase.speaking, muted: true), VoiceColours.muted);
  });

  testWidgets('voice off: a mic that turns voice on; on: tap mutes, mic-off while muted', (tester) async {
    var taps = 0;
    await _pump(tester, VoiceMicButton(phase: VoicePhase.off, muted: false, onTap: () => taps++, onEnd: () {}));
    expect(find.bySemanticsLabel('Voice mode on'), findsOneWidget);
    expect(tester.widget<UiIcon>(find.byType(UiIcon)).icon, HugeIcons.strokeRoundedMic01);
    await tester.tap(find.byKey(const ValueKey('voice-button')));
    expect(taps, 1);

    await _pump(tester, VoiceMicButton(phase: VoicePhase.listening, muted: true, onTap: () => taps++, onEnd: () {}));
    expect(find.bySemanticsLabel('Unmute voice (hold to end voice)'), findsOneWidget);
    expect(tester.widget<UiIcon>(find.byType(UiIcon)).icon, HugeIcons.strokeRoundedMicOff01);
  });

  testWidgets('holding the mic counts down 3, 2, 1 and ends voice; letting go early cancels', (tester) async {
    var ended = 0;
    final shown = <int?>[];
    Widget mic() => VoiceMicButton(
          phase: VoicePhase.listening,
          muted: false,
          onTap: () {},
          onEnd: () => ended++,
          onCountdown: shown.add,
        );
    await _pump(tester, mic());
    final at = tester.getCenter(find.byKey(const ValueKey('voice-button')));

    // Let go after about 1.5 s of the countdown: nothing ends.
    var g = await tester.startGesture(at);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await tester.pump(const Duration(milliseconds: 1500));
    await g.up();
    await tester.pump(const Duration(seconds: 3));
    expect(ended, 0);
    expect(shown, [3, 2, null]);

    // Hold it through: 3, 2, 1, then voice ends.
    shown.clear();
    g = await tester.startGesture(at);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    for (var i = 0; i < 32; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(ended, 1);
    expect(shown, [3, 2, 1, null]);
    await g.up();
    await tester.pump();
  });

  testWidgets('the voice line animates while listening and stands still when muted', (tester) async {
    await _pump(tester, const SizedBox(width: 94, height: 16, child: VoiceRailLine(phase: VoicePhase.listening)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue, reason: 'the wave moves');
    await _pump(tester, const SizedBox(width: 94, height: 16, child: VoiceRailLine(phase: VoicePhase.listening, muted: true)));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'muted: no frames');
  });
}
