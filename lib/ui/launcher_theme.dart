import 'package:flutter/widgets.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/contracts.dart';
import 'launcher_palette.dart';

/// The launcher's look (accent, terminal font, see-through surfaces) from its
/// settings. Applied inside the shell and, through [LauncherTheme], around the
/// app's navigator so sheets and dialogs wear it too.
/// How far edit mode slides the page left: the tile column's width.
const editPageShift = 116.0;

/// The keyboard's key grey, see-through: panes, prompt and key caps.
const keyCapColour = Color(0xC72C2C2E);

/// Pop-up caps above a held key: opaque, a little lighter than the keys.
const popUpCapColour = Color(0xFF3A3A3D);

/// The calendar and clock: the same grey, more see-through.
const headerPaneColour = Color(0x802C2C2E);

/// The keyboard's near-black background, see-through: the strip that holds
/// the prompt and keys, so it runs on into the keyboard below.
const keyStripColour = Color(0xB8000000);

UiThemeData launcherTheme(Settings settings, {bool solid = false}) {
  final p = LauncherPalette.of(settings.theme);
  final base = UiThemeData(
    name: UiThemeName.cocoaDark,
    config: UiConfig(
      radius: true,
      glass: !solid,
      density: UiDensity.compact,
      fontFamily: _launcherFont(settings.font),
      // zouriel_ui names the family with its package prefix, and only
      // JetBrains Mono is bundled there: the app's own Space Mono, Plex,
      // Fira and VT323 come next, else they fell to the Arabic font.
      fontFamilyFallback: [_launcherFont(settings.font), 'IBM Plex Sans Arabic'],
    ),
  );
  final a = Color(settings.accent);
  final tokens = base.tokens.copyWith(
    // Home is see-through to the wallpaper; sheets and drawers are the theme's own.
    bg: solid ? p.bg : const Color(0x00000000),
    surface: p.surface,
    surfaceRaised: p.raised,
    border: p.border,
    borderStrong: p.strong,
    text: p.text,
    textSecondary: p.text2,
    textMuted: p.muted,
    shadow1: solid ? null : const <BoxShadow>[],
    shadow2: solid ? null : const <BoxShadow>[],
    primary: a,
    primaryHover: Color.lerp(a, const Color(0xffffffff), .15),
    primaryActive: Color.lerp(a, const Color(0xff000000), .15),
    accent: a,
    accentStrong: a,
    accentSubtle: a.withValues(alpha: .2),
    // Switches use their own tokens; give a checked switch the accent too.
    switchTrackChecked: a,
    primaryContrast: a.computeLuminance() > .42
        ? const Color(0xff101010)
        : const Color(0xffffffff),
    borderFocus: const Color(0x00000000),
    focusRing: const [],
  );
  return UiThemeData(
    name: UiThemeName.cocoaDark,
    tokens: tokens,
    config: base.config,
  );
}

String _launcherFont(String name) => switch (name) {
  'space' => 'Space Mono',
  'plex' => 'IBM Plex Mono',
  'fira' => 'Fira Code',
  'vt323' => 'VT323',
  _ => 'JetBrains Mono',
};

/// Puts [launcherTheme] around [child] (use it in `UiApp.builder`), following
/// setting changes. Dialog and sheet routes are built under the navigator, so
/// this is what gives them the launcher's accent and font.
class LauncherTheme extends StatelessWidget {
  const LauncherTheme({
    super.key,
    required this.shell,
    required this.child,
    this.solid = true,
  });
  final ShellApi shell;
  final Widget child;
  final bool solid;
  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: shell.changes,
    builder: (context, _) => UiTheme(
      data: launcherTheme(shell.settings, solid: solid),
      child: child,
    ),
  );
}
