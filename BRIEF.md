# Terminal Launcher: build brief for agents

Spec: `../Terminal Launcher Product and Technical Spec.md` (read sections relevant to your part; the spec wins).
Shared contract: `lib/core/contracts.dart`. Do NOT change it without saying so in your final report;
if you must add something, add (never rename/remove) and report it.

Toolchain: configure Flutter 3.47.7, Dart 3.13, JDK 21 and the Android SDK before working.
UI library: `zouriel_ui` v0.100.0 from git (already in pubspec). Local source to read:
the `zouriel_ui` package source (pub cache or its GitHub repository; read-only, never edit it).
Its README and `docs/CONVENTIONS.md` are the rules.

## Decisions on the spec's open questions (section 17)
- `sh` passthrough: NOT in v1.
- Facebook/TikTok: normal apps; `reels facebook|tiktok|youtube ...` prints `not supported: <app> runs as the normal app`.
- Snapchat: Spotlight only (not Discover).
- A single reel shared in Instagram DMs may play; moving to the next is blocked.
- Glitch: banner only. Arabic fallback font: IBM Plex Sans Arabic (bundled).
- Key bar stays visible when the keyboard is closed. Week start default Monday.
- Instagram view: a native Kotlin `InstagramActivity` with Android `WebView` (own task/recents entry),
  not webview_flutter. Rules JSON is passed to it from assets / override file.

## Ownership (parallel agents: touch ONLY your paths)

Five agents run at once. Before writing, check that no other agent's paths are involved. Only the
PLATFORM agent runs Gradle (`flutter build apk`). The others use `flutter analyze` and `flutter test`.

### Cross-agent interfaces (fixed)
- FILES agent writes `lib/engine/files/file_commands.dart`:
  ```dart
  class FileCommands {
    FileCommands({required String homeRoot, String? sdCardRoot, required PlatformServices platform});
    static const names = {'ls','cd','pwd','open','cat','mkdir','touch','cp','mv','rm','find'};
    String get promptDir;            // "~", "~/DCIM/Camera"
    String get realCwd;              // "/storage/emulated/0/DCIM/Camera"
    void resetToHome();
    Future<CommandResult> run(String name, List<String> args); // args already tokenised, quotes removed
    /// Names in cwd (or in the dir part of [partial]) completing [partial]; dirs end with "/".
    List<String> complete(String partial, {bool dirsOnly = false});
    PaneSpec filesPane();            // pane for cwd, ".." row first unless at home
  }
  ```
  It checks `platform.hasPermission(LauncherPermission.files)` first and returns
  `<cmd>: needs all files access permission. run: permissions` if missing.
  The ENGINE agent calls this class from `Shell` and must not implement file commands itself
  (until the class exists, code against this signature; it will be there when you run tests,
  or stub nothing — just import it).
- PLATFORM agent starts the Instagram activity with an explicit intent to
  `com.zouriel.terminal_launcher.InstagramActivity`, extras `reelsBlocked: Boolean`,
  `rulesJson: String` (override file content if present, else the bundled
  `assets/rules/instagram_rules.json` content, read on the Dart side via rootBundle and passed through the
  channel), and action `"logout"` for `instagramLogout()`. The PLATFORM agent declares the activity in the
  manifest (own `taskAffinity`, `documentLaunchMode="intoExisting"`, hardware accelerated); the
  INSTAGRAM agent writes `android/app/src/main/kotlin/com/zouriel/terminal_launcher/instagram/**`
  (activity class `com.zouriel.terminal_launcher.InstagramActivity` may live in that folder with that package
  declaration changed accordingly — then the manifest uses `.instagram.InstagramActivity`; INSTAGRAM agent: use
  package `com.zouriel.terminal_launcher.instagram`, class `InstagramActivity`) and `assets/rules/instagram_rules.json`.
  Android dependencies it needs (e.g. androidx.swiperefreshlayout) it lists in its report; the PLATFORM agent
  adds `implementation("androidx.swiperefreshlayout:swiperefreshlayout:1.1.0")` and
  `implementation("androidx.webkit:webkit:1.12.1")` up front.
- PLATFORM agent also writes `assets/rules/snapchat_rules.json` and the accessibility service.

