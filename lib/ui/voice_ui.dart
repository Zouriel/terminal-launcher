import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../agent/agent_activity.dart';
import '../core/agent_platform.dart';
import '../core/contracts.dart' show Settings;
import 'blob_content.dart';
import 'home_agent.dart';
import 'launcher_palette.dart';

/// Voice mode's agent is running tools, or helpers it started are still at
/// work (the line turns amber). Shown while it thinks or listens; the user
/// speaking and the answer being spoken still show as themselves.
bool voiceWorking(HomeAgent agent) {
  final st = agent.activity.value.state;
  final tools = st.working && st != ActivityState.thinking;
  return switch (agent.voicePhase) {
    VoicePhase.thinking => tools || agent.helpers > 0,
    VoicePhase.listening => agent.helpers > 0,
    _ => false,
  };
}

/// Keeps the platform's voice pill over other apps in step with voice mode:
/// on/off, phase, muted, working and the rail's colours. It sends only when
/// something changed and nothing while the pill stays down; the platform shows
/// the pill only while the launcher is behind another app. Disposing it while
/// it is up takes the pill down.
///
/// The side button with the screen on summons it [ready]: up with voice off,
/// for a typed request or the mic. Voice coming on takes over (the voice pill
/// as ever); put away, home in front again or the screen off, it goes.
///
/// A request typed at home with voice off brings it up by itself ([auto]) when
/// it is still running as the launcher leaves the front, and keeps it until
/// its answer was seen there; put away, it stays away for that request.
class VoicePillSync {
  VoicePillSync({required this.agent, required this.platform, required this.palette, this.accent}) {
    agent.addListener(sync);
    agent.activity.addListener(sync);
  }

  final HomeAgent agent;
  final VoiceTriggerPlatform platform;
  final LauncherPalette Function() palette;

  /// The theme's accent (running and done take it), for the activity's colour.
  final Color Function()? accent;
  String? _sent;
  bool _disposed = false;

  /// Summoned by the side button (voice off): see [summon].
  bool get ready => _ready;
  bool _ready = false;

  /// The side button with the screen on, over another app: the pill comes up
  /// ready (voice off). With voice on it is already up as the voice pill.
  void summon() {
    if (agent.voiceOn) return;
    _ready = true;
    sync();
  }

  /// The ready pill put away (its close, a tap outside, home in front again,
  /// the screen off).
  void dismissReady() {
    if (!_ready) return;
    _ready = false;
    sync();
  }

  /// A request typed at home (or a photo sent from there) is running.
  bool get running => _running;
  bool _running = false;

  /// The request ended with the launcher away: its answer is on its way over
  /// the app in front, or open there.
  bool get answering => _answering;
  bool _answering = false;

  /// The user put the pill away during this request.
  bool _putAway = false;

  /// The pill is wanted by a typed request alone. The platform still shows it
  /// only while the launcher is behind another app.
  bool get auto => (_running || _answering) && !_putAway && !_ready && !agent.voiceOn;

  void runStarted() {
    _running = true;
    _answering = false;
    _putAway = false;
    sync();
  }

  /// The request ended. [away]: the launcher is behind another app;
  /// [answered]: there is something to read (it wasn't stopped or refused).
  /// True when the answer is to be brought over that app.
  bool runEnded({required bool away, required bool answered}) {
    _answering = auto && away && answered;
    _running = false;
    sync();
    return _answering;
  }

  /// The answer was seen, or is somewhere else now (home, a notification).
  void answerSeen() {
    if (!_answering) return;
    _answering = false;
    sync();
  }

  /// Put away by the user: the ready pill goes, and a typed request's pill
  /// doesn't come back for that request.
  void putAway() {
    if (_running || _answering) _putAway = true;
    _answering = false;
    _ready = false;
    sync();
  }

  /// The ready pill's mic: voice is coming on and takes the pill over, so
  /// ready ends without taking the pill down in between (if voice doesn't
  /// come on, the platform takes the pill down itself).
  void readyGivesWayToVoice() => _ready = false;

  /// The agent's latest activity, kept once it goes idle: the open pill shows
  /// what the agent is doing now, or the last thing it did (round 5).
  AgentActivity? _last;

  /// What the pill is told now.
  Map<String, Object?> state() {
    final p = palette();
    final on = agent.voiceOn;
    if (on) _ready = false;
    final working = on ? voiceWorking(agent) : auto && agent.activity.value.state.working;
    return {
      'on': on,
      'ready': _ready && !on,
      'auto': auto,
      'phase': agent.voicePhase.name,
      'muted': agent.voiceMuted,
      'working': working,
      'busy': agent.busy,
      'label': voiceLabel(agent.voicePhase, muted: agent.voiceMuted, working: working),
      'tone': voiceColour(agent.voicePhase, muted: agent.voiceMuted, working: working).toARGB32(),
      'surface': p.raised.toARGB32(),
      'text': p.text.toARGB32(),
      'subtle': p.muted.toARGB32(),
      ...activityFields(),
    };
  }

