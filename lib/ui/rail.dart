import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/contracts.dart';
import 'switcher_layout.dart';

/// The rail tab (the pill of dots) is this tall; the rail around it 24.
const railTabHeight = 16.0;
const railHeight = 24.0;

/// Embedded rail stem inside an open blob (Figma `74×14`, `r=8`).
const railStemHeight = 14.0;

/// Fixed width: four dots' worth, growing only past four (it never shrinks
/// when tabs close; the home dot then sits alone in the middle).
double railTabWidth(int dots) =>
    math.max(76, 16 + dots * 10 + (dots - 1) * 6).toDouble();

/// Embedded blob stem width: 74 px up to four dots, widening past four.
double railStemWidth(int dots) =>
    math.max(74, 16 + dots * 10 + (dots - 1) * 6).toDouble();

/// The spring every blob opens with: zouriel_ui's blob toast spring.
const blobSpring = SpringDescription(mass: 1, stiffness: 260, damping: 24);

/// The pill of dots: home first (ringed while it is the current page), then
/// one hollow dot per terminal tab, the current one ringed. An indicator only.
class RailTab extends StatelessWidget {
  const RailTab({
    super.key,
    required this.tabs,
    required this.active,
    this.merged = false,
    this.voice,
    this.voiceTone,
  });

  /// Number of terminal tabs.
  final int tabs;

  /// The current tab, or null for home.
  final int? active;

  /// Drawn inside an open blob: no fill or border of its own.
  final bool merged;

  /// Shown instead of the dots (voice mode's line); the dots melt into it.
  final Widget? voice;

  /// The voice line's colour, for the pill's border while voice is on.
  final Color? voiceTone;

  /// The pill's width while voice is on (the design's wider voice pill: 96×22).
  static const voiceWidth = 96.0;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final baseWidth = merged ? railStemWidth(tabs + 1) : railTabWidth(tabs + 1);
    final width = voice == null
        ? baseWidth
        : math.max(RailTab.voiceWidth, baseWidth);
    final height = merged ? railStemHeight : railTabHeight;
    final dots = <Widget>[
      _Dot(
        key: const ValueKey('rail-dot-0'),
        current: active == null,
        home: true,
        accent: t.primary,
        muted: t.textMuted,
      ),
      for (var i = 0; i < tabs; i++)
        _Dot(
          key: ValueKey('rail-dot-${i + 1}'),
          current: active == i,
          home: false,
          accent: t.primary,
          muted: t.textMuted,
        ),
    ];
    return Semantics(
      label: active == null
          ? 'home, ${tabs == 0 ? 'no' : tabs} terminal tab${tabs == 1 ? '' : 's'}'
          : 'terminal tab ${active! + 1} of $tabs',
      // The dots melt into the voice line (and back) over 600 ms; the pill
      // widens and its border takes the line's colour.
      child: AnimatedContainer(
        key: const ValueKey('rail-tab'),
        duration: context.uiAnimate
            ? const Duration(milliseconds: 600)
            : Duration.zero,
        curve: Curves.easeInOutCubic,
        width: width,
        height: height,
        decoration: merged
            ? null
            : BoxDecoration(
                color: t.surfaceRaised,
                border: Border.all(
                  color: voice != null && voiceTone != null
                      ? voiceTone!.withValues(alpha: .35)
                      : t.border,
                ),
                borderRadius: BorderRadius.circular(8),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x73000000),
                    blurRadius: 8,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
        child: AnimatedSwitcher(
          duration: context.uiAnimate
              ? const Duration(milliseconds: 600)
              : Duration.zero,
          layoutBuilder: uniqueKeySwitcherLayout(),
          child:
              voice ??
              Row(
                key: const ValueKey('rail-dots'),
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < dots.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    dots[i],
                  ],
                ],
              ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({
    super.key,
    required this.current,
    required this.home,
    required this.accent,
    required this.muted,
  });
  final bool current;
  final bool home;
  final Color accent;
  final Color muted;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 10,
    child: CustomPaint(
      painter: _DotPainter(
        current: current,
        home: home,
        accent: accent,
        muted: muted,
      ),
    ),
  );
}

class _DotPainter extends CustomPainter {
  const _DotPainter({
    required this.current,
    required this.home,
    required this.accent,
    required this.muted,
  });
  final bool current;
  final bool home;
  final Color accent;
  final Color muted;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    if (current) {
      canvas.drawCircle(
        c,
        4.25,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = accent,
      );
    }
    final fill = home || current;
    canvas.drawCircle(
      c,
      fill ? 2.5 : 2,
      Paint()
        ..style = fill ? PaintingStyle.fill : PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = current || home ? accent : muted,
    );
  }

