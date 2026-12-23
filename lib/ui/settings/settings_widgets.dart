import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

/// The parts every settings panel is made of, so they all share one left edge,
/// one container and one row.

/// Related rows in one box: a small heading (with the group's own [action] at
/// its end), what the group is for ([note]), then the rows with a rule between
/// them.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.title,
    this.note,
    this.action,
    required this.children,
  });

  final String? title;
  final String? note;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Padding(
      padding: EdgeInsets.only(bottom: t.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null || action != null)
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title ?? '',
                        style: context.uiText.caption.copyWith(
                          color: t.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  ?action,
                ],
              ),
            ),
          if (note != null)
            Padding(
              padding: EdgeInsets.only(bottom: t.space2),
              child: Text(
                note!,
                style: context.uiText.caption.copyWith(
                  color: t.textMuted,
                  height: 1.4,
                ),
              ),
            ),
          if (children.isNotEmpty)
            DecoratedBox(
              decoration: BoxDecoration(
                color: t.surfaceRaised,
                borderRadius: BorderRadius.circular(t.radius),
              ),
              child: UiList(bordered: true, children: children),
            ),
        ],
      ),
    );
  }
}

/// One setting: its name, what it does ([hint], wrapping, never cut off), and
/// its control: a small one at the end ([trailing]), a wide one under the text
/// ([child]). A row that ends in a switch is a switch from edge to edge.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    this.title,
    this.hint,
    this.error,
    this.leading,
    this.trailing,
    this.child,
    this.onTap,
    this.selected = false,
  });

  final String? title;
  final String? hint;

  /// What is wrong with the value, in place of [hint].
  final String? error;
  final Widget? leading;
  final Widget? trailing;
  final Widget? child;
  final VoidCallback? onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final style = context.uiText.body.copyWith(
      fontSize: t.fontSizeSm,
      height: 1.35,
    );
    final end = trailing;
    final toggle = end is UiSwitch ? end : null;
    // A switch brings its own touch area: its track ends where the text does.
    final endPad = toggle != null && uiTouchPlatform(context) ? 2.0 : t.space3;
    final words = [
      if (title != null && title!.isNotEmpty)
        Text(title!, style: style.copyWith(fontWeight: FontWeight.w500)),
      if (error != null && error!.isNotEmpty)
        Text(error!, style: style.copyWith(color: t.danger))
      else if (hint != null && hint!.isNotEmpty)
        Text(hint!, style: style.copyWith(color: t.textMuted)),
    ];

    Widget row(UiStates s) => AnimatedContainer(
      duration: context.uiAnimate ? t.motionFast : Duration.zero,
      curve: t.easeStandard,
      constraints: const BoxConstraints(minHeight: uiMinTouchTarget),
      padding: EdgeInsets.only(left: t.space3, right: endPad),
      color: s.pressed || s.hovered
          ? t.surfaceHover
          : selected
          ? t.selected
          : t.surfaceHover.withValues(alpha: 0),
      child: DefaultTextStyle.merge(
        style: style,
        child: Row(
          spacing: t.space3,
          children: [
            ?leading,
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  top: words.isEmpty ? t.space1 : 10,
                  // Controls carry their own touch area below them.
                  bottom: child == null ? 10 : t.space1,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [...words, ?child],
                ),
              ),
            ),
            ?end,
          ],
        ),
      ),
    );

    if (onTap != null) {
      return UiInteractive(
        onTap: onTap,
        selected: selected ? true : null,
        pressScale: false,
        padTouchTarget: false,
        builder: (_, s) => row(s),
      );
    }
    if (toggle?.onChanged case final change?) {
      // The switch itself is what screen readers and the keyboard get.
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () => change(!toggle!.value),
        child: row(const UiStates()),
      );
    }
    return Semantics(
      selected: selected ? true : null,
      child: row(const UiStates()),
    );
  }
}

/// The end of a row that opens or starts something: "[edit]", "[on]".
class SettingsTag extends StatelessWidget {
  const SettingsTag(this.label, {super.key, this.active = true});
  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) => Text(
    '[$label]',
    style: context.uiText.code.copyWith(
      fontSize: context.ui.fontSizeSm,
      color: active ? context.ui.primary : context.ui.textMuted,
    ),
  );
}

