part of '../terminal_shell.dart';

class _EditCategories extends StatelessWidget {
  const _EditCategories({required this.onTap});
  final ValueChanged<String> onTap;

  static const _items = <({String name, UiIconData icon})>[
    (name: 'wallpaper', icon: HugeIcons.strokeRoundedImage01),
    (name: 'lockscreen', icon: HugeIcons.strokeRoundedLock),
    (name: 'colours', icon: HugeIcons.strokeRoundedPaintBrush01),
    (name: 'text', icon: HugeIcons.strokeRoundedText),
    (name: 'clock', icon: HugeIcons.strokeRoundedAlarmClock),
    (name: 'keys', icon: HugeIcons.strokeRoundedKeyboard),
    (name: 'reels', icon: HugeIcons.strokeRoundedVideo01),
    (name: 'permissions', icon: HugeIcons.strokeRoundedSecurityCheck),
    (name: 'agent', icon: HugeIcons.strokeRoundedAiBrain01),
    (name: 'android', icon: HugeIcons.strokeRoundedAndroid),
  ];

  @override
  Widget build(BuildContext context) {
    // One column down the right edge, the ten settings evenly spaced.
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        for (final item in _items)
          // Just the icon and name: no box behind them. A press dims them.
          UiInteractive(
            key: ValueKey('edit-tile-${item.name}'),
            padTouchTarget: false,
            semanticLabel: item.name,
            onTap: () => onTap(item.name),
            builder: (_, state) => AnimatedOpacity(
              opacity: state.pressed ? .55 : 1,
              duration: context.uiAnimate
                  ? context.ui.motionFast
                  : Duration.zero,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    UiIcon(item.icon, size: 22, color: context.ui.primary),
                    const SizedBox(height: 6),
                    // Long names shrink to fit instead of being cut off.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        item.name,
                        maxLines: 1,
                        style: context.uiText.code.copyWith(
                          fontSize: 10,
                          color: context.ui.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
