# ASL SDK design

## Decision

## Status

The SDK extraction is complete. `asl_core` owns the runtime, `asl_flutter`
owns its Flutter API, and optional `asl_phone` owns the authenticated loopback
protocol and portable Android handlers. Hosts compose their command registry,
event sources, permissions, and manifest components explicitly.

ASL is the extracted Android-hosted Arch Linux/PRoot runtime in a three-package
repository beside the Flutter app. **ASL** means the reusable Android System Linux runtime,
not Terminal Launcher's shell scripts, phone command set, branding, or Flutter
home-screen features.

Layout: `packages/` is the `Zouriel/asl-sdk` git submodule inside the Flutter
app repository:

```
<repo root>/                   # existing Flutter application
  android/app/
  lib/
  packages/
  asl_core/                 # Android Gradle library, Kotlin, jniLibs, runtime tests
  asl_phone/                # Android Gradle library, optional localhost phone bridge
  asl_flutter/              # Flutter federated-style plugin; Android implementation uses asl_core
```

`asl_core` owns one rootfs per Android application (`Context.filesDir`), starts
proot from installed native libraries, installs a verified archive atomically,
and owns foreground keep-alive. `asl_phone` is optional and receives the
rootfs from `asl_core`; it exposes no Android permission declarations. The
host declares permissions and supplies handlers. `asl_flutter` intentionally
does not expose the phone bridge; Terminal Launcher keeps its general platform
bridge and depends on both plugins/libraries.

## Public API

### `asl_core` — Android library

Package: `com.zouriel.asl.core`. The configuration is created once per host process and
must be identical for every caller.

```kotlin
data class AslConfig(
    val hostPackageName: String,                // e.g. "com.zouriel.terminal_launcher"
    val rootfsDirName: String,                 // e.g. "arch"
    val installMarkerName: String,             // e.g. ".terminal-launcher-rootfs"
    val loginProgram: String,                  // e.g. "/usr/local/libexec/tl-login"
    val installCheckPaths: List<String>,       // paths required inside the rootfs
    val execProgram: String,                   // e.g. "/usr/local/libexec/tl-exec"
    val runtimeStateDir: String,               // e.g. "etc/terminal-launcher"
    val packageRepoUrl: String?,               // host/rootfs-specific repo, never inferred
    val keepAlivePrefsName: String,            // host SharedPreferences name
    val notification: KeepAliveNotificationConfig,
    val overlayAssetDirectory: String? = null, // e.g. "rootfs-overlay"; null = no overlay
    val userAgent: String = "ASL",
)

data class KeepAliveNotificationConfig(
    val channelId: String,
    val channelName: String,
    val channelDescription: String,
    val notificationId: Int,
    val title: (sessionCount: Int) -> String,
    val text: (keepAwake: Boolean) -> String,
    val wakeActionLabel: (keepAwake: Boolean) -> String,
    val specialUseSubtype: String,
    val smallIconResId: Int,
    val launchIntent: (Context) -> Intent,
)

data class AslCommand(
    val executable: String,
    val arguments: List<String>,
    val environment: Map<String, String>,
    val workingDirectory: String,
)

sealed interface InstallProgress {
    data object Downloading : InstallProgress
    data class DownloadPercent(val percent: Int) : InstallProgress
    data object Extracting : InstallProgress
    data class ExtractPercent(val percent: Int) : InstallProgress
    data object Preparing : InstallProgress
    data object Complete : InstallProgress
    data class Failed(val message: String) : InstallProgress
}

data class RootfsSource(val url: URL, val sha256: String)

class AslRuntime private constructor(context: Context, val config: AslConfig) {
    val rootfs: File
    fun isInstalled(): Boolean
    fun install(source: RootfsSource, progress: (InstallProgress) -> Unit = {}): Unit
    fun shellCommand(cwd: String? = null): AslCommand
    fun execCommand(argv: List<String>, cwd: String? = null): AslCommand?
    fun prepare(): Unit
    fun setActiveSessions(count: Int): Boolean
    fun close(): Unit // unregister network callbacks; does not kill host-owned processes

    companion object { fun create(context: Context, config: AslConfig): AslRuntime }
}
```

`install` downloads to `cacheDir`, verifies SHA-256, extracts to
`<rootfsDirName>-staging`, then replaces the rootfs only after successful
extraction. `prepare()` rewrites DNS, safe proc stand-ins, device metadata, and
the configured overlay. It must not create phone-specific content. The host is
responsible for shipping a rootfs whose login/exec programs match the config.