/// A group heading's own button: "+ add".
class SettingsAction extends StatelessWidget {
  const SettingsAction({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.onPressed,
  });
  final String label;
  final String semanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return UiInteractive(
      enabled: onPressed != null,
      onTap: onPressed,
      semanticLabel: semanticLabel,
      excludeChildSemantics: true,
      padTouchTarget: false,
      builder: (_, s) => Container(
        constraints: const BoxConstraints(minHeight: 32, minWidth: 48),
        alignment: Alignment.centerRight,
        padding: EdgeInsets.only(left: t.space3),
        child: Text(
          label,
          style: context.uiText.caption.copyWith(
            color: s.disabled
                ? t.textDisabled
                : s.pressed
                ? t.primaryActive
                : t.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// One tab of [SettingsTabs].
typedef SettingsTab = ({String id, String label, UiIconData icon, int badge});

/// A panel's tabs, in the strip's own language (an icon over its name): equal
/// widths, always all in view, a line under the open one, [SettingsTab.badge]
/// as a count on its icon.
class SettingsTabs extends StatelessWidget {
  const SettingsTabs({
    super.key,
    required this.label,
    required this.tabs,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final List<SettingsTab> tabs;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.border)),
      ),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        role: SemanticsRole.tabBar,
        label: label,
        child: Row(
          children: [
            for (final tab in tabs)
              Expanded(
                child: UiInteractive(
                  key: ValueKey('settings-tab-${tab.id}'),
                  button: false,
                  selected: tab.id == value,
                  pressScale: false,
                  padTouchTarget: false,
                  onTap: () => onChanged(tab.id),
                  builder: (context, s) {
                    final on = tab.id == value;
                    return Semantics(
                      role: SemanticsRole.tab,
                      child: AnimatedContainer(
                        duration: context.uiAnimate
                            ? t.motionBase
                            : Duration.zero,
                        curve: t.easeStandard,
                        height: 54,
                        decoration: BoxDecoration(
                          color: s.pressed
                              ? t.surfaceHover
                              : t.surfaceHover.withValues(alpha: 0),
                          border: Border(
                            bottom: BorderSide(
                              width: 2,
                              color: on
                                  ? t.primary
                                  : t.primary.withValues(alpha: 0),
                            ),
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: t.space1,
                          children: [
                            _Badged(
                              count: tab.badge,
                              child: UiIcon(
                                tab.icon,
                                size: 18,
                                color: on ? t.primary : t.textMuted,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  tab.label,
                                  maxLines: 1,
                                  style: context.uiText.code.copyWith(
                                    fontSize: 10,
                                    height: 1.2,
                                    color: on ? t.text : t.textMuted,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Badged extends StatelessWidget {
  const _Badged({required this.count, required this.child});
  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) => count == 0
      ? child
      : Stack(
          clipBehavior: Clip.none,
          children: [
            child,
            Positioned(
              left: 12,
              top: -5,
              child: Container(
                key: const ValueKey('settings-tab-badge'),
                constraints: const BoxConstraints(minWidth: 15, minHeight: 15),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.ui.primary,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  count > 99 ? '99+' : '$count',
                  semanticsLabel: '$count new',
                  style: context.uiText.code.copyWith(
                    fontSize: 9,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    color: context.ui.primaryContrast,
                  ),
                ),
              ),
            ),
          ],
        );
}

/// One of a few: every option in view (they wrap instead of scrolling out of
/// sight), the chosen one in the accent. A radio group to screen readers.
class SettingsChoices<T> extends StatelessWidget {
  const SettingsChoices({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final T? value;
  final List<UiSegmentedOption<T>> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      role: SemanticsRole.radioGroup,
      label: label,
      child: Wrap(
        spacing: 6,
        children: [
          for (final o in options)
            UiInteractive(
              button: false,
              checked: o.value == value,
              padTouchTarget: false,
              onTap: () => onChanged(o.value),
              builder: (context, s) {
                final on = o.value == value;
                return Semantics(
                  inMutuallyExclusiveGroup: true,
                  // The chip is 30 tall in a 44 tall touch area.
                  child: SizedBox(
                    height: 44,
                    child: Center(
                      widthFactor: 1,
                      child: AnimatedContainer(
                        duration: context.uiAnimate
                            ? t.motionFast
                            : Duration.zero,
                        curve: t.easeStandard,
                        height: 30,
                        constraints: const BoxConstraints(minWidth: 40),
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        decoration: BoxDecoration(
                          color: on
                              ? t.primary.withValues(alpha: .16)
                              : s.pressed || s.hovered
                              ? t.surfaceHover
                              : t.surfaceSubtle,
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(
                            color: on || s.focused ? t.primary : t.border,
                          ),
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            o.label,
                            maxLines: 1,
                            style: context.uiText.body.copyWith(
                              fontSize: t.fontSizeSm,
                              height: 1.2,
                              fontWeight: FontWeight.w500,
                              color: on ? t.text : t.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

/// Preset colours in equal cells across the row, so they fit any phone.
class SettingsSwatches extends StatelessWidget {
  const SettingsSwatches({
    super.key,
    required this.colors,
    required this.value,
    required this.onChanged,
  });

  /// `#rrggbb`, as [UiColorPicker] has them.
  final List<String> colors;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Row(
      children: [
        for (final hex in colors)
          Expanded(
            child: UiInteractive(
              onTap: () => onChanged(hex),
              selected: hex == value,
              semanticLabel: hex,
              excludeChildSemantics: true,
              padTouchTarget: false,
              builder: (context, s) => SizedBox(
                height: uiMinTouchTarget,
                child: Center(
                  child: AnimatedContainer(
                    duration: context.uiAnimate ? t.motionFast : Duration.zero,
                    width: 32,
                    height: 32,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        width: 2,
                        color: hex == value
                            ? t.text
                            : t.text.withValues(alpha: s.focused ? .5 : 0),
                      ),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: uiHexToColor(hex),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