  /// The current (or last) agent activity for the open pill: its state, two
  /// lines and the state's colour; empty strings before the agent ever ran.
  Map<String, Object?> activityFields() {
    final now = agent.activity.value;
    if (now.state != ActivityState.idle) _last = now;
    final a = _last;
    return {
      'activity': a?.state.name ?? '',
      'activityTitle': a?.title ?? '',
      'activityDetail': a?.detail ?? '',
      'activityTone': a == null ? 0 : activityColour(a.state, accent?.call() ?? Color(const Settings().accent)).toARGB32(),
    };
  }

  void sync() {
    if (_disposed) return;
    final s = state();
    final up = s['on'] == true || s['ready'] == true || s['auto'] == true;
    final key = s.toString();
    if (key == _sent || (!up && _sent == null)) return;
    _sent = up ? key : null;
    unawaited(platform.voicePill(s));
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    agent.removeListener(sync);
    agent.activity.removeListener(sync);
    if (_sent != null) unawaited(platform.voicePill(const {'on': false}));
    _sent = null;
  }
}

/// The colour of voice mode's state (Iris's aurora colours from the design),
/// each its own hue: connecting pale blue, listening cyan, the user speaking
/// green, thinking blue, the agent speaking pink, tools or helpers at work
/// amber ([working] wins over thinking and listening), muted a dim grey.
Color voiceColour(VoicePhase phase, {bool muted = false, bool working = false}) {
  if (muted) return VoiceColours.muted;
  return switch (phase) {
    VoicePhase.off => VoiceColours.muted,
    VoicePhase.connecting => VoiceColours.connecting,
    VoicePhase.listening => working ? VoiceColours.working : VoiceColours.listening,
    VoicePhase.hearing => VoiceColours.hearing,
    VoicePhase.thinking => working ? VoiceColours.working : VoiceColours.thinking,
    VoicePhase.speaking => VoiceColours.speakingPink,
  };
}

/// The three-strand aurora palette for a voice phase.
VoiceWavePalette voiceWavePalette(VoicePhase phase, {bool muted = false, bool working = false}) {
  if (muted) return VoiceColours.mutedPalette;
  return switch (phase) {
    VoicePhase.off => VoiceColours.mutedPalette,
    VoicePhase.connecting => VoiceColours.connectingPalette,
    VoicePhase.listening => working ? VoiceColours.workingPalette : VoiceColours.listeningPalette,
    VoicePhase.hearing => VoiceColours.hearingPalette,
    VoicePhase.thinking => working ? VoiceColours.workingPalette : VoiceColours.thinkingPalette,
    VoicePhase.speaking => VoiceColours.speakingPalette,
  };
}

/// The rail / pill border colour for a voice phase: the phase's primary
/// aurora colour at 35% opacity, or `#ff8e8e` at 35% when muted.
Color voiceBorderColour(VoicePhase phase, {bool muted = false, bool working = false}) {
  if (muted) return VoiceColours.end.withValues(alpha: 0.35);
  return voiceWavePalette(phase, working: working).primary.withValues(alpha: 0.35);
}

/// What the state is called (the rail line's semantics, the pill's label).
String voiceLabel(VoicePhase phase, {bool muted = false, bool working = false}) {
  if (muted) return 'muted';
  return switch (phase) {
    VoicePhase.off => 'voice off',
    VoicePhase.connecting => 'connecting',
    VoicePhase.listening => working ? 'helper working' : 'listening',
    VoicePhase.hearing => "you're speaking",
    VoicePhase.thinking => working ? 'working' : 'thinking',
    VoicePhase.speaking => 'speaking',
  };
}

/// The rail tab while voice is on: one line in place of the dots, a
/// three-strand aurora wave in the phase palette (crossfading 700 ms between
/// phases), or a flat dotted line while muted. One painter repaints from one
/// controller; the controller doesn't run while muted or while tickers are off
/// (the launcher in the background, the screen off).
class VoiceRailLine extends StatefulWidget {
  const VoiceRailLine({super.key, required this.phase, this.muted = false, this.working = false});
  final VoicePhase phase;
  final bool muted;
  final bool working;

  @override
  State<VoiceRailLine> createState() => _VoiceRailLineState();
}