`asl_core` includes `RootfsExtractor` as an internal implementation detail and
ships these ABIs initially:

```
src/main/jniLibs/arm64-v8a/libproot.so
src/main/jniLibs/arm64-v8a/libproot-loader.so
src/main/jniLibs/arm64-v8a/libtalloc.so
src/main/jniLibs/arm64-v8a/libandroid-shmem.so
```

The current `ArchUserland.FAKE_PROC` policy becomes internal runtime policy,
parameterized only by `runtimeStateDir`; it is not part of the API.

### `asl_phone` — optional Android library

Package: `com.zouriel.asl.phone`. This package is independent of Flutter and starts a
token-authenticated loopback server only after its supplied runtime is prepared.
The SDK never requests or declares permissions. A host supplies handlers and
puts all required permissions/services/receivers in its own manifest.

```kotlin
interface PhoneCommandHandler {
    val names: Set<String>
    fun handle(args: List<String>): PhoneReply
}

interface PhoneBridgeActions {
    fun open(target: String): PhoneReply
    fun share(text: String?, path: String?): PhoneReply
    fun clipboardGet(): PhoneReply
    fun clipboardSet(text: String): PhoneReply
    fun battery(): PhoneReply
    fun vibrate(ms: Long): PhoneReply
    fun torch(on: Boolean): PhoneReply
    fun info(): PhoneReply
    fun wifi(args: List<String>): PhoneReply
    fun bluetooth(args: List<String>): PhoneReply
    fun events(kinds: List<String>, emit: (String) -> Unit): Closeable
}

data class PhoneBridgeConfig(
    val stateDir: String,             // normally AslConfig.runtimeStateDir
    val bridgeFileName: String = "bridge",
    val maxWorkers: Int = 24,
)

class PhoneCommandRegistry(groups: List<PhoneCommandHandler>) {
    fun dispatch(args: List<String>): PhoneReply?
}

class PhoneBridgeServer(
    rootfs: File,
    actions: PhoneBridgeActions,
    registry: PhoneCommandRegistry,
    config: PhoneBridgeConfig,
) : Closeable {
    fun start(): Int
    override fun close()
}
```

The default command grammar (`open`, `share`, `clip`, `battery`, `vibrate`,
`torch`, `info`, `wifi`, `bt`, `events`, JSON framing and safe rootfs path
mapping) stays in `asl_phone`. Handler groups are optional artifacts in the
same package (for example `BleCommands`, `CaptureCommands`, `SpeechCommands`)
that the app explicitly registers. `PhoneReply`, `PhoneError`, event hub, and
text/JSON helpers move with it.

### `asl_flutter` — Flutter plugin

Package name: `asl_flutter`; Android plugin package: `com.zouriel.asl.flutter`.
It has one channel, `com.zouriel.asl/runtime`, and emits typed install events. It owns
only the ASL endpoints, never Terminal Launcher's broader platform channel.

```dart
// Android host configuration is registered natively before Flutter starts,
// because notification resources, launch Intent, and callbacks cannot cross a
// channel. Dart's configure only verifies that registration.
class AslConfig {
  const AslConfig({
    required this.hostPackageName,
    required this.rootfsDirName,
    required this.installMarkerName,
    required this.loginProgram,
    required this.execProgram,
    required this.runtimeStateDir,
    required this.packageRepoUrl,
  });
  final String hostPackageName;
  final String rootfsDirName;
  final String installMarkerName;
  final String loginProgram;
  final String execProgram;
  final String runtimeStateDir;
  final Uri? packageRepoUrl;
}

class AslCommand {
  const AslCommand({required this.executable, required this.arguments,
    required this.environment, required this.workingDirectory});
  final String executable;
  final List<String> arguments;
  final Map<String, String> environment;
  final String workingDirectory;
}

sealed class AslInstallProgress { const AslInstallProgress(); }
class AslDownloadProgress extends AslInstallProgress { const AslDownloadProgress(this.percent); final int? percent; }
class AslExtractProgress extends AslInstallProgress { const AslExtractProgress(this.percent); final int? percent; }
class AslPreparing extends AslInstallProgress { const AslPreparing(); }
class AslInstalled extends AslInstallProgress { const AslInstalled(); }
class AslInstallFailed extends AslInstallProgress { const AslInstallFailed(this.message); final String message; }

abstract class AslRuntime {
  factory AslRuntime() = MethodChannelAslRuntime;
  Future<bool> isInstalled();
  Future<void> install({required Uri url, required String sha256});
  Stream<AslInstallProgress> get installProgress;
  Future<AslCommand?> shellCommand({String? cwd});
  Future<AslCommand?> execCommand(List<String> argv, {String? cwd});
  Future<void> setActiveSessions(int count);
  Future<String?> prepare();
}
```

