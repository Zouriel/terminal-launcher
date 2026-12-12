import 'package:flutter/widgets.dart';

/// The launcher's colours for one theme, as the Figma "theme" collection names
/// them (Cocoa Dark is the zouriel_ui `cocoaDark` theme; Midnight and Graphite
/// are the design's other two chips).
@immutable
class LauncherPalette {
  const LauncherPalette({
    required this.name,
    required this.bg,
    required this.surface,
    required this.raised,
    required this.border,
    required this.strong,
    required this.text,
    required this.text2,
    required this.muted,
    required this.dim,
  });

  final String name;
  final Color bg;
  final Color surface;
  final Color raised;
  final Color border;
  final Color strong;
  final Color text;
  final Color text2;
  final Color muted;
  final Color dim;

  /// Over the wallpaper: bg at 45%.
  Color get bgDim => bg.withValues(alpha: .45);

  /// Round header buttons: surface at 72%.
  Color get glass => surface.withValues(alpha: .72);

  /// Settings drawers: surface at 60%.
  Color get sheetGlass => surface.withValues(alpha: .60);

  static const cocoa = LauncherPalette(
    name: 'cocoa',
    bg: Color(0xff1f1612),
    surface: Color(0xff271c17),
    raised: Color(0xff2f231d),
    border: Color(0xff493e37),
    strong: Color(0xff857a70),
    text: Color(0xffeee4d6),
    text2: Color(0xffe0d4c5),
    muted: Color(0xffbfae9e),
    dim: Color(0xff726860),
  );

  static const midnight = LauncherPalette(
    name: 'midnight',
    bg: Color(0xff101218),
    surface: Color(0xff14171d),
    raised: Color(0xff1b1f27),
    border: Color(0xff2e3442),
    strong: Color(0xff6c7792),
    text: Color(0xffc9d6ff),
    text2: Color(0xffb4c2ea),
    muted: Color(0xff8d99bc),
    dim: Color(0xff5a6380),
  );

  static const graphite = LauncherPalette(
    name: 'graphite',
    bg: Color(0xff121212),
    surface: Color(0xff1c1c1e),
    raised: Color(0xff2c2c2e),
    border: Color(0xff3a3a3c),
    strong: Color(0xff8e8e93),
    text: Color(0xfff2f2f7),
    text2: Color(0xffdcdce2),
    muted: Color(0xffaeaeb2),
    dim: Color(0xff6c6c70),
  );

  static LauncherPalette of(String name) => switch (name) {
    'midnight' => midnight,
    'graphite' => graphite,
    _ => cocoa,
  };
}

/// Three-strand aurora palette for one voice phase.
@immutable
class VoiceWavePalette {
  const VoiceWavePalette(this.primary, this.secondary, this.tertiary);

  final Color primary;
  final Color secondary;
  final Color tertiary;

  static VoiceWavePalette lerp(VoiceWavePalette a, VoiceWavePalette b, double t) => VoiceWavePalette(
    Color.lerp(a.primary, b.primary, t)!,
    Color.lerp(a.secondary, b.secondary, t)!,
    Color.lerp(a.tertiary, b.tertiary, t)!,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VoiceWavePalette &&
          primary == other.primary &&
          secondary == other.secondary &&
          tertiary == other.tertiary;

  @override
  int get hashCode => Object.hash(primary, secondary, tertiary);
}

/// Voice-mode colours (the design's "Iris aurora" states).
abstract final class VoiceColours {
  static const connecting = Color(0xff9fb4ff);
  static const connectingSecondary = Color(0xffe2e8ff);
  static const connectingTertiary = Color(0xff7d8cff);

  static const listening = Color(0xff36d6ff);
  static const listeningSecondary = Color(0xff3ef0c8);
  static const listeningTertiary = Color(0xff5b7cff);
  static const listeningTeal = Color(0xff2ee6b0);

  /// The user is speaking.
  static const hearing = listeningTeal;
  static const hearingSecondary = Color(0xff6bffd4);
  static const hearingTertiary = listening;

  static const thinking = Color(0xff7c9cff);
  static const thinkingSecondary = Color(0xffb48cff);
  static const thinkingTertiary = Color(0xff4fd1ff);

  static const speaking = Color(0xffa86bff);
  static const speakingPink = Color(0xffff6bd5);
  static const speakingTertiary = Color(0xff6b8cff);

  static const working = Color(0xffffb547);
  static const workingSecondary = Color(0xffff7a45);
  static const workingTertiary = Color(0xffffd36b);
  static const workingComet = Color(0xfffff2d6);

  static const muted = Color(0xff726860);
  static const mutedLine = Color(0xffbfae9e);
  static const end = Color(0xffff8e8e);

  static const connectingPalette = VoiceWavePalette(connecting, connectingSecondary, connectingTertiary);
  static const listeningPalette = VoiceWavePalette(listening, listeningSecondary, listeningTertiary);
  static const hearingPalette = VoiceWavePalette(hearing, hearingSecondary, hearingTertiary);
  static const thinkingPalette = VoiceWavePalette(thinking, thinkingSecondary, thinkingTertiary);
  static const speakingPalette = VoiceWavePalette(speaking, speakingPink, speakingTertiary);
  static const workingPalette = VoiceWavePalette(working, workingSecondary, workingTertiary);
  static const mutedPalette = VoiceWavePalette(mutedLine, mutedLine, mutedLine);
}

/// Agent status colours from the blob states board.
abstract final class StatusColours {
  static const thinking = Color(0xffb58cff);
  static const reading = Color(0xff7fb7ff);
  static const editing = Color(0xffe8b04a);
  static const needsYou = Color(0xffe8b04a);
  static const done = Color(0xff8acb98);
  static const failed = Color(0xffff8e8e);
}