  @override
  bool? hitTest(Offset position) => true;

  @override
  bool shouldRepaint(_DotPainter old) =>
      old.current != current ||
      old.home != home ||
      old.accent != accent ||
      old.muted != muted;
}

/// "ram 70%  cpu 23%" left and "storage 76%" right of the rail tab.
({String left, String right}) railStats(SystemUsage? u) {
  if (u == null) return (left: '', right: '');
  String pct(int used, int total) =>
      total <= 0 ? '--' : '${(used * 100 / total).round()}%';
  final cpu = u.cpu == null ? '--' : '${u.cpu!.round()}%';
  return (
    left: 'ram ${pct(u.ramUsed, u.ramTotal)}  cpu $cpu',
    right: 'storage ${pct(u.storageUsed, u.storageTotal)}',
  );
}

/// The dot rail across the screen: stats either side, the rail tab in the
/// middle (fixed width). The dots only show where you are: tabs change by
/// swiping the screen (no tap-a-dot-to-jump, owner 2026-12-10). A tap anywhere
/// on the rail calls [onTap] (the agent's status blob: what it is doing now, or
/// the last thing it did), a long press [onLongPress] (the history blob).
class DotRail extends StatelessWidget {
  const DotRail({
    super.key,
    required this.usage,
    required this.tab,
    required this.dots,
    this.rightNote,
    this.onTap,
    this.onLongPress,
  });

  /// A tap on the rail (anywhere across it, the tab included).
  final VoidCallback? onTap;

  /// A long press on the rail (anywhere across it, the tab included).
  final VoidCallback? onLongPress;
  final ValueListenable<SystemUsage?> usage;
  final Widget tab;

  /// Dots in [tab]: home plus one per terminal tab.
  final int dots;

  /// Shown over the right stat while set ("ending in 3" as the mic is held).
  final Widget? rightNote;