The Flutter PTY remains a Dart concern. `asl_flutter` returns `AslCommand`; a
host passes it to `flutter_pty`, which avoids exposing a native process handle
or making the plugin responsible for terminal rendering. The host registers
`AslConfig` natively from `Application.onCreate` before Flutter starts;
`configure` only verifies that registration. Plugin work runs on a serial
background executor and all method replies and event-sink calls are posted to
the Android main thread.

## Migration record

This section records the completed extraction plan. “Current” and “Destination” describe the source layout at the time of the move; they are not a current file inventory.

At the start of the extraction, Kotlin lived under `android/app/src/main/kotlin/com/zouriel/terminal_launcher/`. The destination packages below are the resulting package layout.

| Current file | Destination | Notes |
| --- | --- | --- |
| `ArchUserland.kt` | `packages/asl_core/src/main/kotlin/com/zouriel/asl/core/AslRuntime.kt` | Rename/object split; config replaces `arch`, marker, `tl-login`, `tl-exec`, and state dir literals. |
| `RootfsExtractor.kt` | `packages/asl_core/src/main/kotlin/com/zouriel/asl/core/RootfsExtractor.kt` | Internal, preserving archive/link safety tests. |
| `TerminalKeepAliveService.kt` | `packages/asl_core/src/main/kotlin/com/zouriel/asl/core/AslKeepAliveService.kt` | Config supplies icon, launch intent, text, IDs/actions; no `MainActivity` or `R` dependency. |
| `PhoneBridgeServer.kt` | `packages/asl_phone/src/main/kotlin/com/zouriel/asl/phone/PhoneBridgeServer.kt` | Receive registry separately instead of a monolithic `PhoneActions.command`. |
| `PhoneCommandRegistry.kt` | `packages/asl_phone/src/main/kotlin/com/zouriel/asl/phone/PhoneCommandRegistry.kt` | Rename group interface to public handler API. |
| `PhoneReply.kt` | `packages/asl_phone/src/main/kotlin/com/zouriel/asl/phone/PhoneReply.kt` | Public protocol/error/JSON types. |
| `PhoneEvents.kt` | `packages/asl_phone/src/main/kotlin/com/zouriel/asl/phone/PhoneEvents.kt` | Generic event protocol/hub; host wires sources. |
| `AndroidPhoneActions.kt` | `packages/asl_phone/src/main/kotlin/com/zouriel/asl/phone/android/AndroidPhoneActions.kt` | Optional Android default actions; host supplies activity/authority configuration where needed. |
| `PhoneBle.kt`, `PhoneCapture.kt`, `PhoneComms.kt`, `PhoneDevice.kt`, `PhoneNotifications.kt`, `PhoneRadios.kt`, `PhoneScreen.kt`, `PhoneSensors.kt`, `PhoneSpeech.kt`, `PhoneSystem.kt` | `packages/asl_phone/src/main/kotlin/com/zouriel/asl/phone/handlers/` | Pluggable command handlers; no manifest permissions in the AAR. |
| `AgyAudio.kt` | stays in app | Agy-specific microphone protocol, not generic phone bridge. |
| `PhoneSmsReceiver.kt` | stays in app | Requires host SMS receiver declaration; forwards into registered phone event hub. |
| `MediaNotificationListenerService.kt` | stays in app | Host opt-in notification-listener component; forwards media data/events. |
| `PhoneNotifyButtonReceiver` (in `PhoneNotifications.kt`) | stays in app | Receiver must be declared by host; package provides a dispatch helper only. |
| `LauncherPrefs.kt` | stays in app | Launcher settings/preferences, not ASL. |
| `PlatformBridge.kt` | stays in app, reduced | Retains launcher platform services and delegates the ASL slice to `asl_flutter`/`AslRuntime`; see below. |
| `MainActivity.kt` | stays in app | Flutter engine/activity lifetime is app policy. |
| `LearnedScreens.kt`, `ScreenLearner.kt`, `SnapchatDetector.kt`, `SnapchatAccessibilityService.kt`, `TeachTiles.kt` | stays in app | Snapchat/teach-mode launcher features. |