class _VoiceRailLineState extends State<VoiceRailLine> with SingleTickerProviderStateMixin {
  late final AnimationController _wave = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));

  // Started from didChangeDependencies (it reads TickerMode), which runs
  // right after initState.
  @override
  void didUpdateWidget(VoiceRailLine old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final still = widget.muted || !TickerMode.valuesOf(context).enabled;
    if (still) {
      _wave.stop();
    } else if (!_wave.isAnimating) {
      _wave.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  _WaveVisual _targetVisual() {
    final isWorking =
        !widget.muted && widget.working && (widget.phase == VoicePhase.listening || widget.phase == VoicePhase.thinking);
    final amplitude = widget.muted
        ? 0.0
        : isWorking
            ? 0.85
            : switch (widget.phase) {
                VoicePhase.hearing => 6.0,
                VoicePhase.speaking => 5.0,
                VoicePhase.listening => 3.5,
                VoicePhase.thinking => 2.2,
                VoicePhase.connecting => 1.2,
                VoicePhase.off => 0.0,
              };
    return _WaveVisual(
      palette: voiceWavePalette(widget.phase, muted: widget.muted, working: widget.working),
      amplitude: amplitude,
      comet: isWorking ? 1.0 : 0.0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = _targetVisual();
    final animate = context.uiAnimate && !widget.muted;
    return TweenAnimationBuilder<_WaveVisual>(
      tween: _WaveVisualTween(end: target),
      duration: animate ? const Duration(milliseconds: 700) : Duration.zero,
      builder: (context, visual, _) => Semantics(
        label: 'voice: ${voiceLabel(widget.phase, muted: widget.muted, working: widget.working)}',
        child: RepaintBoundary(
          child: CustomPaint(
            key: const ValueKey('voice-rail-line'),
            size: const Size.fromHeight(16),
            painter: _WavePainter(
              wave: _wave,
              visual: visual,
              muted: widget.muted,
            ),
          ),
        ),
      ),
    );
  }
}

@immutable
class _WaveVisual {
  const _WaveVisual({required this.palette, required this.amplitude, required this.comet});

  final VoiceWavePalette palette;
  final double amplitude;
  final double comet;

  static _WaveVisual lerp(_WaveVisual a, _WaveVisual b, double t) => _WaveVisual(
        palette: VoiceWavePalette.lerp(a.palette, b.palette, t),
        amplitude: a.amplitude + (b.amplitude - a.amplitude) * t,
        comet: a.comet + (b.comet - a.comet) * t,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _WaveVisual && palette == other.palette && amplitude == other.amplitude && comet == other.comet;

  @override
  int get hashCode => Object.hash(palette, amplitude, comet);
}

class _WaveVisualTween extends Tween<_WaveVisual> {
  _WaveVisualTween({super.end});

  @override
  _WaveVisual lerp(double t) => _WaveVisual.lerp(begin!, end!, t);
}

class _WavePainter extends CustomPainter {
  _WavePainter({required this.wave, required this.visual, required this.muted}) : super(repaint: wave);
  final Animation<double> wave;
  final _WaveVisual visual;
  final bool muted;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    const inset = 8.0;
    final w = size.width - inset * 2;
    if (w <= 0) return;
    if (muted) {
      final dot = Paint()..color = VoiceColours.mutedLine;
      for (var x = inset; x <= size.width - inset; x += 5) {
        canvas.drawCircle(Offset(x, mid), 0.8, dot);
      }
      return;
    }

    final t = wave.value * 2 * math.pi;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final strands = [
      (visual.palette.tertiary.withValues(alpha: 0.60), 0.98, 0.58, 2.5, 2.0, 3.1),
      (visual.palette.secondary.withValues(alpha: 0.75), 1.26, 0.78, 2.0, -1.0, 1.7),
      (visual.palette.primary.withValues(alpha: 0.95), 1.68, 1.0, 1.5, 1.0, 0.0),
    ];
    for (final (color, width, ampScale, cycles, speed, shift) in strands) {
      final path = Path();
      final amp = visual.amplitude * ampScale;
      for (var i = 0; i <= 40; i++) {
        final u = i / 40;
        // Tapered at both ends so the line melts into the pill.
        final envelope = math.sin(math.pi * u);
        final y = mid + amp * envelope * math.sin(u * 2 * math.pi * cycles + t * speed + shift);
        final x = inset + w * u;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      stroke
        ..strokeWidth = width
        ..color = color;
      canvas.drawPath(path, stroke);
    }

    if (visual.comet > 0) {
      const cometW = 22.0;
      const cometH = 2.0;
      final left = inset - cometW + (w + cometW) * wave.value;
      final cometRect = Rect.fromLTWH(left, mid - cometH / 2, cometW, cometH);
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(inset, 0, w, size.height));
      canvas.drawRRect(
        RRect.fromRectAndRadius(cometRect.inflate(1.0), const Radius.circular(2)),
        Paint()..color = VoiceColours.working.withValues(alpha: 0.35 * visual.comet),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(cometRect, const Radius.circular(1)),
        Paint()
          ..shader = LinearGradient(
            colors: [
              VoiceColours.workingComet.withValues(alpha: 0.0),
              VoiceColours.workingComet.withValues(alpha: visual.comet),
            ],
          ).createShader(cometRect),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.visual != visual || old.muted != muted;
}

/// The mic in the prompt. Voice off: tap turns it on. Voice on: tap mutes or
/// unmutes; hold draws a ring for 3 s ("ending in 3 / 2 / 1", through
/// [onCountdown]) and then ends voice; letting go early cancels.
class VoiceMicButton extends StatefulWidget {
  const VoiceMicButton({
    super.key,
    required this.phase,
    required this.muted,
    required this.onTap,
    required this.onEnd,
    this.onCountdown,
    this.working = false,
  });
  final VoicePhase phase;
  final bool muted;
  final bool working;
  final VoidCallback onTap;
  final VoidCallback onEnd;

  /// Seconds left while holding to end (3, 2, 1), null when not holding.
  final ValueChanged<int?>? onCountdown;

  static const holdToEnd = Duration(seconds: 3);

  @override
  State<VoiceMicButton> createState() => _VoiceMicButtonState();
}

class _VoiceMicButtonState extends State<VoiceMicButton> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(vsync: this, duration: VoiceMicButton.holdToEnd)
    ..addListener(_tick)
    ..addStatusListener(_done);
  int? _shown;

  bool get _on => widget.phase != VoicePhase.off;

  void _tick() {
    final left = _hold.isAnimating ? (3 - (_hold.value * 3).floor()).clamp(1, 3) : null;
    if (left == _shown) return;
    _shown = left;
    widget.onCountdown?.call(left);
  }

  void _done(AnimationStatus s) {
    if (s != AnimationStatus.completed) return;
    _hold.reset(); // tells onCountdown null through _tick
    widget.onEnd();
  }

  void _start() {
    if (!_on) return;
    _hold.forward(from: 0);
    _tick();
  }

  void _cancel() {
    if (!_hold.isAnimating) return;
    _hold.stop();
    _hold.reset(); // tells onCountdown null through _tick
  }

  @override
  void didUpdateWidget(VoiceMicButton old) {
    super.didUpdateWidget(old);
    if (!_on) _cancel();
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final colour = !_on
        ? t.textMuted
        : widget.muted
            ? VoiceColours.end
            : voiceColour(widget.phase, working: widget.working);
    final label = !_on
        ? 'Voice mode on'
        : widget.muted
            ? 'Unmute voice (hold to end voice)'
            : 'Mute voice (hold to end voice)';
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        key: const ValueKey('voice-button'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onLongPressStart: (_) => _start(),
        onLongPressEnd: (_) => _cancel(),
        onLongPressCancel: _cancel,
        child: SizedBox.square(
          dimension: 40,
          child: CustomPaint(
            painter: _RingPainter(
              hold: _hold,
              colour: VoiceColours.end,
              track: VoiceColours.end.withValues(alpha: 0.22),
            ),
            child: Center(
              child: UiIcon(
                widget.muted && _on ? HugeIcons.strokeRoundedMicOff01 : HugeIcons.strokeRoundedMic01,
                size: 20,
                color: colour,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.hold, required this.colour, required this.track}) : super(repaint: hold);
  final Animation<double> hold;
  final Color colour;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final v = hold.value;
    if (v <= 0) return;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: size.shortestSide / 2 - 3);
    canvas.drawCircle(
      rect.center,
      rect.width / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = track,
    );
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * v,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..color = colour,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.colour != colour || old.track != track;
}

/// The "ending in N" / "ended" chip over the rail's right stat while the mic is held.
class VoiceEndingChip extends StatelessWidget {
  const VoiceEndingChip({super.key, required this.seconds});
  final int seconds;

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('voice-ending'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: context.ui.surfaceRaised, borderRadius: BorderRadius.circular(10)),
        child: Text(
          seconds <= 0 ? 'ended' : 'ending in $seconds',
          maxLines: 1,
          style: context.uiText.code.copyWith(fontSize: 10.5, height: 14 / 10.5, color: VoiceColours.end),
        ),
      );
}
