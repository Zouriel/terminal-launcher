part of '../terminal_shell.dart';

/// The settings strip down the right edge: every section, in groups. It stays
/// beside an open panel, marks the section that is open ([selected]) and
/// switches to another with one tap.
class _EditCategories extends StatelessWidget {
  const _EditCategories({required this.onTap, this.selected});
  final ValueChanged<String> onTap;
  final String? selected;

  static const _groups = <List<({String name, UiIconData icon})>>[
    // How it looks.
    [
      (name: 'wallpaper', icon: HugeIcons.strokeRoundedImage01),
      (name: 'colours', icon: HugeIcons.strokeRoundedPaintBrush01),
      (name: 'text', icon: HugeIcons.strokeRoundedText),
      (name: 'clock', icon: HugeIcons.strokeRoundedAlarmClock),
    ],
    // How it works.
    [
      (name: 'keys', icon: HugeIcons.strokeRoundedKeyboard),
      (name: 'reels', icon: HugeIcons.strokeRoundedVideo01),
      (name: 'agent', icon: HugeIcons.strokeRoundedAiBrain01),
    ],
    // The phone.
    [
      (name: 'permissions', icon: HugeIcons.strokeRoundedSecurityCheck),
      (name: 'android', icon: HugeIcons.strokeRoundedAndroid),
    ],
  ];

  static const _ruleHeight = 17.0;

  @override
  Widget build(BuildContext context) {
    final count = _groups.fold(0, (n, g) => n + g.length);
    return LayoutBuilder(
      builder: (context, box) {
        // As roomy as the screen allows; a short one (landscape) scrolls.
        final room = box.maxHeight - _ruleHeight * (_groups.length - 1);
        final tile = (room / count).clamp(56.0, 76.0);
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final (i, group) in _groups.indexed) ...[
                  if (i > 0)
                    SizedBox(
                      height: _ruleHeight,
                      width: 40,
                      child: Center(
                        child: SizedBox(
                          height: 1,
                          width: 40,
                          child: ColoredBox(color: context.ui.border),
                        ),
                      ),
                    ),
                  for (final item in group)
                    SizedBox(
                      height: tile,
                      width: double.infinity,
                      child: _tile(context, item.name, item.icon),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _tile(BuildContext context, String name, UiIconData icon) {
    final t = context.ui;
    final on = name == selected;
    return UiInteractive(
      key: ValueKey('edit-tile-$name'),
      padTouchTarget: false,
      selected: on,
      semanticLabel: name,
      excludeChildSemantics: true,
      onTap: () => onTap(name),
      builder: (_, state) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: t.space1,
          children: [
            AnimatedContainer(
              duration: context.uiAnimate ? t.motionBase : Duration.zero,
              curve: t.easeStandard,
              width: 48,
              height: 28,
              decoration: BoxDecoration(
                color: t.primary.withValues(
                  alpha: on
                      ? .18
                      : state.pressed
                      ? .1
                      : 0,
                ),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Center(
                child: UiIcon(
                  icon,
                  size: 22,
                  color: on ? t.primary : t.textSecondary,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              // Long names shrink to fit instead of being cut off.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  name,
                  maxLines: 1,
                  style: context.uiText.code.copyWith(
                    fontSize: 10,
                    color: on ? t.text : t.textMuted,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Keeps an open panel's section while it slides away (the shell's own is
/// already gone by then).
class _SettingsPanelSlot extends StatelessWidget {
  const _SettingsPanelSlot({
    super.key,
    required this.category,
    required this.builder,
  });
  final SettingsCategory category;
  final Widget Function(BuildContext context, SettingsCategory category)
  builder;

  @override
  Widget build(BuildContext context) => builder(context, category);
}