Relevant Dart moves:

| Current file | Destination | Notes |
| --- | --- | --- |
| `lib/ui/terminal_pty.dart` | `packages/asl_flutter/lib/src/terminal_pty.dart` | Move `TerminalPty`, spec/command adapter, native `flutter_pty` factory, and byte helper; app imports package. |
| `lib/services/android_platform.dart` | stays in app, reduced | Delete only ASL channel calls; delegate/compose `AslRuntime`. Keep app, contacts, permissions, media, wallpaper, Snapchat endpoints. |
| `lib/core/contracts.dart` | stays in app | App platform contracts use `AslCommand` directly; no migration typedef remains. |
| `lib/core/terminal_tools.dart` | moves to `packages/asl_flutter/lib/` | `prepareTerminalTools` is runtime preparation, not generic terminal tooling. |
| `lib/core/agent_platform.dart` | stays in app | Change `userlandExec` implementation/type to `AslRuntime.execCommand`; speech/audio stay app-specific. |
| `lib/ui/terminal_shell.dart`, `lib/agent/agent_runner.dart`, `lib/agent/agy_live.dart`, `lib/ui/home_agent.dart`, `lib/engine/shell.dart` | stays in app | Consume `AslRuntime`/`AslCommand`; terminal UI, agent behavior, and shell engine remain launcher features. |
| ASL-focused tests: `ArchUserlandTest.kt`, `RootfsExtractorTest.kt`, `PhoneBridgeServerTest.kt`, and `terminal_pty_test.dart` | corresponding package tests | Keep application integration tests in app. |

### `PlatformBridge.kt` split

The file is 1,993 lines and should not move wholesale. Move these method-channel
methods and their helpers out of its `when` block:

| Current channel method/section | Destination |
| --- | --- |
| `setTerminalSessions` (lines 565–585) | `AslRuntime.setActiveSessions` / `AslKeepAliveService`; notification permission request remains a host policy callback. |
| `bootstrapInstalled` (641) | `AslRuntime.isInstalled`. |
| `installBootstrap` (642–646), `downloadBootstrap`, `verifySha256` (772–820, 938–991) | `AslRuntime.install`. |
| `prepareTerminalTools` (647, 993–1017) | `AslRuntime.prepare`; legacy Termux cleanup becomes an app migration hook, not core. |
| `archShell` (648–651, 922–936) | `AslRuntime.shellCommand`. |
| `archExec` (652–657, 903–920) | `AslRuntime.execCommand`. |
| `watchNetworkForDns`, `dnsServers`, `overlayAssets`, `prepareArch` (823–901) | core DNS/prepare logic; overlay asset choice supplied by `AslConfig`; `PhoneBridgeServer` startup moves to app composition using `asl_phone`. |

All other methods stay in `PlatformBridge` initially: app launch/icons, contacts/calls,
permissions, intents/files/wallpaper/storage, system status, speech/agy audio,
Snapchat/Instagram/teach mode, music, and their observers/events. In the final
state those ASL methods are removed from this channel in favor of the plugin's
separate channel.

## Existing app-specific coupling (grep audit)

This is the actionable subset of `rg -n -i 'terminal_launcher|terminal-launcher|tl-|com\\.zouriel'`; package declarations and test imports are omitted, but test fixtures retain equivalent coupling and must move/update with the code.

