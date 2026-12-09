import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'home_agent.dart' show VoicePhase;

/// While voice mode is on: a glow along the bottom of the screen, rising a
/// little up both sides, with a living orb at its middle, in the launcher's
/// accent. It breathes while listening, swirls while thinking and pulses while
/// speaking.
///
/// Cheap by design: a handful of gradient fills a frame (no blur filters, no
/// layers), repainted from one ticker without rebuilding any widget, behind
/// its own repaint boundary; the ticker runs only while it is visible.
class VoiceGlow extends StatefulWidget {
  const VoiceGlow({super.key, required this.phase, required this.color, this.animate = true});

  final VoicePhase phase;
  final Color color;

  /// False when the system asks for less motion: a still glow.
  final bool animate;

  @override
  State<VoiceGlow> createState() => _VoiceGlowState();
}

class _VoiceGlowState extends State<VoiceGlow> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _frame = _GlowFrame();
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _frame.target = _targets(widget.phase);
    _sync();
  }

  @override
  void didUpdateWidget(VoiceGlow old) {
    super.didUpdateWidget(old);
    _frame.target = _targets(widget.phase);
    if (old.color != widget.color) _frame.setColor(widget.color);
    _sync();
  }

  static ({double show, double energy, double speed}) _targets(VoicePhase p) => switch (p) {
        VoicePhase.off => (show: 0, energy: .5, speed: .4),
        VoicePhase.listening => (show: 1, energy: .55, speed: .35),
        VoicePhase.thinking => (show: 1, energy: .75, speed: 1.1),
        VoicePhase.speaking => (show: 1, energy: 1, speed: .7),
      };

  void _sync() {
    _frame.setColor(widget.color);
    _frame.still = !widget.animate;
    if (!widget.animate) {
      if (_ticker.isActive) _ticker.stop();
      _frame.settle();
      return;
    }
    if (_frame.target.show > 0 || _frame.show > 0) {
      if (!_ticker.isActive) {
        _last = Duration.zero;
        _ticker.start();
      }
    }
  }

  void _tick(Duration elapsed) {
    final dt = _last == Duration.zero ? 1 / 60 : ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, .1);
    _last = elapsed;
    _frame.step(dt);
    // Faded out: stop until voice comes back.
    if (_frame.target.show == 0 && _frame.show < .002) {
      _frame.show = 0;
      _ticker.stop();
      _frame.changed();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(painter: _GlowPainter(_frame), size: Size.infinite),
        ),
      );
}

/// The animation's state, eased toward the phase's targets each frame.
class _GlowFrame extends ChangeNotifier {
  ({double show, double energy, double speed}) target = (show: 0, energy: .5, speed: .4);
  double show = 0, energy = .5, speed = .4, clock = 0;
  bool still = false;
  List<Color> colors = const [Color(0xff7c9cff), Color(0xff9c7cff), Color(0xff7cd9ff)];
  Color? _base;

  void setColor(Color c) {
    if (c == _base) return;
    _base = c;
    final h = HSLColor.fromColor(c);
    HSLColor shift(double d, double l) => h
        .withHue((h.hue + d) % 360)
        .withSaturation(math.min(1, h.saturation * 1.05 + .1))
        .withLightness((h.lightness + l).clamp(.35, .75));
    colors = [shift(0, .05).toColor(), shift(-28, 0).toColor(), shift(32, .08).toColor()];
    notifyListeners();
  }

  void settle() {
    show = target.show;
    energy = target.energy;
    speed = target.speed;
    notifyListeners();
  }

  void step(double dt) {
    double ease(double v, double to, double rate) => v + (to - v) * (1 - math.exp(-dt * rate));
    show = ease(show, target.show, show < target.show ? 5 : 3.5);
    energy = ease(energy, target.energy, 3);
    speed = ease(speed, target.speed, 2);
    clock += dt * speed;
    notifyListeners();
  }

  void changed() => notifyListeners();
}

class _GlowPainter extends CustomPainter {
  _GlowPainter(this.f) : super(repaint: f);
  final _GlowFrame f;
  final _paint = Paint()..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    final a = f.show;
    if (a <= 0 || size.isEmpty) return;
    final w = size.width, h = size.height;
    final t = f.still ? 0.0 : f.clock * 2 * math.pi;
    final e = f.energy;
    // Breathing, plus a quicker pulse that grows with energy (speaking).
    final breathe = .5 + .5 * math.sin(t * .9);
    final pulse = math.max(0.0, e - .6) * 2.5 * (.5 + .5 * math.sin(t * 3.1));
    final glow = a * (.55 + .25 * breathe + .2 * pulse) * (.7 + .3 * e);
    final c0 = f.colors[0], c1 = f.colors[1], c2 = f.colors[2];

    // The bottom edge: a band that fades upward.
    final band = h * (.11 + .03 * breathe + .03 * pulse);
    _paint.shader = ui.Gradient.linear(
      Offset(0, h),
      Offset(0, h - band),
      [c0.withValues(alpha: .42 * glow), c0.withValues(alpha: 0)],
    );
    canvas.drawRect(Rect.fromLTWH(0, h - band, w, band), _paint);

    // Up both sides from the bottom corners, fading out by about mid-screen.
    final sideW = w * (.09 + .02 * breathe), sideH = h * (.42 + .06 * e);
    for (final (x, c) in [(0.0, c1), (w, c2)]) {
      canvas.save();
      canvas.translate(x, h);
      canvas.scale(sideW / sideH, 1);
      _paint.shader = ui.Gradient.radial(Offset.zero, sideH, [
        c.withValues(alpha: .5 * glow),
        c.withValues(alpha: .18 * glow),
        c.withValues(alpha: 0),
      ], const [0, .45, 1]);
      canvas.drawCircle(Offset.zero, sideH, _paint);
      canvas.restore();
    }

    // The orb: three soft lights drifting around the bottom middle, adding up.
    final r = w * (.30 + .025 * breathe + .05 * pulse);
    final cx = w / 2, cy = h + r * .30;
    _paint.blendMode = BlendMode.plus;
    final drift = r * (.10 + .10 * e);
    final lights = [
      (Offset(cx + drift * math.cos(t), cy - drift * .6 * math.sin(t)), c0, 1.0),
      (Offset(cx + drift * math.cos(t * 1.3 + 2.1), cy - drift * .6 * math.sin(t * 1.3 + 2.1)), c1, .85),
      (Offset(cx + drift * math.cos(-t * .8 + 4.2), cy - drift * .6 * math.sin(-t * .8 + 4.2)), c2, .85),
    ];
    for (final (p, c, s) in lights) {
      final rr = r * s;
      _paint.shader = ui.Gradient.radial(p, rr, [
        c.withValues(alpha: .55 * glow),
        c.withValues(alpha: .22 * glow),
        c.withValues(alpha: 0),
      ], const [0, .5, 1]);
      canvas.drawCircle(p, rr, _paint);
    }
    // A bright core.
    final core = r * (.38 + .06 * pulse);
    _paint.shader = ui.Gradient.radial(Offset(cx, h + core * .15), core, [
      const Color(0xffffffff).withValues(alpha: .28 * glow),
      c0.withValues(alpha: .12 * glow),
      c0.withValues(alpha: 0),
    ], const [0, .45, 1]);
    canvas.drawCircle(Offset(cx, h + core * .15), core, _paint);
    _paint.blendMode = BlendMode.srcOver;
  }

  @override
  bool shouldRepaint(_GlowPainter old) => old.f != f;
}