- ENGINE (codex): `lib/engine/**` except `lib/engine/files/**`, `test/engine/**` except `test/engine/files/**`. Pure Dart, no `package:flutter` imports.
  Implements `ShellApi` as `Shell` in `lib/engine/shell.dart`, constructor
  `Shell({required PlatformServices platform, required FileStore store})` where `FileStore` is a small
  interface you define in lib/engine for reading/writing the settings and history JSON (so tests use memory).
  Implements every command in spec sections 5, 8 (by delegating to FileCommands), 9, 10/11 (`reels`, `instagram logout|reload-rules`,
  `snapchat reload-rules`), 13 (`permissions`), 14 (`export settings`, `import settings`), the completion
  and Arabic matching rules of sections 6 and 9, file safety rules of section 8.
  Accent contrast check (4.5:1 against black dimmed by `dim`%-ish: assume worst case dark bg #000 mixed
  per dim; simplest acceptable: contrast vs pure black must be >= 4.5) -> `accent: too dark to read`.
- FILES (codex): `lib/engine/files/**`, `test/engine/files/**` (tests use a temp dir and a fake PlatformServices).
- INSTAGRAM (agy): `android/app/src/main/kotlin/com/zouriel/terminal_launcher/instagram/**`, `assets/rules/instagram_rules.json`.
- PLATFORM (agy): `android/**` except the instagram folder, `lib/services/**`, `assets/rules/snapchat_rules.json`. Kotlin module + `AndroidPlatform implements
  PlatformServices` over MethodChannel `terminal_launcher/platform` and EventChannel `terminal_launcher/events`.
- UI (codex): `lib/ui/**`, `lib/main.dart`, `test/ui/**`, `assets/fonts/**`, pubspec fonts/assets.

## Hard rules
- No `material.dart`/`cupertino.dart` imports anywhere. `UiApp` root, `context.ui` tokens, `context.uiText`,
  every tappable thing a `UiInteractive`. Icons via `UiIcon` + HugeIcons (no text glyphs as icons).
- A failing command prints an error line; nothing throws to the UI.
- Never `pkill -f`. Never print secrets. Don't touch other projects.
- Run `flutter analyze` and `flutter test` for your area before finishing; zero analyzer errors.
- Tests must be able to fail: for key guards (rm -r confirmation, cp overwrite, self-copy, Arabic alef
  matching) plant the fault once and confirm the test goes red, then restore by a plain write.
- Finish with a short report: what's done, what's not, any contract additions.

### UI agent notes
- Build against `ShellApi`. Until the engine exists, write `test/ui/fake_shell.dart` and use it in widget tests.
  `lib/main.dart` wires `Shell(platform: AndroidPlatform(), store: ...)` — the class names above are fixed;
  if they don't exist yet when you finish, leave main.dart compiling against them anyway and say so.
  `FileStore` (engine) is `abstract class FileStore { Future<String?> read(String name); Future<void> write(String name, String data); }`
  and the engine provides `DiskFileStore(String dir)` in `lib/engine/file_store.dart`.
- Transparent window over the system wallpaper: MainActivity uses a transparent Flutter background (PLATFORM
  agent does that), so the root must paint nothing opaque in `bg system`; it paints the dim tint, black, or the
  picked image per settings.
- Fonts: download OFL fonts into `assets/fonts/` (Space Mono, IBM Plex Mono, Fira Code, VT323, IBM Plex Sans
  Arabic) from the google/fonts GitHub repo (raw.githubusercontent.com) and register them in pubspec.
- Glitch must stop when the app is not resumed (AppLifecycleListener) and when animations are disabled.
- Widget tests + goldens for pane, banner, key bar, log (use `flutter test --update-goldens` once, then check them by looking at the png).

## Late addition (owner, 2026-11-26)
- `run <app>` is an alias of `start <app>`: same behaviour, same completion (apps), listed in `help`.
- Look (owner, 2026-11-27): Apple-style liquid glass. Header panes, list pane, suggestions row, prompt and key
  bar are `UiCard(glassStrength: liquid)` from zouriel_ui >= v0.108.0 (overrides spec 4 "outlined, not filled").
  For glass to refract the wallpaper, `bg system` paints the system wallpaper inside Flutter (fetched via
  WallpaperManager when permitted), falling back to Android window background blur.
