part of '../terminal_shell.dart';

/// The key bar's 16 keys, row by row (two rows of eight). [pair] is the
/// current bracket pair, e.g. "()".
/// The byte CTRL+[ch] sends, as xterm does: letters and @[\\]^_ to 0x00-0x1f,
/// space/2 to NUL, 3-7 to ESC..US, 8 and ? to DEL, / and - to US.
int? terminalControlByte(String ch) {
  if (ch.length != 1) return null;
  final value = ch.codeUnitAt(0);
  if ((value >= 0x40 && value <= 0x5f) || (value >= 0x60 && value <= 0x7e)) {
    final upper = value >= 0x60 ? value - 0x20 : value;
    return upper & 0x1f;
  }
  return switch (ch) {
    ' ' || '2' => 0x00,
    '3' => 0x1b,
    '4' => 0x1c,
    '5' => 0x1d,
    '6' => 0x1e,
    '7' || '/' || '-' => 0x1f,
    '8' || '?' => 0x7f,
    _ => null,
  };
}

/// Ctrl+arrow as xterm sends it (`ESC[1;5A`), Ctrl+Shift+arrow `ESC[1;6A`;
/// null if [data] isn't an arrow.
String? modifiedArrow(String data, {bool shift = false}) {
  const arrows = {'\x1b[A': 'A', '\x1b[B': 'B', '\x1b[C': 'C', '\x1b[D': 'D'};
  final letter = arrows[data];
  if (letter == null) return null;
  return '\x1b[1;${shift ? 6 : 5}$letter';
}

List<String> keyBarLayout(String pair) => [
  'tab', '-', '_', pair[0], '↑', pair[1], '/', 'esc', //
  '~', ':', '"', '←', '↓', '→', '|', 'ctrl', //
];

/// Shows [child] while [visible], growing from nothing (and fading) on the
/// way in and shrinking away on the way out. Animates only during the change;
/// instant with animations off. Hidden, the child isn't built at all.
class _KeyBarReveal extends StatelessWidget {
  const _KeyBarReveal({required this.visible, required this.child});
  final bool visible;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (!context.uiAnimate) {
      return visible
          ? child
          : const SizedBox(
              key: ValueKey('key-bar-hidden'),
              width: double.infinity,
            );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1 : 0),
      duration: context.ui.motionBase,
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, t, child) {
        if (t <= 0)
          return const SizedBox(
            key: ValueKey('key-bar-hidden'),
            width: double.infinity,
          );
        if (t >= 1) return child!;
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: t,
            child: Opacity(opacity: t, child: child),
          ),
        );
      },
    );
  }
}

