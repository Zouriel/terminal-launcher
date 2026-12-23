part of '../terminal_shell.dart';

/// Where each header piece sits in each view, so it can fly between them.
/// Ids are `<view>/<piece>`: view is launcher or terminal, piece is banner or
/// time. A view fading out and its replacement can both be mounted, so each id
/// keeps a list and the newest one wins.
class _FlightRegistry {
  final _anchors = <String, List<BuildContext>>{};

  /// Pieces in flight: their resting copies are hidden meanwhile.
  final hidden = ValueNotifier<Set<String>>(const {});

  Rect? rectOf(String id, RenderBox layer) {
    final list = _anchors[id];
    if (list == null) return null;
    for (final c in list.reversed) {
      final box = c.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        return MatrixUtils.transformRect(
          box.getTransformTo(layer),
          Offset.zero & box.size,
        );
      }
    }
    return null;
  }
}

class _FlightAnchor extends StatefulWidget {
  const _FlightAnchor({
    required this.registry,
    required this.id,
    required this.child,
  });
  final _FlightRegistry registry;
  final String id;
  final Widget child;

  static Widget wrap(_FlightRegistry? registry, String id, Widget child) =>
      registry == null
      ? child
      : _FlightAnchor(registry: registry, id: id, child: child);

  @override
  State<_FlightAnchor> createState() => _FlightAnchorState();
}

class _FlightAnchorState extends State<_FlightAnchor> {
  String get _piece => widget.id.split('/').last;

  @override
  void initState() {
    super.initState();
    widget.registry._anchors.putIfAbsent(widget.id, () => []).add(context);
  }

  @override
  void dispose() {
    widget.registry._anchors[widget.id]?.remove(context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Set<String>>(
    valueListenable: widget.registry.hidden,
    // Invisible but still laid out and tappable while its copy flies.
    builder: (_, hidden, child) =>
        Opacity(opacity: hidden.contains(_piece) ? 0 : 1, child: child),
    child: widget.child,
  );
}

class _Flight {
  const _Flight(this.piece, this.from, this.to);
  final String piece;
  final Rect from;
  final Rect to;
}

/// Draws the banner and time moving between the launcher header and the
/// small terminal header: the banner shrinks and rises into a terminal and
/// grows back down on the way out, while the rest of each view cross-fades.
/// Only paints while a flight runs; nothing is drawn or ticks otherwise.
class _FlightLayer extends StatefulWidget {
  const _FlightLayer({
    super.key,
    required this.registry,
    required this.banner,
    required this.clock24,
    required this.clock,
    required this.rail,
  });
  final _FlightRegistry registry;

  /// The rail tab as it is now, flown from where the rail was to where it is.
  final Widget rail;
  final String banner;
  final bool clock24;
  final DateTime Function() clock;

  @override
  State<_FlightLayer> createState() => _FlightLayerState();
}

class _FlightLayerState extends State<_FlightLayer>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this);
  List<_Flight> _flights = const [];
  bool _toTerminal = true;

  /// Called while the shell builds the new view; measures both ends once that
  /// frame is laid out.
  void fly({required bool toTerminal, required Duration duration}) {
    final from = toTerminal ? 'launcher' : 'terminal';
    final to = toTerminal ? 'terminal' : 'launcher';
    // The rail is one widget that moves, so where it was is read now, before
    // this frame lays it out in its new place.
    final before = context.findRenderObject();
    final railFrom = before is RenderBox && before.hasSize
        ? widget.registry.rectOf('$from/rail', before)
        : null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final layer = context.findRenderObject();
      if (layer is! RenderBox || !layer.hasSize) return;
      final flights = <_Flight>[];
      final railTo = widget.registry.rectOf('$to/rail', layer);
      if (railFrom != null && railTo != null && railFrom != railTo) {
        // Only the tab flies; the stats fade with the views.
        Rect tabOf(Rect r) => Rect.fromCenter(
          center: r.center,
          width: railTabWidth(1),
          height: railTabHeight,
        );
        flights.add(_Flight('rail', tabOf(railFrom), tabOf(railTo)));
      }
      for (final piece in const ['banner', 'time']) {
        final a = widget.registry.rectOf('$from/$piece', layer);
        final b = widget.registry.rectOf('$to/$piece', layer);
        if (a != null && b != null) flights.add(_Flight(piece, a, b));
      }
      _controller.stop();
      if (flights.isEmpty) {
        _finish();
        return;
      }
      setState(() {
        _flights = flights;
        _toTerminal = toTerminal;
      });
      widget.registry.hidden.value = {for (final f in flights) f.piece};
      _controller.duration = duration;
      _controller.forward(from: 0).whenCompleteOrCancel(() {
        if (mounted && identical(_flights, flights)) _finish();
      });
    });
  }

  void _finish() {
    widget.registry.hidden.value = const {};
    if (_flights.isNotEmpty) setState(() => _flights = const []);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_flights.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = Curves.easeInOutCubic.transform(_controller.value);
          return Stack(
            key: const ValueKey('header-flight'),
            children: [
              for (final f in _flights)
                Positioned.fromRect(
                  key: ValueKey('flight-${f.piece}'),
                  rect: Rect.lerp(f.from, f.to, t)!,
                  child: switch (f.piece) {
                    'banner' => _AsciiBanner(
                      text: widget.banner,
                      glitch: false,
                      active: false,
                    ),
                    'rail' => OverflowBox(
                      maxWidth: double.infinity,
                      child: widget.rail,
                    ),
                    _ => _time(context, t),
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  /// One time that moves: the big clock has seconds and the small one
  /// doesn't, so the `:ss` part folds away (or opens up) as it flies.
  Widget _time(BuildContext context, double t) {
    final now = widget.clock();
    final small = clockText(now, widget.clock24);
    // 24h "16:40", 12h "4:40 pm": the seconds go after the minutes.
    final cut = small.indexOf(' ');
    final hm = cut < 0 ? small : small.substring(0, cut);
    final suffix = cut < 0 ? '' : small.substring(cut);
    final ss = ':${now.second.toString().padLeft(2, '0')}';
    final style = context.uiText.code.copyWith(
      fontSize: 72,
      color: context.ui.text,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final seconds = _toTerminal ? 1 - t : t;
    return FittedBox(
      fit: BoxFit.contain,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(hm, style: style),
          ClipRect(
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: seconds,
              child: Opacity(
                opacity: seconds,
                child: Text(ss, style: style),
              ),
            ),
          ),
          if (suffix.isNotEmpty) Text(suffix, style: style),
        ],
      ),
    );
  }
}

/// The tab switch flight (home <-> terminal), as the design's sequence times it.
const tabFlight = Duration(milliseconds: 480);
