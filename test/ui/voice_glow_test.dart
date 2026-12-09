import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/ui/home_agent.dart' show VoicePhase;
import 'package:terminal_launcher/ui/voice_glow.dart';

Widget _glow(VoicePhase p, {bool animate = true}) => Directionality(
      textDirection: TextDirection.ltr,
      child: VoiceGlow(phase: p, color: const Color(0xff4f8cff), animate: animate),
    );

void main() {
  testWidgets('off: nothing animates, no frames are asked for', (tester) async {
    await tester.pumpWidget(_glow(VoicePhase.off));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('on: it animates through every phase; off again: it fades out and stops', (tester) async {
    await tester.pumpWidget(_glow(VoicePhase.listening));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isTrue);
    for (final p in [VoicePhase.thinking, VoicePhase.speaking, VoicePhase.listening]) {
      await tester.pumpWidget(_glow(p));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(_glow(VoicePhase.off));
    for (var i = 0; i < 200 && tester.binding.hasScheduledFrame; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'the ticker stops once it has faded out');
    // And it comes back.
    await tester.pumpWidget(_glow(VoicePhase.speaking));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  testWidgets('less motion: a still glow, no ticking', (tester) async {
    await tester.pumpWidget(_glow(VoicePhase.speaking, animate: false));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('it never takes touches', (tester) async {
    var taps = 0;
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(children: [
        Positioned.fill(child: GestureDetector(onTap: () => taps++, behavior: HitTestBehavior.opaque)),
        const Positioned.fill(child: VoiceGlow(phase: VoicePhase.speaking, color: Color(0xff4f8cff))),
      ]),
    ));
    await tester.tapAt(const Offset(400, 590));
    expect(taps, 1);
  });
}
