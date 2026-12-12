import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/contracts.dart';

const _removeRed = Color(0xFFFF8E8E);

/// The space between the clock and the rail: the apps the user pinned there
/// (`home add <app>` or long-press on a search result), on a dense grid
/// (~5 columns on a 390 dp phone) or freely placed anywhere in the area by
/// long-press dragging. The empty space keeps the launcher's gestures: double
/// tap locks, long press enters edit mode, pulling down opens notifications.
class HomeSurface extends StatefulWidget {
  const HomeSurface({
    super.key,
    required this.apps,
    required this.iconFor,
    required this.iconColour,
    required this.colourIcons,
    this.showLabels = true,
    this.positions = const {},
    this.onLaunch,
    this.onUnpin,
    this.onPositionChanged,
    this.onPullDown,
    this.onDoubleTap,
    this.onLongPress,
  });

  /// [Settings.homeApps].
  final List<String> apps;
  final Future<List<int>?> Function(String package) iconFor;
  final Color iconColour;
  final bool colourIcons;

  /// [Settings.showAppLabels]: off hides the names and uses the shorter
  /// [compactCellHeight] / [compactRowHeight] cells.
  final bool showLabels;

  /// [Settings.homeAppPositions]: optional `(x, y)` fractions in `0..1`.
  final Map<String, ({double x, double y})> positions;
  final ValueChanged<String>? onLaunch;
  final ValueChanged<String>? onUnpin;

  /// Called when an icon is dropped at a new fractional position, or with
  /// `null` when its position is reset back to the grid.
  final void Function(String package, ({double x, double y})? position)? onPositionChanged;
  final VoidCallback? onPullDown;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onLongPress;

  static const cellWidth = 60.0;
  static const cellHeight = 64.0;
  static const glyphSize = 22.0;
  static const iconLabelGap = 3.0;
  static const rowHeight = 74.0;
  static const compactCellHeight = 44.0;
  static const compactRowHeight = 54.0;
  static const topPad = 16.0;

  /// Responsive column count: 5 columns on ~360-430 dp phones, 4 on narrower.
  static int columnsFor(double width) => (width / 72).floor().clamp(4, 8);

  @override
  State<HomeSurface> createState() => _HomeSurfaceState();
}

class _HomeSurfaceState extends State<HomeSurface> {
  static const _moveThreshold = 10.0;
  static const _removePillHeight = 32.0;
  static const _removePillTop = 4.0;

  double _pulled = 0;
  bool _fired = false;

  String? _draggingPackage;
  final _removeHovered = ValueNotifier<bool>(false);

  String? _menuPackage;
  String? _menuLabel;
  Offset _menuAnchor = Offset.zero;

  /// Optimistic local overrides while async settings persistence settles.
  final Map<String, ({double x, double y})> _pendingPositions = {};
  final Set<String> _pendingReset = {};