class _KeyBar extends StatelessWidget {
  const _KeyBar({
    required this.bracket,
    required this.pickerOpen,
    required this.onPickerChanged,
    required this.onKey,
    required this.ctrlArmed,
    required this.onCtrl,
    required this.onBracket,
  });
  final String bracket;
  final bool pickerOpen;
  final ValueChanged<bool> onPickerChanged;
  final ValueChanged<String> onKey;
  final bool ctrlArmed;
  final ValueChanged<bool> onCtrl;
  final ValueChanged<String> onBracket;
  @override
  Widget build(BuildContext c) {
    final pair = bracket.length == 2 ? bracket : '()';
    // Two rows of eight: arrows centred under ↑, `~` under tab, CTRL under
    // esc. Extra characters live in pop-ups: long-press `:` for `;`, `-` for
    // `+`. Tabs live in the row under the banner.
    final keys = keyBarLayout(pair);
    return KeyedSubtree(
      key: const ValueKey('key-bar'),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: c.ui.space1),
        child: Column(
          children: [
            for (var row = 0; row < 2; row++)
              SizedBox(
                height: 46,
                child: Row(
                  children: [
                    for (var col = 0; col < 8; col++)
                      Expanded(
                        child: keys[row * 8 + col].isEmpty
                            ? const SizedBox.shrink()
                            : keys[row * 8 + col] == '-'
                            ? PopKey(
                                label: '-',
                                onTap: () => onKey('-'),
                                options: [PopOption('+', () => onKey('+'))],
                              )
                            : keys[row * 8 + col] == ':'
                            ? PopKey(
                                label: ':',
                                onTap: () => onKey(':'),
                                options: [PopOption(';', () => onKey(';'))],
                              )
                            : keys[row * 8 + col] == 'ctrl'
                            ? _CtrlKey(armed: ctrlArmed, onCtrl: onCtrl)
                            : _Key(
                                label: keys[row * 8 + col],
                                onTap: () =>
                                    keys[row * 8 + col] == pair[0] ||
                                        keys[row * 8 + col] == pair[1]
                                    ? onBracket(keys[row * 8 + col])
                                    : onKey(keys[row * 8 + col]),
                                onLongPress:
                                    keys[row * 8 + col] == pair[0] ||
                                        keys[row * 8 + col] == pair[1]
                                    ? () => onPickerChanged(!pickerOpen)
                                    : null,
                              ),
                      ),
                  ],
                ),
              ),
            if (pickerOpen)
              SizedBox(
                height: 40,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final option in const ['()', '[]', '{}', '<>'])
                      UiInteractive(
                        padTouchTarget: false,
                        onTap: () {
                          onBracket(option);
                          onPickerChanged(false);
                        },
                        builder: (_, state) => Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: c.ui.space3,
                          ),
                          child: Text(
                            option,
                            style: c.uiText.code.copyWith(
                              color: option == pair ? c.ui.primary : c.ui.text,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One choice in a [PopKey]'s pop-up.
class PopOption {
  const PopOption(this.label, this.onSelect, {this.active = false});
  final String label;
  final VoidCallback onSelect;
  final bool active;
}

/// A key cap that types/acts on tap; long-press shows [options] in a row of
/// caps above it, and sliding onto one and letting go picks it (unlike CTRL,
/// which arms a modifier, this acts straight away).
class PopKey extends StatefulWidget {
  const PopKey({
    super.key,
    required this.label,
    required this.onTap,
    this.options = const [],
    this.highlighted = false,
  });
  final String label;
  final VoidCallback onTap;
  final List<PopOption> options;
  final bool highlighted;
  @override
  State<PopKey> createState() => _PopKeyState();
}

class _PopKeyState extends State<PopKey> {
  bool _open = false;
  int? _hover;

  double _itemWidth(double keyWidth) {
    final screen = MediaQuery.sizeOf(context).width;
    final n = widget.options.length;
    return n == 0 ? keyWidth : math.min(keyWidth, (screen - 16) / n);
  }

  void _track(PointerMoveEvent event) {
    if (!_open) return;
    final box = context.findRenderObject();
    if (box is! RenderBox) return;
    final local = box.globalToLocal(event.position);
    final width = _itemWidth(box.size.width);
    final index = (local.dx / width).floor();
    final over = local.dy < 0 && index >= 0 && index < widget.options.length;
    setState(() => _hover = over ? index : null);
  }

  void _release(PointerUpEvent event) {
    if (!_open) return;
    final pick = _hover;
    setState(() {
      _open = false;
      _hover = null;
    });
    if (pick != null) widget.options[pick].onSelect();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final itemWidth = _itemWidth(box.maxWidth);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Listener(
            onPointerMove: _track,
            onPointerUp: _release,
            child: _Key(
              label: widget.label,
              highlighted: widget.highlighted,
              bordered: widget.options.isNotEmpty,
              onTap: widget.onTap,
              onLongPress: widget.options.isEmpty
                  ? null
                  : () => setState(() => _open = true),
            ),
          ),
          if (_open)
            for (var i = 0; i < widget.options.length; i++)
              Positioned(
                left: i * itemWidth + 3,
                width: itemWidth - 6,
                bottom: 43,
                height: 40,
                child: DecoratedBox(
                  key: ValueKey('pop-${widget.options[i].label}'),
                  decoration: BoxDecoration(
                    // Solid, so the keys underneath don't show through.
                    color: i == _hover || widget.options[i].active
                        ? context.ui.primary
                        : popUpCapColour,
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x99000000),
                        blurRadius: 6,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Text(
                      widget.options[i].label,
                      style: context.uiText.code.copyWith(
                        color: i == _hover || widget.options[i].active
                            ? context.ui.primaryContrast
                            : context.ui.text,
                      ),
                    ),
                  ),
                ),
              ),
        ],
      );
    },
  );
}

class _CtrlKey extends StatefulWidget {
  const _CtrlKey({required this.armed, required this.onCtrl});
  final bool armed;
  final ValueChanged<bool> onCtrl;

  @override
  State<_CtrlKey> createState() => _CtrlKeyState();
}

class _CtrlKeyState extends State<_CtrlKey> {
  bool _shiftVisible = false;
  bool _slidingToShift = false;

  void _showShift() => setState(() => _shiftVisible = true);

  void _track(PointerMoveEvent event) {
    if (!_shiftVisible) return;
    final box = context.findRenderObject();
    if (box is! RenderBox) return;
    final local = box.globalToLocal(event.position);
    // Only the SHIFT cap itself (just above CTRL) counts; sliding up and
    // away to the side means "not SHIFT".
    _slidingToShift =
        local.dx >= 0 &&
        local.dx <= box.size.width &&
        local.dy < 0 &&
        local.dy >= -box.size.height;
  }

  void _release(PointerUpEvent event) {
    if (!_shiftVisible) return;
    final shift = _slidingToShift;
    setState(() {
      _shiftVisible = false;
      _slidingToShift = false;
    });
    widget.onCtrl(shift);
  }

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      Listener(
        onPointerMove: _track,
        onPointerUp: _release,
        child: UiInteractive(
          padTouchTarget: false,
          onTap: () => widget.onCtrl(false),
          onLongPress: _showShift,
          semanticLabel: 'CTRL',
          builder: (_, state) => Padding(
            padding: const EdgeInsets.all(3),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: state.pressed
                    ? Color.lerp(
                        context.ui.surface,
                        const Color(0xffffffff),
                        .18,
                      )
                    : context.ui.surface,
                border: Border.all(color: context.ui.primary, width: 1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(
                child: Text(
                  'CTRL',
                  style: context.uiText.code.copyWith(
                    color: widget.armed ? context.ui.primary : context.ui.text,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      if (_shiftVisible)
        Positioned(
          left: 3,
          right: 3,
          bottom: 43,
          height: 40,
          child: UiInteractive(
            padTouchTarget: false,
            onTap: () => setState(() => _slidingToShift = true),
            semanticLabel: 'SHIFT',
            builder: (_, state) => DecoratedBox(
              decoration: BoxDecoration(
                color: context.ui.primary,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(
                child: Text(
                  'SHIFT',
                  style: context.uiText.code.copyWith(
                    color: context.ui.primaryContrast,
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

class _Key extends StatelessWidget {
  const _Key({
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.highlighted = false,
    this.bordered = false,
  });
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool highlighted;

  /// Keys that hide more under a long press wear CTRL's accent outline.
  final bool bordered;
  @override
  Widget build(BuildContext c) => UiInteractive(
    padTouchTarget: false,
    onTap: onTap,
    onLongPress: onLongPress,
    semanticLabel: label,
    // A key cap like the phone keyboard's: rounded grey, a little lighter
    // while pressed.
    builder: (_, s) => Padding(
      padding: const EdgeInsets.all(3),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: highlighted
              ? c.ui.primary
              : s.pressed
              ? Color.lerp(c.ui.surface, const Color(0xffffffff), .18)
              : c.ui.surface,
          border: bordered ? Border.all(color: c.ui.primary, width: 1) : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Text(
            label,
            style: c.uiText.code.copyWith(
              color: highlighted
                  ? c.ui.primaryContrast
                  : s.pressed
                  ? c.ui.primary
                  : c.ui.text,
            ),
          ),
        ),
      ),
    ),
  );
}
