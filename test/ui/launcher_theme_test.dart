import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/launcher_palette.dart';
import 'package:terminal_launcher/ui/launcher_theme.dart';

void main() {
  test('the same look is the same theme object: widgets reading it are left alone', () {
    const s = Settings();
    final theme = launcherTheme(s);
    // Another setting changed: still the same look.
    expect(launcherTheme(s.copyWith(banner: 'OTHER')), same(theme));
    expect(launcherTheme(s, solid: true), isNot(same(theme)));
    expect(launcherTheme(s.copyWith(accent: 0xff7ce38b)), isNot(theme));
    expect(launcherTheme(s.copyWith(font: 'fira')), isNot(theme));
    expect(launcherTheme(s.copyWith(theme: 'midnight')), isNot(theme));
  });

  test('many accents tried in a row do not pile up or mix', () {
    const s = Settings();
    for (var i = 0; i < 40; i++) {
      final accent = 0xff000000 | (i * 4099);
      expect(
        launcherTheme(s.copyWith(accent: accent)).tokens.primary,
        Color(accent),
      );
    }
  });

  test('selected rows and hovers follow the accent and theme, not Cocoa Dark', () {
    const green = Color(0xff7ce38b);
    for (final name in ['cocoa', 'midnight', 'graphite']) {
      final p = LauncherPalette.of(name);
      final t = launcherTheme(
        const Settings().copyWith(theme: name, accent: green.toARGB32()),
        solid: true,
      ).tokens;
      expect(t.selected.withValues(alpha: 1), green);
      expect(t.surfaceHover, Color.lerp(p.raised, p.border, .2));
      expect(t.controlBorder, p.strong);
      expect(t.textDisabled, p.dim);
    }
  });
}