| Location | Coupling | Resolution |
| --- | --- | --- |
| `android/app/build.gradle.kts:3,5,15,32` | signing path, namespace/application ID `com.zouriel.terminal_launcher` | Stay app. |
| `android/app/src/main/kotlin/com/zouriel/terminal_launcher/ArchUserland.kt:14,17,22,55,77,151,155` | marker, `arch`, `tl-login`, and `/etc/terminal-launcher` | Replace by `AslConfig`. |
| `android/app/src/main/kotlin/com/zouriel/terminal_launcher/PlatformBridge.kt:900,911,1952,1965-1967` | `tl-exec`, launcher preferences, three `terminal_launcher/*` channels | `tl-exec` config; prefs/channels stay app; ASL gets its own channel. |
| `android/app/src/main/kotlin/com/zouriel/terminal_launcher/TerminalKeepAliveService.kt:25-26,77` | package-qualified actions and `TerminalLauncher:terminals` wakelock | Derive action prefix/tag from core config. |
| `android/app/src/main/kotlin/com/zouriel/terminal_launcher/PhoneBridgeServer.kt:64` | `/etc/terminal-launcher/bridge` | `PhoneBridgeConfig.stateDir`. |
| `android/app/src/main/kotlin/com/zouriel/terminal_launcher/LauncherPrefs.kt:7` | `terminal_launcher_prefs` | Stay app. |
| `android/app/src/main/kotlin/com/zouriel/terminal_launcher/PhoneNotifications.kt:89` | `tl-notify` URI | Host-configurable scheme or leave in Terminal Launcher handler. |
| `android/app/src/main/kotlin/com/zouriel/terminal_launcher/SnapchatAccessibilityService.kt:679` | `.terminal-launcher/snapchat_rules.json` | Stay app. |
| `android/app/src/main/assets/rootfs-overlay/usr/local/libexec/tl-login:7,17,22,25` | `tl-*` script/log paths | Rootfs overlay stays app-owned; config names its entry programs. |
| `android/app/src/main/assets/rootfs-overlay/usr/local/libexec/tl-exec:8,13,16,23` | `tl-exec` and terminal-launcher content | Same. |
| `android/app/src/main/assets/rootfs-overlay/usr/local/bin/phone:51` | `/etc/terminal-launcher/bridge` | Build overlay from `PhoneBridgeConfig`, or retain host-specific script. |
| `android/app/src/main/assets/rootfs-overlay/etc/fish/conf.d/terminal-launcher.fish:63` | state path | Keep in Terminal Launcher overlay. |
| `android/app/src/main/assets/rootfs-overlay/usr/share/terminal-launcher/AGENTS.md:9` | product-branded agent prompt | Stay app. |
| `tool/rootfs/build.sh:20,24,30`; `tool/rootfs/inside.sh:49-50` | `tl-alarm-base`, `tl-login`, `/etc/terminal-launcher` | Move to app tool area or parameterize a future rootfs-builder tool; not `asl_core`. |
| `tool/apt_repo.py:1-7,78-79` | Terminal Launcher description/repository identity | Stay app or generalize separately; URL goes through `AslConfig`. |
| `lib/services/android_platform.dart:11,22-24` | launcher channel names | Stay app, then remove ASL RPCs. |
| `lib/engine/shell.dart:1103,1109`; `lib/ui/home_agent.dart:238,297,344,725` | launcher settings and `tl-agents`/overlay paths | Stay app. |
| `lib/agent/agy_live.dart:51`; `lib/core/agent_platform.dart:7` | `tl-exec` userland assumption | Replace only command acquisition with ASL SDK. |
| `BRIEF.md:48,53-56,72,74`; `pubspec.yaml:1` | package/application name and channel contract | Stay app documentation/package identity. |

## Gradle and Flutter wiring

1. Make `packages/asl_core` and `packages/asl_phone` Android library projects
   (`com.android.library`, Kotlin JVM 17, minSdk 26). Include them from the
   app's `android/settings.gradle.kts` using `include(":asl_core", ":asl_phone")`
   and `project(...).projectDir = file("../packages/...")`. The app declares
   `implementation(project(":asl_core"))` and `implementation(project(":asl_phone"))`.
   `asl_phone` uses `api(project(":asl_core"))` only if public signatures name
   runtime types; otherwise use `implementation`.
2. Move the four `.so` files into `asl_core/src/main/jniLibs/arm64-v8a/`. AAR
   JNI libraries are merged into the app APK; validate `lib/arm64-v8a/libproot.so`
   appears once in the final APK. Do not retain copies under `android/app`.
3. Keep `android { packaging { jniLibs { useLegacyPackaging = true } } }` in
   the **application** module because final APK packaging controls compression.
   Keep `android:extractNativeLibs` unset: Android installs/exposes these
   libraries through `applicationInfo.nativeLibraryDir`; `AslRuntime` executes
   `libproot.so` from there. If a future AGP/device policy needs an explicit
   value, set it only after testing this execution path, not in the AAR.
4. Move core dependencies (`commons-compress`, `xz`, `androidx.core`) to
   `asl_core`; move handler dependencies to `asl_phone`. The app loses them
   unless it independently needs them. Keep app-only WebKit/SwipeRefresh/etc.