  @override
  void didUpdateWidget(HomeSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.positions != oldWidget.positions) {
      _pendingPositions.removeWhere((k, v) => widget.positions[k] == v);
      _pendingReset.removeWhere((k) => !widget.positions.containsKey(k));
    }
    if (_menuPackage != null && !widget.apps.any((e) => parseHomeApp(e)?.package == _menuPackage)) {
      _menuPackage = null;
      _menuLabel = null;
    }
  }

  @override
  void dispose() {
    _removeHovered.dispose();
    super.dispose();
  }

  double get _cellHeight => widget.showLabels ? HomeSurface.cellHeight : HomeSurface.compactCellHeight;
  double get _rowHeight => widget.showLabels ? HomeSurface.rowHeight : HomeSurface.compactRowHeight;

  ({double x, double y})? _effectivePosition(String package) {
    if (_pendingReset.contains(package)) return null;
    return _pendingPositions[package] ?? widget.positions[package];
  }

  void _dismissMenu() {
    if (_menuPackage == null) return;
    setState(() {
      _menuPackage = null;
      _menuLabel = null;
    });
  }

  void _openMenu(String package, String label, Offset anchor) {
    setState(() {
      _menuPackage = package;
      _menuLabel = label;
      _menuAnchor = anchor;
    });
  }

  void _savePosition(String package, ({double x, double y}) pos) {
    setState(() {
      _pendingReset.remove(package);
      _pendingPositions[package] = pos;
    });
    widget.onPositionChanged?.call(package, pos);
  }

  void _resetPosition(String package) {
    setState(() {
      _pendingPositions.remove(package);
      _pendingReset.add(package);
      _menuPackage = null;
      _menuLabel = null;
    });
    widget.onPositionChanged?.call(package, null);
  }

  void _unpin(String package, String label) {
    setState(() {
      _pendingPositions.remove(package);
      _pendingReset.remove(package);
      _menuPackage = null;
      _menuLabel = null;
    });
    widget.onUnpin?.call(label);
  }

  @override
  Widget build(BuildContext context) {
    final pinned = [
      for (final e in widget.apps) parseHomeApp(e),
    ].whereType<({int col, int row, String package, String label})>().toList(growable: false);

    return GestureDetector(
      key: const ValueKey('home-surface'),
      behavior: HitTestBehavior.opaque,
      onTap: _menuPackage != null ? _dismissMenu : null,
      onDoubleTap: _menuPackage != null ? null : widget.onDoubleTap,
      onLongPress: widget.onLongPress,
      onVerticalDragStart: (_) {
        _pulled = 0;
        _fired = false;
      },
      onVerticalDragUpdate: (d) {
        _pulled += d.primaryDelta ?? 0;
        if (!_fired && _pulled >= 48) {
          _fired = true;
          widget.onPullDown?.call();
        }
      },
      child: LayoutBuilder(
        builder: (context, box) {
          final cols = HomeSurface.columnsFor(box.maxWidth);
          final cellStep = box.maxWidth / cols;
          final availW = math.max(0.0, box.maxWidth - HomeSurface.cellWidth);
          final availH = math.max(0.0, box.maxHeight - _cellHeight);
          final removeZone = Rect.fromCenter(
            center: Offset(box.maxWidth / 2, _removePillTop + _removePillHeight / 2),
            width: 140,
            height: 48,
          );

          // Order so any actively dragged icon paints last (above siblings).
          final ordered = _draggingPackage == null
              ? pinned
              : [
                  for (final p in pinned)
                    if (p.package != _draggingPackage) p,
                  for (final p in pinned)
                    if (p.package == _draggingPackage) p,
                ];

          // Compute grid vertical metrics so grid rows stay strictly inside
          // maxHeight (never overlapping a compact home blob below them) and
          // tighten spacing smoothly instead of dropping rows when space shrinks.
          var maxGridRow = -1;
          for (final p in pinned) {
            if (_effectivePosition(p.package) == null) {
              final row = (p.row * homeGridColumns + p.col) ~/ cols;
              if (row > maxGridRow) maxGridRow = row;
            }
          }
          var gridTopPad = HomeSurface.topPad;
          var gridRowHeight = _rowHeight;
          if (maxGridRow >= 0) {
            final needed = gridTopPad + maxGridRow * gridRowHeight + _cellHeight;
            if (needed > box.maxHeight) {
              gridTopPad = math.min(HomeSurface.topPad, math.max(4.0, box.maxHeight - _cellHeight - maxGridRow * _cellHeight));
              if (maxGridRow > 0) {
                gridRowHeight = ((box.maxHeight - gridTopPad - _cellHeight) / maxGridRow).clamp(_cellHeight, _rowHeight);
              }
            }
          }

          return ClipRect(
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (_draggingPackage != null)
                  Positioned(
                    top: _removePillTop,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _removeHovered,
                        builder: (context, hovered, _) => _RemoveTarget(hovered: hovered),
                      ),
                    ),
                  ),
                for (final p in ordered)
                  ..._buildPinnedIcon(
                    p: p,
                    cols: cols,
                    cellStep: cellStep,
                    availW: availW,
                    availH: availH,
                    maxHeight: box.maxHeight,
                    gridTopPad: gridTopPad,
                    gridRowHeight: gridRowHeight,
                    removeZone: removeZone,
                  ),
                if (_menuPackage != null && _menuLabel != null) ...[
                  Positioned.fill(
                    child: GestureDetector(
                      key: const ValueKey('home-icon-menu-barrier'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _dismissMenu,
                    ),
                  ),
                  _buildMenu(box, _menuPackage!, _menuLabel!),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  List<Widget> _buildPinnedIcon({
    required ({int col, int row, String package, String label}) p,
    required int cols,
    required double cellStep,
    required double availW,
    required double availH,
    required double maxHeight,
    required double gridTopPad,
    required double gridRowHeight,
    required Rect removeZone,
  }) {
    final pos = _effectivePosition(p.package);
    final double left;
    final double top;
    if (pos != null) {
      left = pos.x.clamp(0.0, 1.0) * availW;
      top = pos.y.clamp(0.0, 1.0) * availH;
    } else {
      final slot = p.row * homeGridColumns + p.col;
      final col = slot % cols;
      final row = slot ~/ cols;
      left = col * cellStep + (cellStep - HomeSurface.cellWidth) / 2;
      top = gridTopPad + row * gridRowHeight;
      if (top + _cellHeight > maxHeight + 1) return const [];
    }

    return [
      _DraggableHomeIcon(
        key: ValueKey('home-slot-${p.package}'),
        package: p.package,
        label: p.label,
        left: left,
        top: top,
        availW: availW,
        availH: availH,
        removeZone: removeZone,
        moveThreshold: _moveThreshold,
        iconFor: widget.iconFor,
        colour: widget.iconColour,
        colourIcons: widget.colourIcons,
        showLabel: widget.showLabels,
        cellHeight: _cellHeight,
        onTap: widget.onLaunch == null
            ? null
            : () {
                _dismissMenu();
                widget.onLaunch!(p.package);
              },
        onDragStart: () {
          _dismissMenu();
          _removeHovered.value = false;
          setState(() => _draggingPackage = p.package);
        },
        onRemoveHoverChanged: (hovered) {
          if (_removeHovered.value != hovered) _removeHovered.value = hovered;
        },
        onDragCancel: () {
          _removeHovered.value = false;
          if (_draggingPackage == p.package) setState(() => _draggingPackage = null);
        },
        onDragEnd: (outcome) {
          _removeHovered.value = false;
          if (_draggingPackage == p.package) setState(() => _draggingPackage = null);
          switch (outcome) {
            case _DragRemove():
              _unpin(p.package, p.label);
            case _DragPlaced(:final x, :final y):
              _savePosition(p.package, (x: x, y: y));
            case _DragTappedInPlace():
              _openMenu(p.package, p.label, Offset(left + HomeSurface.cellWidth / 2, top));
          }
        },
      ),
    ];
  }

  Widget _buildMenu(BoxConstraints box, String package, String label) {
    const menuWidth = 148.0;
    const menuHeight = 76.0;
    final left = (_menuAnchor.dx - menuWidth / 2).clamp(8.0, math.max(8.0, box.maxWidth - menuWidth - 8.0)).toDouble();
    final preferAbove = _menuAnchor.dy > menuHeight + 12;
    final top = (preferAbove
            ? (_menuAnchor.dy - menuHeight - 6).clamp(8.0, math.max(8.0, box.maxHeight - menuHeight - 8.0))
            : (_menuAnchor.dy + _cellHeight + 6).clamp(8.0, math.max(8.0, box.maxHeight - menuHeight - 8.0)))
        .toDouble();
    final hasCustomPos = _effectivePosition(package) != null;

    return Positioned(
      left: left,
      top: top,
      width: menuWidth,
      child: _IconMenu(
        hasCustomPosition: hasCustomPos,
        onRemove: () => _unpin(package, label),
        onResetPosition: () => _resetPosition(package),
      ),
    );
  }
}

sealed class _DragOutcome {
  const _DragOutcome();
}

final class _DragRemove extends _DragOutcome {
  const _DragRemove();
}

final class _DragPlaced extends _DragOutcome {
  const _DragPlaced(this.x, this.y);
  final double x;
  final double y;
}

final class _DragTappedInPlace extends _DragOutcome {
  const _DragTappedInPlace();
}

class _DraggableHomeIcon extends StatefulWidget {
  const _DraggableHomeIcon({
    super.key,
    required this.package,
    required this.label,
    required this.left,
    required this.top,
    required this.availW,
    required this.availH,
    required this.removeZone,
    required this.moveThreshold,
    required this.iconFor,
    required this.colour,
    required this.colourIcons,
    required this.showLabel,
    required this.cellHeight,
    required this.onTap,
    required this.onDragStart,
    required this.onRemoveHoverChanged,
    required this.onDragCancel,
    required this.onDragEnd,
  });

  final String package;
  final String label;
  final double left;
  final double top;
  final double availW;
  final double availH;
  final Rect removeZone;
  final double moveThreshold;
  final Future<List<int>?> Function(String package) iconFor;
  final Color colour;
  final bool colourIcons;
  final bool showLabel;
  final double cellHeight;
  final VoidCallback? onTap;
  final VoidCallback onDragStart;
  final ValueChanged<bool> onRemoveHoverChanged;
  final VoidCallback onDragCancel;
  final ValueChanged<_DragOutcome> onDragEnd;

  @override
  State<_DraggableHomeIcon> createState() => _DraggableHomeIconState();
}

class _DraggableHomeIconState extends State<_DraggableHomeIcon> {
  final _dragDelta = ValueNotifier<Offset>(Offset.zero);
  bool _dragging = false;
  bool _pressed = false;
  bool _moved = false;
  bool _overRemove = false;
  double _startLeft = 0;
  double _startTop = 0;
  Offset _startPointerInSurface = Offset.zero;

  @override
  void dispose() {
    _dragDelta.dispose();
    super.dispose();
  }

  void _handleLongPressStart(LongPressStartDetails d) {
    _startLeft = widget.left;
    _startTop = widget.top;
    _startPointerInSurface = Offset(widget.left + d.localPosition.dx, widget.top + d.localPosition.dy);
    _moved = false;
    _overRemove = false;
    _dragDelta.value = Offset.zero;
    setState(() {
      _pressed = false;
      _dragging = true;
    });
    widget.onDragStart();
  }

  void _handleLongPressMoveUpdate(LongPressMoveUpdateDetails d) {
    if (!_dragging) return;
    if (!_moved && d.offsetFromOrigin.distance >= widget.moveThreshold) {
      _moved = true;
    }
    final nextLeft = (_startLeft + d.offsetFromOrigin.dx).clamp(0.0, widget.availW);
    final nextTop = (_startTop + d.offsetFromOrigin.dy).clamp(0.0, widget.availH);
    _dragDelta.value = Offset(nextLeft - widget.left, nextTop - widget.top);

    final tileCenter = Offset(nextLeft + HomeSurface.cellWidth / 2, nextTop + widget.cellHeight / 2);
    final pointer = _startPointerInSurface + d.offsetFromOrigin;
    final over = _moved && (widget.removeZone.contains(tileCenter) || widget.removeZone.contains(pointer));
    if (over != _overRemove) {
      _overRemove = over;
      widget.onRemoveHoverChanged(over);
    }
  }

  void _handleLongPressEnd(LongPressEndDetails d) {
    if (!_dragging) return;
    final delta = _dragDelta.value;
    final moved = _moved;
    final overRemove = _overRemove;
    final finalLeft = (widget.left + delta.dx).clamp(0.0, widget.availW);
    final finalTop = (widget.top + delta.dy).clamp(0.0, widget.availH);
    _dragDelta.value = Offset.zero;
    _moved = false;
    _overRemove = false;
    setState(() => _dragging = false);

    if (moved && overRemove) {
      widget.onDragEnd(const _DragRemove());
    } else if (moved) {
      final fx = widget.availW > 0 ? (finalLeft / widget.availW).clamp(0.0, 1.0) : 0.0;
      final fy = widget.availH > 0 ? (finalTop / widget.availH).clamp(0.0, 1.0) : 0.0;
      widget.onDragEnd(_DragPlaced(fx, fy));
    } else {
      widget.onDragEnd(const _DragTappedInPlace());
    }
  }

  void _handleLongPressCancel() {
    if (!_dragging) return;
    _dragDelta.value = Offset.zero;
    _moved = false;
    _overRemove = false;
    setState(() => _dragging = false);
    widget.onDragCancel();
  }

  @override
  Widget build(BuildContext context) {
    final scale = _dragging ? 1.1 : (_pressed ? .92 : 1.0);
    final tile = _HomeIconTile(
      key: ValueKey('home-app-${widget.package}'),
      package: widget.package,
      label: widget.label,
      iconFor: widget.iconFor,
      colour: widget.colour,
      colourIcons: widget.colourIcons,
      showLabel: widget.showLabel,
      scale: scale,
    );

    return Positioned(
      left: widget.left,
      top: widget.top,
      width: HomeSurface.cellWidth,
      height: widget.cellHeight,
      child: ValueListenableBuilder<Offset>(
        valueListenable: _dragDelta,
        child: Semantics(
          button: true,
          label: widget.label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) {
              if (!_dragging) setState(() => _pressed = true);
            },
            onTapUp: (_) {
              if (_pressed) setState(() => _pressed = false);
            },
            onTapCancel: () {
              if (_pressed) setState(() => _pressed = false);
            },
            onTap: widget.onTap,
            onLongPressStart: _handleLongPressStart,
            onLongPressMoveUpdate: _handleLongPressMoveUpdate,
            onLongPressEnd: _handleLongPressEnd,
            onLongPressCancel: _handleLongPressCancel,
            child: tile,
          ),
        ),
        builder: (_, delta, child) => Transform.translate(offset: delta, child: child),
      ),
    );
  }
}

class _RemoveTarget extends StatelessWidget {
  const _RemoveTarget({required this.hovered});
  final bool hovered;

  @override
  Widget build(BuildContext context) {
    final bg = hovered ? _removeRed.withValues(alpha: .22) : context.ui.surfaceRaised;
    final border = hovered ? _removeRed : context.ui.border;
    final fg = hovered ? _removeRed : context.ui.textMuted;
    return AnimatedScale(
      scale: hovered ? 1.06 : 1.0,
      duration: context.uiAnimate ? context.ui.motionFast : Duration.zero,
      child: DecoratedBox(
        key: const ValueKey('home-remove-target'),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              UiIcon(HugeIcons.strokeRoundedCancel01, size: 14, color: fg),
              const SizedBox(width: 6),
              Text(
                'remove',
                style: context.uiText.code.copyWith(fontSize: 11, color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IconMenu extends StatelessWidget {
  const _IconMenu({
    required this.hasCustomPosition,
    required this.onRemove,
    required this.onResetPosition,
  });

  final bool hasCustomPosition;
  final VoidCallback onRemove;
  final VoidCallback onResetPosition;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        key: const ValueKey('home-icon-menu'),
        decoration: BoxDecoration(
          color: context.ui.surfaceRaised,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: context.ui.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GestureDetector(
              key: const ValueKey('home-icon-menu-remove'),
              behavior: HitTestBehavior.opaque,
              onTap: onRemove,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    const UiIcon(HugeIcons.strokeRoundedCancel01, size: 13, color: _removeRed),
                    const SizedBox(width: 8),
                    Text(
                      'remove',
                      style: context.uiText.code.copyWith(fontSize: 11, color: _removeRed),
                    ),
                  ],
                ),
              ),
            ),
            Container(height: 1, color: context.ui.border),
            GestureDetector(
              key: const ValueKey('home-icon-menu-reset'),
              behavior: HitTestBehavior.opaque,
              onTap: onResetPosition,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text(
                  'reset position',
                  style: context.uiText.code.copyWith(
                    fontSize: 11,
                    color: hasCustomPosition ? context.ui.text : context.ui.textMuted,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
}

/// Home's middle area while the prompt searches: the pinned icons
/// ([home]) and the app search ([results]) share it. As a search starts the
/// pinned icons fly away (the layer grows from its centre, so each icon moves
/// out, and fades) while the results fly in; clearing it runs the other way
/// and the pinned icons settle back on their own (saved) spots, since their
/// layout is never touched. Only transforms and opacity animate, nothing
/// ticks at rest, and with reduced motion it switches at once.
class HomeSearchStage extends StatefulWidget {
  const HomeSearchStage({
    super.key,
    required this.searching,
    required this.home,
    required this.results,
  });

  /// The prompt has text: the results own the area.
  final bool searching;

  /// The pinned icons ([HomeSurface]).
  final Widget home;

  /// The results ([HomeSearchResults]); with no apps while not searching, so
  /// the last ones fly out.
  final Widget results;

  /// How long the pinned icons take to fly away or back.
  static const flight = Duration(milliseconds: 320);

  /// How far the pinned layer grows as its icons fly out.
  static const flyScale = 1.18;

  @override
  State<HomeSearchStage> createState() => _HomeSearchStageState();
}

class _HomeSearchStageState extends State<HomeSearchStage> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: HomeSearchStage.flight,
    value: widget.searching ? 1 : 0,
  )..addStatusListener(_status);

  late final Animation<double> _curve = CurvedAnimation(
    parent: _c,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic.flipped,
  );
  late final Animation<double> _homeOpacity = Tween<double>(begin: 1, end: 0).animate(_curve);
  late final Animation<double> _homeScale = Tween<double>(begin: 1, end: HomeSearchStage.flyScale).animate(_curve);

  void _status(AnimationStatus _) {
    // Only the ends change what is in the tree (the home layer leaves once it
    // has flown away; the results leave once they have flown out).
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(HomeSearchStage old) {
    super.didUpdateWidget(old);
    if (widget.searching == old.searching) return;
    if (!context.uiAnimate) {
      _c.value = widget.searching ? 1 : 0;
    } else if (widget.searching) {
      _c.forward();
    } else {
      _c.reverse();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final homeShown = !_c.isCompleted;
    final resultsShown = widget.searching || !_c.isDismissed;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (homeShown)
          IgnorePointer(
            key: const ValueKey('home-search-stage-home'),
            ignoring: widget.searching,
            child: FadeTransition(
              opacity: _homeOpacity,
              child: ScaleTransition(scale: _homeScale, child: widget.home),
            ),
          ),
        if (resultsShown)
          IgnorePointer(
            key: const ValueKey('home-search-stage-results'),
            ignoring: !widget.searching,
            child: widget.results,
          ),
      ],
    );
  }
}

/// The app search on home: the apps the prompt finds, on the home grid's
/// columns with the same icon tile (size, glyph, label) as the pinned apps.
/// They fill from the bottom, next to the thumb: the first result is the
/// bottom-left cell just above the prompt, left to right, and further rows
/// stack upward; a row keeps its place as the results narrow. More rows than
/// fit scroll. Results fly in (staggered), move to their new cell or fade out
/// as the query changes, and fly out when [apps] empties. Tap opens the app;
/// long press pins it to home.
class HomeSearchResults extends StatefulWidget {
  const HomeSearchResults({
    super.key,
    required this.apps,
    required this.iconFor,
    required this.iconColour,
    required this.colourIcons,
    required this.onLaunch,
    required this.onPin,
  });

  final List<AppInfo> apps;
  final Future<List<int>?> Function(String package) iconFor;
  final Color iconColour;
  final bool colourIcons;
  final ValueChanged<AppInfo> onLaunch;
  final ValueChanged<AppInfo> onPin;

  /// Gap between the first row and the bottom of the area (the prompt).
  static const bottomPad = 6.0;

  /// One icon's fly in, move or fly out.
  static const cellMotion = Duration(milliseconds: 200);

  /// The delay between one icon and the next (capped, see [maxStagger]).
  static const stagger = Duration(milliseconds: 18);
  static const maxStagger = Duration(milliseconds: 140);

  /// How far (in cells) an icon travels as it flies in or out.
  static const flyCells = .6;

  @override
  State<HomeSearchResults> createState() => _HomeSearchResultsState();
}

class _ResultCell {
  _ResultCell(this.app, this.slot);
  AppInfo app;

  /// Index in the results; `-1` while flying out (it keeps [lastSlot]).
  int slot;
  late int lastSlot = slot;
  Animation<double> opacity = const AlwaysStoppedAnimation(1);

  /// In cell sizes (SlideTransition), towards zero (its cell).
  Animation<Offset> slide = const AlwaysStoppedAnimation(Offset.zero);

  bool get leaving => slot < 0;
}

class _HomeSearchResultsState extends State<HomeSearchResults> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this)..addStatusListener(_status);

  /// By package; insertion order is irrelevant, cells are placed by slot.
  final Map<String, _ResultCell> _cells = {};
  int _cols = 5;
  double _cellStep = 72;
  bool _animate = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animate = context.uiAnimate;
    if (_cells.isEmpty && widget.apps.isNotEmpty) _sync(widget.apps, enterFromNothing: true);
  }

  @override
  void didUpdateWidget(HomeSearchResults old) {
    super.didUpdateWidget(old);
    if (!_samePackages(old.apps, widget.apps)) _sync(widget.apps);
  }

  static bool _samePackages(List<AppInfo> a, List<AppInfo> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].package != b[i].package) return false;
    }
    return true;
  }

  void _status(AnimationStatus s) {
    if (s != AnimationStatus.completed || !mounted) return;
    // Settled: drop the cells that flew out and pin the rest still, so
    // nothing keeps listening to the controller.
    setState(() {
      _cells.removeWhere((_, c) => c.leaving);
      for (final c in _cells.values) {
        c.opacity = const AlwaysStoppedAnimation(1);
        c.slide = const AlwaysStoppedAnimation(Offset.zero);
      }
    });
  }

  /// Bottom-left of [slot]'s cell, measured up from the area's bottom.
  Offset _cellOrigin(int slot) => Offset(
        (slot % _cols) * _cellStep + (_cellStep - HomeSurface.cellWidth) / 2,
        HomeSearchResults.bottomPad + (slot ~/ _cols) * HomeSurface.rowHeight,
      );

  /// Brings [_cells] to [apps]: new ones fly in, kept ones move to their new
  /// cell from where they are now (also mid-flight), the rest fly out.
  void _sync(List<AppInfo> apps, {bool enterFromNothing = false}) {
    final next = {for (var i = 0; i < apps.length; i++) apps[i].package: i};
    if (!_animate) {
      _c.stop();
      _cells.removeWhere((k, _) => !next.containsKey(k));
      for (var i = 0; i < apps.length; i++) {
        final cell = _cells.putIfAbsent(apps[i].package, () => _ResultCell(apps[i], i));
        cell
          ..app = apps[i]
          ..slot = i
          ..lastSlot = i
          ..opacity = const AlwaysStoppedAnimation(1)
          ..slide = const AlwaysStoppedAnimation(Offset.zero);
      }
      return;
    }

    // Where each cell is drawn right now, before the controller restarts.
    final now = {
      for (final e in _cells.entries) e.key: (opacity: e.value.opacity.value, slide: e.value.slide.value),
    };
    final stagger = HomeSearchResults.stagger.inMicroseconds;
    final maxStagger = HomeSearchResults.maxStagger.inMicroseconds;
    final motion = HomeSearchResults.cellMotion.inMicroseconds;
    var order = 0;
    final delays = <String, int>{};

    for (final e in _cells.entries) {
      if (!next.containsKey(e.key)) {
        if (!e.value.leaving) e.value.lastSlot = e.value.slot;
        e.value.slot = -1;
      }
    }
    for (var i = 0; i < apps.length; i++) {
      final cell = _cells[apps[i].package];
      if (cell == null) {
        _cells[apps[i].package] = _ResultCell(apps[i], i);
      } else {
        final from = cell.leaving ? cell.lastSlot : cell.slot;
        cell
          ..app = apps[i]
          ..slot = i
          ..lastSlot = from;
      }
    }
    // Staggered by cell, the first result (bottom left) first.
    final sorted = _cells.entries.toList()
      ..sort((a, b) => (a.value.leaving ? a.value.lastSlot : a.value.slot)
          .compareTo(b.value.leaving ? b.value.lastSlot : b.value.slot));
    for (final e in sorted) {
      delays[e.key] = math.min(order++ * stagger, maxStagger);
    }
    final total = motion + (delays.values.fold<int>(0, math.max));
    _c.duration = Duration(microseconds: total);

    final cellSize = const Size(HomeSurface.cellWidth, HomeSurface.cellHeight);
    for (final e in _cells.entries) {
      final cell = e.value;
      final was = now[e.key];
      final start = delays[e.key]! / total;
      final end = (delays[e.key]! + motion) / total;
      final curve = CurvedAnimation(
        parent: _c,
        curve: Interval(start, end, curve: cell.leaving ? Curves.easeInCubic : Curves.easeOutCubic),
      );
      Offset from;
      double fromOpacity;
      Offset to = Offset.zero;
      double toOpacity = 1;
      if (cell.leaving) {
        // Out: down towards the prompt, fading.
        from = was?.slide ?? Offset.zero;
        fromOpacity = was?.opacity ?? 1;
        to = const Offset(0, HomeSearchResults.flyCells);
        toOpacity = 0;
      } else if (was == null || enterFromNothing) {
        // In: up from the prompt.
        from = const Offset(0, HomeSearchResults.flyCells);
        fromOpacity = 0;
      } else {
        // Kept: from its old cell (plus wherever it was mid-move) to the new.
        final a = _cellOrigin(cell.lastSlot);
        final b = _cellOrigin(cell.slot);
        // Origins go up from the bottom, the slide goes down the screen.
        from = was.slide + Offset((a.dx - b.dx) / cellSize.width, (b.dy - a.dy) / cellSize.height);
        fromOpacity = was.opacity;
        cell.lastSlot = cell.slot;
      }
      cell
        ..slide = Tween<Offset>(begin: from, end: to).animate(curve)
        ..opacity = Tween<double>(begin: fromOpacity, end: toOpacity).animate(curve);
    }
    _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// The grid as last built, for [_builtWidth] and [_builtVersion]: when only
  /// the height changes (the header folding as the keyboard opens), the same
  /// widget is returned and the cells are not rebuilt each frame.
  Widget? _built;
  double? _builtWidth;
  int _builtVersion = -1;
  int _version = 0;

  @override
  Widget build(BuildContext context) {
    // Anything that rebuilds this state (new apps, colours, callbacks) is a
    // new version; the LayoutBuilder below reuses the grid otherwise.
    _version++;
    return LayoutBuilder(builder: _grid);
  }

  Widget _grid(BuildContext context, BoxConstraints box) {
    if (_built != null && _builtWidth == box.maxWidth && _builtVersion == _version) return _built!;
    _builtWidth = box.maxWidth;
    _builtVersion = _version;
    return _built = _buildGrid(box);
  }

  Widget _buildGrid(BoxConstraints box) {
          _cols = HomeSurface.columnsFor(box.maxWidth);
          _cellStep = box.maxWidth / _cols;
          var lastSlot = -1;
          for (final c in _cells.values) {
            lastSlot = math.max(lastSlot, c.leaving ? c.lastSlot : c.slot);
          }
          final rows = lastSlot < 0 ? 0 : lastSlot ~/ _cols + 1;
          final cells = _cells.values.toList()..sort((a, b) => (a.leaving ? 1 : 0) - (b.leaving ? 1 : 0));
          // Reversed: the scroll starts at the bottom and content shorter than
          // the area sits at its bottom, so the first row is just above the
          // prompt and extra rows scroll in from the top.
          return SingleChildScrollView(
            key: const ValueKey('home-search-grid'),
            reverse: true,
            physics: const ClampingScrollPhysics(),
            child: SizedBox(
              width: box.maxWidth,
              height: HomeSearchResults.bottomPad + rows * HomeSurface.rowHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final cell in cells)
                    _cellWidget(cell),
                ],
              ),
            ),
          );
  }

  Widget _cellWidget(_ResultCell cell) {
    final o = _cellOrigin(cell.leaving ? cell.lastSlot : cell.slot);
    final app = cell.app;
    return Positioned(
      key: ValueKey('home-search-cell-${app.package}'),
      left: o.dx,
      bottom: o.dy,
      width: HomeSurface.cellWidth,
      height: HomeSurface.cellHeight,
      child: IgnorePointer(
        ignoring: cell.leaving,
        child: FadeTransition(
          opacity: cell.opacity,
          child: SlideTransition(
            position: cell.slide,
            child: _HomeIcon(
              key: ValueKey(cell.leaving ? 'home-search-leaving-${app.package}' : 'home-search-${app.package}'),
              package: app.package,
              label: app.label.toLowerCase(),
              iconFor: widget.iconFor,
              colour: widget.iconColour,
              colourIcons: widget.colourIcons,
              onTap: () => widget.onLaunch(app),
              onLongPress: () => widget.onPin(app),
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeIcon extends StatelessWidget {
  const _HomeIcon({
    super.key,
    required this.package,
    required this.label,
    required this.iconFor,
    required this.colour,
    required this.colourIcons,
    this.onTap,
    this.onLongPress,
  });
  final String package;
  final String label;
  final Future<List<int>?> Function(String package) iconFor;
  final Color colour;
  final bool colourIcons;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => UiInteractive(
        onTap: onTap,
        onLongPress: onLongPress,
        padTouchTarget: false,
        semanticLabel: label,
        builder: (_, state) => _HomeIconTile(
          package: package,
          label: label,
          iconFor: iconFor,
          colour: colour,
          colourIcons: colourIcons,
          scale: state.pressed ? .92 : 1,
        ),
      );
}

class _HomeIconTile extends StatelessWidget {
  const _HomeIconTile({
    super.key,
    required this.package,
    required this.label,
    required this.iconFor,
    required this.colour,
    required this.colourIcons,
    this.showLabel = true,
    required this.scale,
  });

  final String package;
  final String label;
  final Future<List<int>?> Function(String package) iconFor;
  final Color colour;
  final bool colourIcons;
  final bool showLabel;
  final double scale;

  static final _futures = <String, Future<List<int>?>>{};
  static final _images = <String, MemoryImage>{};

  Future<List<int>?> _icon() => _futures.putIfAbsent(
        package,
        () => iconFor(package).then((b) {
          if (b == null) _futures.remove(package);
          return b;
        }),
      );

  @override
  Widget build(BuildContext context) => AnimatedScale(
        scale: scale,
        duration: context.uiAnimate ? context.ui.motionFast : Duration.zero,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox.square(
              dimension: HomeSurface.glyphSize,
              child: FutureBuilder<List<int>?>(
                future: _icon(),
                builder: (_, snap) {
                  final b = snap.data;
                  if (b == null) return UiIcon(HugeIcons.strokeRoundedSquare, size: 18, color: colour);
                  final image = _images.putIfAbsent(package, () => MemoryImage(Uint8List.fromList(b)));
                  // The tint is applied while painting (DecorationImage),
                  // not through an offscreen ColorFiltered layer.
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      image: DecorationImage(
                        image: image,
                        fit: BoxFit.contain,
                        colorFilter: colourIcons ? null : homeIconFilter(colour),
                      ),
                    ),
                  );
                },
              ),
            ),
            if (showLabel) ...[
              const SizedBox(height: HomeSurface.iconLabelGap),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: context.uiText.code.copyWith(
                  fontSize: 10,
                  height: 13 / 10,
                  color: context.ui.text,
                  shadows: const [Shadow(color: Color(0x99000000), blurRadius: 3, offset: Offset(0, 1))],
                ),
              ),
            ],
          ],
        ),
      );
}

/// Paints an app icon as a single-colour glyph: its brightness becomes
/// [tint]'s opacity (the same idea as the apps list).
ColorFilter homeIconFilter(Color tint) {
  final r = tint.r * 255, g = tint.g * 255, b = tint.b * 255;
  return ColorFilter.matrix(<double>[
    0, 0, 0, 0, r, //
    0, 0, 0, 0, g, //
    0, 0, 0, 0, b, //
    0.2126, 0.7152, 0.0722, 0, 0,
  ]);
}