  @override
  Widget build(BuildContext context) {
    final style = context.uiText.caption.copyWith(
      fontFamily: context.uiText.code.fontFamily,
      fontFamilyFallback: context.uiText.code.fontFamilyFallback,
      fontSize: 12,
      height: 16 / 12,
      color: context.ui.textMuted,
      shadows: const [
        Shadow(color: Color(0x99000000), blurRadius: 3, offset: Offset(0, 1)),
      ],
    );
    return RepaintBoundary(
      child: GestureDetector(
        key: const ValueKey('dot-rail-tap'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          key: const ValueKey('dot-rail'),
          height: railHeight,
          child: ValueListenableBuilder<SystemUsage?>(
            valueListenable: usage,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: tab,
            ),
            builder: (context, u, tab) {
              final s = railStats(u);
              return Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 12, right: 6),
                      child: Text(
                        s.left,
                        key: const ValueKey('rail-stats-left'),
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        softWrap: false,
                        style: style,
                      ),
                    ),
                  ),
                  tab!,
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12, left: 6),
                      child: rightNote != null
                          ? Align(
                              alignment: Alignment.centerRight,
                              child: rightNote,
                            )
                          : Text(
                              s.right,
                              key: const ValueKey('rail-stats-right'),
                              textAlign: TextAlign.right,
                              maxLines: 1,
                              overflow: TextOverflow.clip,
                              softWrap: false,
                              style: style,
                            ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Reads the phone's ram / cpu / storage every 5 s while [active]; nothing
/// runs while it isn't (screen off, launcher in the background, editing).
class RailUsage extends ValueNotifier<SystemUsage?> {
  RailUsage(this.read) : super(null);
  final Future<SystemUsage?> Function() read;
  Timer? _timer;
  bool _active = false;

  set active(bool on) {
    if (on == _active) return;
    _active = on;
    _timer?.cancel();
    _timer = null;
    if (!on) return;
    _tick();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _tick());
  }

  Future<void> _tick() async {
    SystemUsage? u;
    try {
      u = await read();
    } catch (_) {
      u = null;
    }
    if (!_active) return;
    final v = value;
    if (u?.ramUsed == v?.ramUsed &&
        u?.storageUsed == v?.storageUsed &&
        u?.cpu?.round() == v?.cpu?.round())
      return;
    value = u;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// A blob growing up out of the rail tab: zouriel_ui's blob geometry
/// ([UiBlobGeometry], pill on a card) turned upside down, so the card rises
/// above the pill, driven by the library's blob spring.
///
/// Placed with [link] over the rail tab ([CompositedTransformTarget]); its
/// bottom [railTabHeight] px is the pill, drawn again with [pill] on it.
/// Cheap by design: while it moves only the outline repaints (one path, one
/// analytic rrect shadow) and the content fades; nothing is blurred or
/// clipped per frame.
class RailBlob extends StatefulWidget {
  const RailBlob({
    super.key,
    required this.link,
    required this.open,
    required this.width,
    required this.pillWidth,
    required this.pill,
    required this.child,
    this.pinContentVisible = false,
    this.tone,
    this.onTap,
    this.onSwipeDown,
    this.onLongPress,
    this.onPillTap,
    this.onPillLongPress,
    this.onClosed,
  });

  final LayerLink link;
  final bool open;
  final double width;
  final double pillWidth;
  final Widget pill;

  /// The card's content (its own padding).
  final Widget child;

  /// A canvas is user content, not transient agent chrome.  Keep it fully
  /// painted while the voice rail animates between command/voice states.
  final bool pinContentVisible;

  /// An outline colour (needs you, failed); none by default.
  final Color? tone;
  final VoidCallback? onTap;
  final VoidCallback? onSwipeDown;

  /// Long press on the blob (the history, as on the rail under it).
  final VoidCallback? onLongPress;

  /// A tap on the rail part at the blob's foot (the rail under it: closes
  /// the blob). Null: the same as [onTap].
  final VoidCallback? onPillTap;

  /// A long press on the rail part at the blob's foot.
  /// Null: the same as [onLongPress].
  final VoidCallback? onPillLongPress;

  /// The close finished (the pill is the rail tab again).
  final VoidCallback? onClosed;

  @override
  State<RailBlob> createState() => _RailBlobState();
}

class _RailBlobState extends State<RailBlob>
    with SingleTickerProviderStateMixin {
  late final AnimationController _p = AnimationController.unbounded(vsync: this)
    ..addListener(_stopAtPill);
  bool _closing = false;
  double _overscrollDown = 0;
  double _dragDown = 0;
  bool _swipeFired = false;

  @override
  void initState() {
    super.initState();
    // Built already closed (opened and closed again while the launcher drew
    // no frames, behind another app): there is nothing to close, so it is
    // done at once; waiting for a close animation left the content standing
    // with no blob around it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.open) {
        _run();
      } else if (_p.value <= 0) {
        widget.onClosed?.call();
      }
    });
  }

  @override
  void didUpdateWidget(RailBlob old) {
    super.didUpdateWidget(old);
    if (old.open != widget.open) _run();
  }

  void _run() {
    final target = widget.open ? 1.0 : 0.0;
    _closing = !widget.open;
    if (!context.uiAnimate) {
      _p.value = target;
      if (_closing) widget.onClosed?.call();
      return;
    }
    _p.animateWith(SpringSimulation(blobSpring, _p.value, target, _p.velocity));
  }

  /// Closing never bounces: it stops when it reaches the pill.
  void _stopAtPill() {
    if (_closing && _p.value <= 0) {
      // Cleared first: setting the value below notifies this listener again.
      _closing = false;
      _p.stop();
      _p.value = 0;
      widget.onClosed?.call();
    }
  }

  @override
  void dispose() {
    _p.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final width = math.min(widget.width, MediaQuery.sizeOf(context).width - 16);
    // Pinned only while open: closing, it fades with the blob like any content.
    final content = widget.pinContentVisible && widget.open
        ? Opacity(
            key: const ValueKey('rail-blob-pinned-content'),
            opacity: 1,
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) => false,
              child: widget.child,
            ),
          )
        : FadeTransition(
            opacity: _p.drive(_ContentFade()),
            // A list inside takes vertical drags; pulled down past its top/end, the
            // swipe closes the blob as it would anywhere else.
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (widget.onSwipeDown == null ||
                    n.metrics.axis != Axis.vertical)
                  return false;
                if (n is OverscrollNotification) {
                  final dy = n.dragDetails?.delta.dy ?? 0;
                  if (dy > 0) {
                    _overscrollDown += dy;
                    if (!_swipeFired && (_overscrollDown > 32 || dy > 10)) {
                      _swipeFired = true;
                      widget.onSwipeDown!();
                    }
                  } else if (dy < 0) {
                    _overscrollDown = 0;
                  }
                } else if (n is ScrollStartNotification) {
                  _overscrollDown = 0;
                  _swipeFired = false;
                } else if (n is ScrollEndNotification) {
                  _overscrollDown = 0;
                  _swipeFired = false;
                }
                return false;
              },
              child: widget.child,
            ),
          );
    // Loose constraints: in a full-screen Stack the blob would otherwise be
    // stretched to the screen and its content pushed off the top.
    return Align(
      alignment: Alignment.topLeft,
      child: CompositedTransformFollower(
        link: widget.link,
        showWhenUnlinked: false,
        targetAnchor: Alignment.bottomCenter,
        followerAnchor: Alignment.bottomCenter,
        child: GestureDetector(
          key: const ValueKey('rail-blob'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onVerticalDragStart: widget.onSwipeDown == null
              ? null
              : (_) {
                  _dragDown = 0;
                  _swipeFired = false;
                },
          onVerticalDragUpdate: widget.onSwipeDown == null
              ? null
              : (d) {
                  final dy = d.primaryDelta ?? 0;
                  if (dy > 0) {
                    _dragDown += dy;
                  } else {
                    _dragDown = 0;
                  }
                },
          onVerticalDragEnd: widget.onSwipeDown == null
              ? null
              : (d) {
                  if (!_swipeFired &&
                      ((d.primaryVelocity ?? 0) > 200 || _dragDown > 48)) {
                    _swipeFired = true;
                    widget.onSwipeDown!();
                  }
                  _dragDown = 0;
                },
          onVerticalDragCancel: widget.onSwipeDown == null
              ? null
              : () => _dragDown = 0,
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _BlobPainter(
                progress: _p,
                pillWidth: widget.pillWidth,
                fill: t.surfaceRaised,
                tone: widget.tone,
              ),
              child: SizedBox(
                width: width,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    content,
                    GestureDetector(
                      key: const ValueKey('rail-blob-pill'),
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onPillTap ?? widget.onTap,
                      onLongPress: widget.onPillLongPress ?? widget.onLongPress,
                      child: SizedBox(
                        height: railStemHeight,
                        child: Center(child: widget.pill),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Content fades in across `Seq — agent open` (`f03..f07`) and goes first on close.
class _ContentFade extends Animatable<double> {
  @override
  double transform(double t) => ((t - 0.25) / 0.4).clamp(0.0, 1.0);
}

class _BlobPainter extends CustomPainter {
  _BlobPainter({
    required this.progress,
    required this.pillWidth,
    required this.fill,
    this.tone,
  }) : super(repaint: progress);
  final Animation<double> progress;
  final double pillWidth;
  final Color fill;
  final Color? tone;

  static const _radius = 16.0;
  static const _fillet = 8.0;

  @override
  void paint(Canvas canvas, Size size) {
    final p = progress.value;
    final body = size.height - railStemHeight;
    final g = UiBlobGeometry(
      width: size.width,
      pillWidth: pillWidth,
      pillHeight: railStemHeight,
      bodyHeight: body,
      progress: p,
      radius: _radius,
      fillet: _fillet,
    );
    // The library's blob hangs its card under the pill; ours rises above it.
    Rect flip(Rect r) => Rect.fromLTRB(
      r.left,
      size.height - r.bottom,
      r.right,
      size.height - r.top,
    );
    final pieces = uiBlobPieces(g);
    if (pieces.length > 1 && p > 0) {
      final card = flip(pieces[1].rect);
      final r = Radius.circular(
        math.min(pieces[1].radius, card.shortestSide / 2),
      );
      // One analytic rrect blur (Impeller draws it without an offscreen pass).
      canvas.drawRRect(
        RRect.fromRectAndRadius(card.shift(const Offset(0, 8)), r),
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, .70 * math.min(1, p))
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
      );
    }
    canvas.save();
    canvas.translate(0, size.height);
    canvas.scale(1, -1);
    canvas.drawPath(uiBlobPath(g), Paint()..color = fill);
    canvas.restore();
    final tone = this.tone;
    if (tone != null && pieces.length > 1 && p > .6) {
      final card = flip(pieces[1].rect);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          card.deflate(.5),
          Radius.circular(math.min(pieces[1].radius, card.shortestSide / 2)),
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = tone.withValues(alpha: .60 * ((p - .6) / .4).clamp(0, 1)),
      );
    }
  }

  @override
  bool shouldRepaint(_BlobPainter old) =>
      old.progress != progress ||
      old.pillWidth != pillWidth ||
      old.fill != fill ||
      old.tone != tone;
}