5. Create `packages/asl_flutter/pubspec.yaml` with `flutter.plugin.platforms.android`
   pointing to `AslFlutterPlugin`; its Android Gradle module depends on
   `:asl_core`. In root `pubspec.yaml` add:
   ```yaml
   dependencies:
     asl_flutter:
       path: packages/asl_flutter
   ```
   The Android host still directly depends on `asl_phone` because it registers
   the bridge and its handlers; add it as an Android project dependency.
6. `asl_core` supplies an Android manifest fragment declaring only
   `AslKeepAliveService` and the foreground-service permissions it needs
   (`FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE`, `WAKE_LOCK`; the
   host may declare `POST_NOTIFICATIONS`). Use manifest placeholders for the
   service subtype only if static config cannot be selected at build time;
   service notification text is runtime config. The host manifest retains all
   phone, SMS, Bluetooth, camera, accessibility, notification-listener,
   launcher, receiver, provider, activity, and feature declarations. This
   follows Android manifest merging without silently broadening another app's
   permissions.

## Completed migration plan

These were the extraction steps. Each change was intended to end with `flutter analyze`, `flutter test`, and the relevant package tests.

1. Add this monorepo structure and empty Gradle/Flutter package manifests;
   wire dependencies without changing runtime calls.
2. Move `RootfsExtractor` and its JVM tests into `asl_core`; preserve package
   visibility through a temporary adapter in the app.
3. Extract config, `AslRuntime` rootfs checks, safe deletion, command creation,
   and DNS/overlay preparation. Keep `ArchUserland` as Terminal Launcher's
   active host configuration holder and runtime factory; migrate its tests.
4. Move JNI files and core dependencies into `asl_core`; build an APK and
   assert each proot library is present exactly once and shell tests still pass.
5. Move keep-alive service to core with host-provided notification config and
   host launch intent. Retain the app's current `setTerminalSessions` method
   as an adapter.
6. Add `asl_flutter` with a separate channel and typed progress stream. Port
   only `bootstrapInstalled`, install, shell/exec command, prepare, and active
   session calls; keep old channel methods forwarding temporarily.
7. Move `terminal_pty.dart` and its tests to `asl_flutter`; use `AslCommand`
   at app boundaries. Update terminal, agent, and bootstrap callers.
8. Delete the six ASL RPCs and their helpers from `PlatformBridge`; make
   `AndroidPlatform` compose `AslRuntime`. Run full Flutter tests and a device
   install/download/terminal/resume smoke test.
9. Extract `asl_phone` protocol/server/registry and unit tests, preserving the
   wire protocol and bridge-file permissions.
10. Move generic phone handlers into opt-in handler artifacts. Leave receivers,
    notification listener, Agy audio, and launcher services in the app; wire
    them to the registry/event hub explicitly.
11. Move/update only ASL/phone tests, clean old duplicates, document sample
    host manifests, and run a clean APK install plus `flutter analyze` and
    `flutter test` before removing adapters.

## Risks and guardrails

* **Proot licensing:** `libproot.so` is GPL-2.0. For distribution, confirm the
  exact upstream license/source and obligations with counsel. In
  particular, distributing/linking the native library in an AAR/APK may trigger
  corresponding-source/copyleft requirements; ship license notices and source
  or a written offer as required. Do not represent this as legal advice.
* **One rootfs per app:** app-private `filesDir` means no shared state between
  consumers. This is deliberate for ownership and sandboxing; rootfs archives,
  overlays, repo credentials, and migrations must be per host package.
* **Process/service lifetime:** a foreground service improves survival but does
  not guarantee it; Android can still kill the process. Session count must be
  updated on every tab/agent lifecycle transition, the service must stop at
  zero, and callers must tolerate lost PTYs/reconnect state.
* **Native library execution:** proot must run from `nativeLibraryDir`; copying
  it into rootfs/data storage will fail on modern Android execution policies.
  ABI availability and final APK packaging need CI/device checks.
* **Install safety and storage:** retain SHA-256 verification, staging swap,
  archive path/link validation, cleanup on failure, and explicit low-storage
  errors. Never delete a current rootfs before staging succeeds.
* **Config versus scripts:** config can name `tl-login`, marker, state dir and
  repo URL, but it cannot make Terminal Launcher's overlay generic. Each host
  must supply a rootfs/overlay whose scripts agree with its config.
* **Permissions and security:** phone bridge stays loopback, token protected,
  and rootfs-path constrained. The SDK must not add broad permissions through
  manifest merging; hosts make those user-visible choices and register only
  handlers they support.
