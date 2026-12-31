// Shared contracts between the command engine (lib/engine), the platform
// services (lib/services) and the shell UI (lib/ui). Pure Dart: no Flutter
// imports, so the engine stays testable with `dart test`-style unit tests.
//
// Change this file only by agreement: every layer depends on it.

import 'dart:async';
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';

import '../agent/api/api_profile.dart' show ApiProfile, apiProfileProviders;
import '../agent/named_task.dart' show NamedTaskSummary;
import '../agent/scheduled_task.dart' show ScheduledTask;
import 'home_notices.dart' show HomeNotices;
export '../agent/api/api_profile.dart' show ApiProfile, apiProfileProviders;
export '../agent/named_task.dart' show NamedTaskSummary;
export '../agent/scheduled_task.dart' show ScheduledTask, ScheduleRepeat;

// ---------------------------------------------------------------- platform data

class AppInfo {
  const AppInfo({required this.label, required this.package, this.activity});
  final String label;
  final String package;
  final String? activity;
}

class PhoneNumber {
  const PhoneNumber({
    required this.number,
    this.label = '',
    this.isDefault = false,
  });
  final String number;
  final String label; // "mobile", "work", ... as Android reports it
  final bool isDefault;
}

class Contact {
  const Contact({required this.id, required this.name, required this.numbers});
  final String id;
  final String name;
  final List<PhoneNumber> numbers;
}

enum CallType { outgoing, incoming, missed }

class CallEntry {
  const CallEntry({
    required this.number,
    required this.type,
    required this.time,
    required this.duration,
    this.name,
  });
  final String number;
  final String? name; // resolved from contacts by Android, null if unknown
  final CallType type;
  final DateTime time;
  final Duration duration;
}

/// Permissions as named by the `permissions` command (spec section 13).
/// One reading for the status bar. [cpu] is null when the phone hides it.
class SystemUsage {
  const SystemUsage({
    required this.ramUsed,
    required this.ramTotal,
    required this.storageUsed,
    required this.storageTotal,
    this.cpu,
  });
  final int ramUsed, ramTotal, storageUsed, storageTotal;

  /// 0-100.
  final double? cpu;

  static SystemUsage? fromMap(Map<Object?, Object?>? m) {
    if (m == null) return null;
    int i(String k) => (m[k] as num?)?.toInt() ?? 0;
    return SystemUsage(
      ramUsed: i('ramUsed'),
      ramTotal: i('ramTotal'),
      storageUsed: i('storageUsed'),
      storageTotal: i('storageTotal'),
      cpu: (m['cpu'] as num?)?.toDouble(),
    );
  }
}

/// What a lock attempt did. [off]: the accessibility service is switched off;
/// [stopped]: switched on but Android isn't running it; [old]: Android < 9.
enum LockResult { locked, off, stopped, failed, old }

enum LauncherPermission {
  home,
  phone,
  contacts,
  callLog,
  files,
  accessibility,
  overlay,
  battery,
  music,
  wifi,
  bluetooth,
  sms,
  location,
  mic,
  camera,
  gallery,
  dnd,
  settings,
  calendar,
  usage,
}

/// A snapshot of the media session the launcher should show. Position updates
/// are event-driven; [positionUpdateTime] is wall-clock milliseconds derived
/// from Android's monotonic elapsed realtime so Dart can extrapolate locally.
class MusicState {
  const MusicState({
    required this.package,
    required this.appLabel,
    required this.title,
    required this.artist,
    required this.durationMs,
    required this.positionMs,
    required this.positionUpdateTime,
    required this.speed,
    required this.playing,
    required this.canSeek,
    required this.canNext,
    required this.canPrev,
    this.artwork,
  });

  final String package;
  final String appLabel;
  final String title;
  final String artist;
  final int durationMs;
  final int positionMs;
  final int positionUpdateTime;
  final double speed;
  final bool playing;
  final bool canSeek;
  final bool canNext;
  final bool canPrev;

  /// PNG artwork supplied by the media session, when available.
  final Uint8List? artwork;

  factory MusicState.fromMap(Map<Object?, Object?> map) => MusicState(
    package: map['package'] is String ? map['package'] as String : '',
    appLabel: map['appLabel'] is String ? map['appLabel'] as String : '',
    title: map['title'] is String ? map['title'] as String : '',
    artist: map['artist'] is String ? map['artist'] as String : '',
    durationMs: _intValue(map['durationMs']),
    positionMs: _intValue(map['positionMs']),
    positionUpdateTime: _intValue(map['positionUpdateTime']),
    speed: map['speed'] is num ? (map['speed'] as num).toDouble() : 1,
    playing: map['playing'] == true,
    canSeek: map['canSeek'] == true,
    canNext: map['canNext'] == true,
    canPrev: map['canPrev'] == true,
    artwork: map['artwork'] is Uint8List
        ? map['artwork'] as Uint8List
        : map['artwork'] is List<int>
        ? Uint8List.fromList(map['artwork'] as List<int>)
        : null,
  );

  static int _intValue(Object? value) => value is num ? value.toInt() : 0;
}

// ---------------------------------------------------------------- services

/// Everything the engine needs from Android. Implemented over a method channel
/// in lib/services/android_platform.dart and by fakes in tests.
abstract class PlatformServices {
  Future<List<AppInfo>> listApps();
  Future<Uint8List?> appIcon(String package, int sizePx); // PNG bytes
  Future<bool> launchApp(String package);

  /// Opens Android's uninstall confirmation for [package] (the user confirms
  /// or cancels there). False when it could not be opened. Never called for
  /// the launcher itself.
  Future<bool> uninstallApp(String package) async => false;

  /// Opens the phone's default app for a role: camera, assistant, clock,
  /// calendar, or workbook (the app with every agent session).
  Future<bool> openDefaultApp(String role);

  /// The package of the default app for [role] (for its icon), or null when
  /// there is no single one.
  Future<String?> defaultAppFor(String role);

  Future<List<Contact>> listContacts();
  Future<List<CallEntry>> callLog({int limit = 100});
  Future<bool> placeCall(String number); // direct ACTION_CALL
  Future<bool> openSms(String number);

  Future<bool> hasPermission(LauncherPermission p);

  /// Shows the system prompt or opens the right settings page. Returns the
  /// state afterwards when it can be known immediately, else false.
  Future<bool> requestPermission(LauncherPermission p);

  /// Opens [path] with the app that handles its MIME type (chooser if several).
  /// Returns false when no app can open it.
  Future<bool> openFile(String path);

  /// Opens a web, mail, phone or map link in its app (from `xdg-open` in a
  /// terminal). False when the link type isn't allowed or nothing handles it.
  Future<bool> openUrl(String url);
  Future<void> searchWeb(String query);
  Future<void> openSystemSettings();

  /// Gallery picker; copies the chosen image into app storage and returns that
  /// copy's path, or null if cancelled.
  Future<String?> pickWallpaper();

  /// Sets only Android's lock-screen wallpaper from an app-private path or
  /// content URI. Errors are returned by the platform channel.
  Future<void> setLockWallpaper(String pathOrContentUri);

  /// A compact preview of the lock-screen wallpaper, when Android permits it.
  Future<Uint8List?> lockScreenWallpaper(int maxWidth);

  /// Returns the current home wallpaper encoded as PNG/JPEG bytes, scaled to
  /// at most [maxWidth]. Null is expected when it cannot be read.
  Future<Uint8List?> systemWallpaper(int maxWidth);

  /// RAM, CPU and storage use for the status bar; null when unreadable.
  Future<SystemUsage?> systemUsage();

  /// Opens Android's notification shade (pull-down on the home screen).
  Future<void> expandNotifications();

  /// Locks the screen through the accessibility service.
  Future<LockResult> lockScreen();

  /// Shows the system wallpaper behind the window. Only needed when the app
  /// can't read the wallpaper and draw it itself; otherwise it is hidden so the
  /// compositor doesn't draw a second full-screen layer every frame.
  Future<void> setShowSystemWallpaper(bool show);

  /// Shared storage root, normally /storage/emulated/0.
  Future<String> externalStorageRoot();

  /// SD card root if mounted, else null.
  Future<String?> sdCardRoot();

  /// App-private directory for settings, history and the wallpaper copy.
  Future<String> privateDir();

  /// How many terminal tabs are open: above 0 a foreground service keeps the
  /// app (and their shells) alive; 0 stops it.
  Future<void> setTerminalSessions(int count);

  /// Whether the downloaded Linux userland has completed installation.
  Future<bool> bootstrapInstalled();

  /// How a terminal tab starts Arch Linux (proot), optionally in [cwd]
  /// (a folder inside Arch). Null when the userland isn't installed.
  Future<AslCommand?> userlandShell(String? cwd);

  /// Installs the hosted userland. Progress and errors are emitted on [events].
  Future<void> installBootstrap(String url, String sha256);

  Future<bool> animationsDisabled(); // Android "remove animations"

  // Reels / accessibility (spec 10, 11)
  Future<void> setSnapchatBlocking(
    bool enabled,
  ); // mirrors to SharedPreferences
  Future<bool> snapchatServiceRunning();

  /// Mirrors the launcher accent for Android-owned overlays.
  Future<void> setOverlayAccent(int accent) async {}

  /// Mirrors the launcher theme for Android-owned overlays.
  Future<void> setOverlayTheme(String theme) async {}

  /// The real Instagram app's reels blocking (teach-mode rules) on or off.
  Future<void> setInstagramReelsBlocking(bool enabled);

  /// Teach-mode blocking on or off for [app] ('tiktok', 'youtube', 'facebook').
  Future<void> setAppReelsBlocking(String app, bool enabled);

  /// What teach mode has learned, one line per app ("Block this screen" tile).
  Future<String> learnedScreensSummary();

  /// Drops everything teach mode learned for [app] ('snapchat' or 'instagram').
  Future<void> forgetLearnedScreens(String app);

  /// Records what Snapchat's screens contain for [seconds] (to match the
  /// Spotlight blocker to Snapchat's current layout). Returns the file path,
  /// or null when recording can't start.
  Future<({String path, bool serviceRunning})?> recordSnapchatScreens(
    int seconds, {
    String app = 'snapchat',
  });
  Future<void> reloadSnapchatRules(String? overridePath);

  /// Event-driven media-session state. Null means no eligible titled session.
  Stream<MusicState?> get musicEvents;
  Future<MusicState?> currentMusicState();
  Future<bool> controlMusic(String action, {int? positionMs});

  /// Platform events: 'packagesChanged', 'contactsChanged', 'homePressed',
  /// and 'wallpaperChanged'.
  Stream<String> get events;
}

/// Events Android queued before Flutter listened (the pill's history intent,
/// a `phone show` that brought the launcher forward, over-app shows to record)
/// arrive in one burst as soon as the first listener subscribes. That is the
/// shell, which ignores most of them; the UI subscribes a moment later. So
/// [PlatformServices.events] replays the events seen since the native
/// subscription started to each later listener, until the UI, having
/// subscribed, calls [endStartupReplay]. From then on events are live only.
/// Optional: the UI checks `platform is StartupEventsPlatform`.
abstract class StartupEventsPlatform {
  void endStartupReplay();
}

/// Mirrors the launcher font (`Settings.font`) for the cards Android draws
/// over other apps, so they use the font home uses. Optional: the shell
/// checks `platform is OverlayFontPlatform`.
abstract class OverlayFontPlatform {
  Future<void> setOverlayFont(String font);
}

/// Which days of a month have calendar events, for the dots on the home
/// calendar. Optional, like [VoiceTriggerPlatform]: the UI checks
/// `platform is CalendarEventsPlatform`. Only day numbers cross the channel.
abstract class CalendarEventsPlatform {
  /// The days (1-31) of [month] (1-12) of [year], in the device's time zone,
  /// with at least one event. Empty without the calendar permission (it is
  /// never asked for here).
  Future<List<int>> calendarEventDays(int year, int month);
}

/// Self-update from the GitHub releases (Android: SelfUpdate.kt). Optional:
/// the launcher checks `platform is SelfUpdatePlatform`.
abstract class SelfUpdatePlatform {
  /// This build's version, the ABIs it runs, and whether it was installed
  /// fresh (never updated over an earlier version).
  Future<Map<String, Object?>> updateInstallInfo();

  /// Asks GitHub for the latest release now; Android also notifies (once per
  /// version) when it is newer. Null when GitHub can't be reached. Keys:
  /// current, latest, newer, notes, apkUrl, apkName, sumsUrl.
  Future<Map<String, Object?>?> updateCheck();

  /// Downloads the latest APK (progress in a notification), checks it
  /// against SHA256SUMS when the release has one, and opens Android's
  /// installer. Returns at once with a line to show.
  Future<String> updateInstall();

  /// The Markdown notes of release [version]; null when they can't be fetched.
  Future<String?> updateNotes(String version);

  /// [markdown] under [title] as a `phone show` canvas event (Markdown is
  /// parsed on the Android side, as for `phone show`).
  Future<String?> markdownCanvasEvent(String title, String markdown);
}

/// A video `phone show` put on the canvas: a stored file ([path]) or stream
/// URLs (one muxed, or video then audio) with the HTTP headers they need.
class CanvasVideoSource {
  const CanvasVideoSource({
    this.path,
    this.urls = const [],
    this.headers = const {},
  });
  final String? path;
  final List<String> urls;
  final Map<String, String> headers;
}

/// An open canvas video: its player and the Flutter texture it draws into.
class CanvasVideoHandle {
  const CanvasVideoHandle(this.id, this.textureId);
  final int id;
  final int textureId;
}

/// A canvas video's playback state (times in milliseconds).
class CanvasVideoState {
  const CanvasVideoState({
    this.position = 0,
    this.duration = 0,
    this.buffered = 0,
    this.playing = false,
    this.buffering = false,
    this.ended = false,
    this.width = 0,
    this.height = 0,
    this.rotation = 0,
    this.error,
  });
  final int position;
  final int duration;
  final int buffered;
  final bool playing;
  final bool buffering;
  final bool ended;
  final int width;
  final int height;

  /// Degrees clockwise to turn the texture.
  final int rotation;
  final String? error;

  static CanvasVideoState fromMap(Map<Object?, Object?> m) {
    int i(String k) => m[k] is num ? (m[k] as num).toInt() : 0;
    return CanvasVideoState(
      position: i('position'),
      duration: i('duration'),
      buffered: i('buffered'),
      playing: m['playing'] == true,
      buffering: m['buffering'] == true,
      ended: m['ended'] == true,
      width: i('width'),
      height: i('height'),
      rotation: i('rotation'),
      error: m['error'] is String && (m['error'] as String).isNotEmpty
          ? m['error'] as String
          : null,
    );
  }
}

/// What a canvas Save or Share button acts on.
class CanvasMediaRef {
  const CanvasMediaRef({
    required this.kind,
    this.path,
    this.url,
    this.page,
    this.headers = const {},
  });

  /// 'image', 'video' or 'pdf'.
  final String kind;
  final String? path;
  final String? url;
  final String? page;
  final Map<String, String> headers;

  Map<String, Object?> toMap() => {
    'kind': kind,
    if (path != null) 'path': path,
    if (url != null) 'url': url,
    if (page != null) 'page': page,
    if (headers.isNotEmpty) 'headers': headers,
  };
}

/// Video playback, Save and Share for the `phone show` canvas. Optional, like
/// [CalendarEventsPlatform]: the canvas checks `platform is CanvasMediaPlatform`.
abstract class CanvasMediaPlatform {
  Future<CanvasVideoHandle?> openVideo(CanvasVideoSource source);

  /// 'play', 'pause', 'seek' ([value] ms) or 'volume' ([value] 0..1).
  Future<void> videoCommand(int id, String command, {num? value});
  Future<CanvasVideoState?> videoState(int id);
  Future<void> closeVideo(int id);

  /// Saves to the phone's gallery; returns a line for the user. Throws with
  /// the reason when it couldn't.
  Future<String> saveMedia(CanvasMediaRef media);
  Future<bool> shareMedia(CanvasMediaRef media);
}

/// Lets `phone show --snapshot` capture the Flutter canvas when it is visible.
abstract class CanvasSnapshotPlatform {
  void setCanvasSnapshotter(Future<bool> Function(String path)? snapshotter);
}

/// A `phone ask` shown in the launcher's agent conversation (home in front)
/// instead of the pill over other apps. Optional, like [CanvasMediaPlatform]:
/// the shell checks `platform is InlineAskPlatform`. Every call names the
/// question's [token]; an old token does nothing.
abstract class InlineAskPlatform {
  /// The answer, sent to the CLI just as the pill would send it.
  Future<void> answerInlineAsk(String token, String answer);

  /// The [index]th picture was picked (its path goes to the CLI).
  Future<void> pickInlineAskImage(String token, int index);

  /// The ×: dismissed (an auth question that may not be dismissed is "done").
  Future<void> dismissInlineAsk(String token);

  /// Opens the phone's photo picker; a picked photo answers.
  Future<void> browseInlineAskPhotos(String token);

  /// The user is looking at it: the ring after a minute stops.
  Future<void> touchInlineAsk(String token);

  /// The [index]th picture as image bytes (a thumbnail about [size] px).
  Future<Uint8List?> inlineAskImage(String token, int index, {int size = 480});
}

// ---------------------------------------------------------------- settings

enum WeekStart { monday, saturday, sunday }

enum BgMode { system, black, image }

/// Theme names, Cocoa Dark first (the default).
const launcherThemes = ['cocoa', 'midnight', 'graphite'];

/// Accent swatches offered in settings (any colour still works through `accent`).
const accentSwatches = [
  0xFFFF7D93,
  0xFF7CE38B,
  0xFFE8B04A,
  0xFF7FB7FF,
  0xFFFF8FC7,
];

/// Home icon grid width (columns).
const homeGridColumns = 4;

/// A pinned home app: `"col,row:package=label"`, col in 0..3, row in 0..40.
bool isHomeAppEntry(String e) => parseHomeApp(e) != null;

/// Splits a [Settings.homeApps] entry; null when malformed.
({int col, int row, String package, String label})? parseHomeApp(String e) {
  final m = RegExp(r'^(\d+),(\d+):([^=]+)=(.+)$').firstMatch(e);
  if (m == null) return null;
  final col = int.parse(m[1]!), row = int.parse(m[2]!);
  if (col >= homeGridColumns || row > 40) return null;
  return (col: col, row: row, package: m[3]!.trim(), label: m[4]!.trim());
}

/// The [Settings.homeApps] entry for [package] at ([col], [row]).
String homeAppEntry(int col, int row, String package, String label) =>
    '$col,$row:$package=$label';

class Settings {
  static const Object _unset = Object();

  const Settings({
    this.accent = 0xFFFF7D93,
    this.bgMode = BgMode.system,
    this.bgImagePath,
    this.wallpapers = const [],
    this.wallpaperIndex = 0,
    this.dim = 35,
    this.font = 'jetbrains',
    this.glitch = true,
    this.banner = 'ZOURIEL',
    this.clock24 = true,
    this.weekStart = WeekStart.monday,
    this.bracket = '()',
    this.aliases = const {},
    this.hiddenApps = const {},
    this.reelsInstagramBlocked = true,
    this.reelsSnapchatBlocked = true,
    this.reelsAllowedApps = const {},
    this.colourIcons = false,
    this.quickApps = defaultQuickApps,
    this.agentBackend = 'claude',
    this.agentModel = '',
    this.apiProvider = 'anthropic',
    this.apiModel = '',
    this.apiBaseUrl = '',
    this.apiEffort = 'low',
    this.apiFast = false,
    this.apiProfiles = const [],
    this.apiActiveProfile = '',
    this.apiKeysToAdopt = false,
    this.voiceProvider = 'agent',
    this.voiceModel = '',
    this.customAgents = const [],
    this.speechServerTarget = '',
    this.speechServerCommand = '',
    this.voiceTrigger = false,
    this.theme = 'cocoa',
    this.homeApps = const [],
    this.homeAppPositions = const {},
    this.homeCalendar = false,
    this.showAppLabels = true,
    this.askBeforeActing = false,
    this.namedTasks = const [],
    this.scheduledTasks = const [],
  });

  /// Index of user-recorded named tasks (files live at `~/tasks/<slug>.md`).
  final List<NamedTaskSummary> namedTasks;

  /// User-configured scheduled agent runs.
  final List<ScheduledTask> scheduledTasks;

  NamedTaskSummary? namedTask(String slug) {
    for (final t in namedTasks) {
      if (t.slug == slug) return t;
    }
    return null;
  }

  /// Agents the user added (settings, agent): a command line run in Arch.
  final List<CustomAgent> customAgents;

  /// The built-in agents and the user's own, by name: what the home chat can be.
  List<String> get agentChoices => [
    ...agentBackends,
    for (final c in customAgents) c.name,
  ];

  /// The user's agent called [name], or null (a built-in, or none).
  CustomAgent? customAgent(String name) {
    for (final c in customAgents) {
      if (c.name == name) return c;
    }
    return null;
  }

  /// Custom voice server (SSH): where the user's speech server is (an ssh config
  /// alias, user@host or user@host:port), reached from Arch with the user's own
  /// ssh config and keys. Empty: not set up (the option is off).
  final String speechServerTarget;

  /// Custom voice server (SSH): the command that runs the server there.
  final String speechServerCommand;

  /// A headset's voice button, or the side button's long press, turns voice
  /// mode on and off: the launcher can be chosen as the digital assistant app
  /// (VOICE_COMMAND and ASSIST, and a voice interaction service). Off by default.
  final bool voiceTrigger;

  /// The coding agent behind the home bar, including the direct API agent.
  static const agentBackends = ['claude', 'codex', 'agy', 'grok', 'api'];
  final String agentBackend;

  /// The home chat agent's model; empty means that agent's fast default
  /// (claude: opus at low effort, codex: its newest at low, agy: Gemini 4 Hydrogen low).
  final String agentModel;

  /// The single API setup of 1.10.51 and earlier, where the base URL and the
  /// model were shared by every provider (so switching provider kept the other
  /// one's address). Read only to make [apiProfiles] on upgrade; nothing runs
  /// with them any more.
  final String apiProvider;
  final String apiModel;
  final String apiBaseUrl;
  final String apiEffort;
  final bool apiFast;

  /// The saved API setups, each fully on its own (see [ApiProfile]).
  final List<ApiProfile> apiProfiles;

  /// The id of the profile the API agent runs with; '' none.
  final String apiActiveProfile;

  /// Set when settings from 1.10.51 or earlier were read: keys saved there
  /// for a provider that wasn't in use still need a profile each (the key
  /// store is only reachable asynchronously; see [adoptLegacyApiKeys]).
  final bool apiKeysToAdopt;

  /// The profile the API agent runs with, or null.
  ApiProfile? get activeApiProfile {
    for (final p in apiProfiles) {
      if (p.id == apiActiveProfile) return p;
    }
    return null;
  }

  ApiProfile? apiProfile(String id) {
    for (final p in apiProfiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  static const _legacyProfileNames = {
    'anthropic': 'Claude',
    'openai': 'OpenAI',
    'compatible': 'OpenAI-compatible',
  };

  /// Profiles for the old single setup ([apiProvider] and its shared fields),
  /// made when reading settings from 1.10.51 or earlier. What is certain from
  /// the settings alone: the provider in use (when the API agent was in use or
  /// set up) with its model and options, and the OpenAI-compatible base URL.
  /// The base URL was only ever settable for OpenAI-compatible (the drawer
  /// showed it only there), so it goes to that profile alone: Claude and
  /// OpenAI get their own default address again. Keys stay where they were.
  static ({List<ApiProfile> profiles, String active}) _legacyProfiles(
    Map<String, Object?> j,
    String provider,
    String model,
    String baseUrl,
    String effort,
    bool fast,
  ) {
    final profiles = <ApiProfile>[];
    final inUse =
        j['agentBackend'] == 'api' ||
        model.isNotEmpty ||
        provider != 'anthropic';
    if (inUse) {
      profiles.add(
        ApiProfile(
          id: provider,
          name: _legacyProfileNames[provider]!,
          provider: provider,
          baseUrl: provider == 'compatible' ? baseUrl : '',
          model: model,
          effort: effort,
          fast: fast,
          keyName: provider,
        ),
      );
    }
    if (baseUrl.isNotEmpty && provider != 'compatible') {
      profiles.add(
        ApiProfile(
          id: 'compatible',
          name: _legacyProfileNames['compatible']!,
          provider: 'compatible',
          baseUrl: baseUrl,
          keyName: 'compatible',
        ),
      );
    }
    return (profiles: profiles, active: inUse ? provider : '');
  }

  /// Gives each key saved by 1.10.51 or earlier (by provider) a profile, when
  /// none has it yet; [hasKey] asks the key store. Done once after an upgrade
  /// ([apiKeysToAdopt]); the result has it cleared. A failing key store leaves
  /// it set, to try again next time.
  Future<Settings> adoptLegacyApiKeys(
    Future<bool> Function(String keyName) hasKey,
  ) async {
    if (!apiKeysToAdopt) return this;
    final profiles = [...apiProfiles];
    for (final provider in apiProfileProviders) {
      if (profiles.any((p) => p.keyName == provider)) continue;
      bool has;
      try {
        has = await hasKey(provider);
      } catch (_) {
        return this;
      }
      if (!has) continue;
      profiles.add(
        ApiProfile(
          id: profiles.any((p) => p.id == provider)
              ? ApiProfile.newId([for (final p in profiles) p.id])
              : provider,
          name: _legacyProfileNames[provider]!,
          provider: provider,
          baseUrl: provider == 'compatible' ? apiBaseUrl : '',
          keyName: provider,
        ),
      );
    }
    profiles.sort(
      (a, b) => apiProfileProviders
          .indexOf(a.provider)
          .compareTo(apiProfileProviders.indexOf(b.provider)),
    );
    var active = apiActiveProfile;
    if (active.isEmpty || !profiles.any((p) => p.id == active)) {
      final same = profiles.where((p) => p.provider == apiProvider);
      active = same.isNotEmpty
          ? same.first.id
          : (profiles.isEmpty ? '' : profiles.first.id);
    }
    return copyWith(
      apiProfiles: List.unmodifiable(profiles),
      apiActiveProfile: active,
      apiKeysToAdopt: false,
    );
  }

  /// Who answers in voice mode: `agent` (the home bar's agent), an API with
  /// a key saved in the agent settings (google, openai or grok), or
  /// `server`: a speech server of the user's own (over SSH) hears and speaks,
  /// the home chat's agent answers.
  static const voiceProviders = ['agent', 'google', 'openai', 'grok', 'server'];
  final String voiceProvider;

  /// Model for an API voice provider; empty means that provider's default.
  final String voiceModel;

  /// The two buttons left of the banner: a package name, or `@camera` /
  /// `@assistant` for the phone's default app.
  static const defaultQuickApps = ['@camera', '@assistant'];
  final List<String> quickApps;

  final int accent; // ARGB
  final BgMode bgMode;

  /// Ordered copies of the selected wallpapers in app-private storage.
  final List<String> wallpapers;
  final int wallpaperIndex;

  /// Kept for settings files and clients written before [wallpapers] existed.
  final String? bgImagePath;
  final int dim; // 0..90
  final String font; // jetbrains | space | plex | fira | vt323
  final bool glitch;
  final String banner; // A-Z0-9, max 8
  final bool clock24;
  final WeekStart weekStart;
  final String bracket; // "()", "[]", "{}", "<>"
  final Map<String, String> aliases;
  final Set<String> hiddenApps; // package names
  final bool reelsInstagramBlocked;
  final bool reelsSnapchatBlocked;

  /// TikTok, YouTube, Facebook: apps whose reels are allowed (taught rules
  /// off). Blocked unless listed here.
  final Set<String> reelsAllowedApps;

  /// Apps blocked by teach mode alone (no built-in blocker), by command name.
  static const teachOnlyApps = ['tiktok', 'youtube', 'facebook'];

  bool reelsBlockedFor(String app) => switch (app) {
    'instagram' => reelsInstagramBlocked,
    'snapchat' => reelsSnapchatBlocked,
    _ => !reelsAllowedApps.contains(app),
  };
  final bool colourIcons;

  /// The launcher's colours: one of [launcherThemes] (Cocoa Dark by default).
  final String theme;

  /// Apps pinned on the home screen, each `"col,row:package=label"` on a 4-column grid.
  final List<String> homeApps;

  /// Optional free-placed positions for pinned home apps, keyed by package,
  /// stored as `(x, y)` fractions in `0.0..1.0` of the home icon area.
  final Map<String, ({double x, double y})> homeAppPositions;

  /// Whether the home widget shows the calendar (`true`) or the clock (`false`).
  final bool homeCalendar;

  /// Names under the pinned home icons (settings, wallpaper). Off hides them
  /// and packs the home rows tighter; search results keep their names.
  final bool showAppLabels;

  /// Agent drawer, "Ask before acting": every home agent asks one yes/no
  /// question before it sends, posts, pays, deletes, installs, pushes or
  /// changes settings or accounts, unless that was exactly the request. Off:
  /// the agents act on what was asked and ask only before an irreversible
  /// outward action nobody asked for (rules.md).
  final bool askBeforeActing;

  Settings copyWith({
    int? accent,
    BgMode? bgMode,
    Object? bgImagePath = _unset,
    List<String>? wallpapers,
    int? wallpaperIndex,
    int? dim,
    String? font,
    bool? glitch,
    String? banner,
    bool? clock24,
    WeekStart? weekStart,
    String? bracket,
    Map<String, String>? aliases,
    Set<String>? hiddenApps,
    bool? reelsInstagramBlocked,
    bool? reelsSnapchatBlocked,
    Set<String>? reelsAllowedApps,
    bool? colourIcons,
    List<String>? quickApps,
    String? agentBackend,
    String? agentModel,
    String? apiProvider,
    String? apiModel,
    String? apiBaseUrl,
    String? apiEffort,
    bool? apiFast,
    List<ApiProfile>? apiProfiles,
    String? apiActiveProfile,
    bool? apiKeysToAdopt,
    String? voiceProvider,
    String? voiceModel,
    List<CustomAgent>? customAgents,
    String? speechServerTarget,
    String? speechServerCommand,
    bool? voiceTrigger,
    String? theme,
    List<String>? homeApps,
    Map<String, ({double x, double y})>? homeAppPositions,
    bool? homeCalendar,
    bool? showAppLabels,
    bool? askBeforeActing,
    List<NamedTaskSummary>? namedTasks,
    List<ScheduledTask>? scheduledTasks,
  }) => Settings(
    accent: accent ?? this.accent,
    bgMode: bgMode ?? this.bgMode,
    bgImagePath: bgImagePath == _unset
        ? this.bgImagePath
        : bgImagePath as String?,
    wallpapers: wallpapers ?? this.wallpapers,
    wallpaperIndex: wallpaperIndex ?? this.wallpaperIndex,
    dim: dim ?? this.dim,
    font: font ?? this.font,
    glitch: glitch ?? this.glitch,
    banner: banner ?? this.banner,
    clock24: clock24 ?? this.clock24,
    weekStart: weekStart ?? this.weekStart,
    bracket: bracket ?? this.bracket,
    aliases: aliases ?? this.aliases,
    hiddenApps: hiddenApps ?? this.hiddenApps,
    reelsInstagramBlocked: reelsInstagramBlocked ?? this.reelsInstagramBlocked,
    reelsSnapchatBlocked: reelsSnapchatBlocked ?? this.reelsSnapchatBlocked,
    reelsAllowedApps: reelsAllowedApps ?? this.reelsAllowedApps,
    colourIcons: colourIcons ?? this.colourIcons,
    quickApps: quickApps ?? this.quickApps,
    agentBackend: agentBackend ?? this.agentBackend,
    agentModel: agentModel ?? this.agentModel,
    apiProvider: apiProvider ?? this.apiProvider,
    apiModel: apiModel ?? this.apiModel,
    apiBaseUrl: apiBaseUrl ?? this.apiBaseUrl,
    apiEffort: apiEffort ?? this.apiEffort,
    apiFast: apiFast ?? this.apiFast,
    apiProfiles: apiProfiles ?? this.apiProfiles,
    apiActiveProfile: apiActiveProfile ?? this.apiActiveProfile,
    apiKeysToAdopt: apiKeysToAdopt ?? this.apiKeysToAdopt,
    voiceProvider: voiceProvider ?? this.voiceProvider,
    voiceModel: voiceModel ?? this.voiceModel,
    customAgents: customAgents ?? this.customAgents,
    speechServerTarget: speechServerTarget ?? this.speechServerTarget,
    speechServerCommand: speechServerCommand ?? this.speechServerCommand,
    voiceTrigger: voiceTrigger ?? this.voiceTrigger,
    theme: theme ?? this.theme,
    homeApps: homeApps ?? this.homeApps,
    homeAppPositions: homeAppPositions ?? this.homeAppPositions,
    homeCalendar: homeCalendar ?? this.homeCalendar,
    showAppLabels: showAppLabels ?? this.showAppLabels,
    askBeforeActing: askBeforeActing ?? this.askBeforeActing,
    namedTasks: namedTasks ?? this.namedTasks,
    scheduledTasks: scheduledTasks ?? this.scheduledTasks,
  );

  Map<String, Object?> toJson() => {
    'accent': accent,
    'bgMode': bgMode.name,
    'wallpapers': wallpapers,
    'wallpaperIndex': wallpaperIndex,
    'bgImagePath': currentWallpaperPath,
    'dim': dim,
    'font': font,
    'glitch': glitch,
    'banner': banner,
    'clock24': clock24,
    'weekStart': weekStart.name,
    'bracket': bracket,
    'aliases': aliases,
    'hiddenApps': hiddenApps.toList()..sort(),
    'reelsInstagramBlocked': reelsInstagramBlocked,
    'reelsSnapchatBlocked': reelsSnapchatBlocked,
    'reelsAllowedApps': reelsAllowedApps.toList()..sort(),
    'colourIcons': colourIcons,
    'quickApps': quickApps,
    'agentBackend': agentBackend,
    'agentModel': agentModel,
    'apiProvider': apiProvider,
    'apiModel': apiModel,
    // An empty apiModel saved from here on means the current default; before
    // this key existed it meant Haiku (see fromJson).
    'apiModelDefaults': 2,
    'apiBaseUrl': apiBaseUrl,
    'apiEffort': apiEffort,
    'apiFast': apiFast,
    'apiProfiles': [for (final p in apiProfiles) p.toJson()],
    'apiActiveProfile': apiActiveProfile,
    if (apiKeysToAdopt) 'apiKeysToAdopt': true,
    'voiceProvider': voiceProvider,
    'voiceModel': voiceModel,
    'customAgents': [for (final c in customAgents) c.toJson()],
    'speechServerTarget': speechServerTarget,
    'speechServerCommand': speechServerCommand,
    'voiceTrigger': voiceTrigger,
    'theme': theme,
    'homeApps': homeApps,
    'homeAppPositions': {
      for (final e in homeAppPositions.entries) e.key: [e.value.x, e.value.y],
    },
    'homeCalendar': homeCalendar,
    'showAppLabels': showAppLabels,
    'askBeforeActing': askBeforeActing,
    'namedTasks': [for (final t in namedTasks) t.toJson()],
    'scheduledTasks': [for (final s in scheduledTasks) s.toJson()],
  };

  /// Tolerant: unknown or malformed fields fall back to defaults.
  /// The saved API model. Up to 1.10.35 an empty model meant Haiku 5.5 (then
  /// the default, and what choosing it in the settings saved); the default is
  /// now Opus 5.5. Someone already using the Anthropic API agent keeps the
  /// Haiku they had; new setups get the new default.
  static String _apiModelFromJson(Map<String, Object?> j) {
    final saved = j['apiModel'] is String
        ? (j['apiModel'] as String).trim()
        : '';
    if (saved.isNotEmpty || j['apiModelDefaults'] != null) return saved;
    final provider = j['apiProvider'] is String
        ? j['apiProvider'] as String
        : 'anthropic';
    return j['agentBackend'] == 'api' && provider == 'anthropic'
        ? 'claude-haiku-5-5'
        : '';
  }

  factory Settings.fromJson(Map<String, Object?> j) {
    const d = Settings();
    T pick<T>(String k, T fallback) => j[k] is T ? j[k] as T : fallback;
    E pickEnum<E extends Enum>(String k, List<E> values, E fallback) =>
        values.firstWhere((v) => v.name == j[k], orElse: () => fallback);
    final rawAliases = j['aliases'];
    final rawHidden = j['hiddenApps'];
    final rawWallpapers = j['wallpapers'];
    final oldPath = j['bgImagePath'] is String
        ? j['bgImagePath'] as String
        : null;
    final wallpapers = rawWallpapers is List
        ? rawWallpapers.whereType<String>().toList(growable: false)
        : <String>[];
    final migratedWallpapers = wallpapers.isEmpty && oldPath != null
        ? [oldPath]
        : wallpapers;
    final custom = CustomAgent.listFromJson(j['customAgents']);
    final choices = [...agentBackends, for (final c in custom) c.name];
    final legacyProvider =
        const ['anthropic', 'openai', 'compatible'].contains(j['apiProvider'])
        ? j['apiProvider'] as String
        : d.apiProvider;
    final legacyModel = _apiModelFromJson(j);
    final legacyBaseUrl = pick<String>('apiBaseUrl', d.apiBaseUrl).trim();
    final legacyEffort =
        const ['low', 'medium', 'high'].contains(j['apiEffort'])
        ? j['apiEffort'] as String
        : d.apiEffort;
    final legacyFast = pick<bool>('apiFast', d.apiFast);
    // Settings from 1.10.51 or earlier have no profiles yet: made here from
    // the old single setup.
    final upgrading = j['apiProfiles'] is! List;
    final legacy = upgrading
        ? _legacyProfiles(
            j,
            legacyProvider,
            legacyModel,
            legacyBaseUrl,
            legacyEffort,
            legacyFast,
          )
        : null;
    final profiles =
        legacy?.profiles ?? ApiProfile.listFromJson(j['apiProfiles']);
    final savedActive = pick<String>('apiActiveProfile', '');
    final active =
        legacy?.active ??
        (profiles.any((p) => p.id == savedActive) ? savedActive : '');
    final wallpaperIndex = migratedWallpapers.isEmpty
        ? 0
        : pick<int>(
            'wallpaperIndex',
            0,
          ).clamp(0, migratedWallpapers.length - 1);
    return Settings(
      accent: pick<int>('accent', d.accent),
      bgMode: pickEnum('bgMode', BgMode.values, d.bgMode),
      bgImagePath: migratedWallpapers.isEmpty
          ? oldPath
          : migratedWallpapers[wallpaperIndex],
      wallpapers: migratedWallpapers,
      wallpaperIndex: wallpaperIndex,
      dim: pick<int>('dim', d.dim).clamp(0, 90),
      font: pick<String>('font', d.font),
      glitch: pick<bool>('glitch', d.glitch),
      banner: pick<String>('banner', d.banner),
      clock24: pick<bool>('clock24', d.clock24),
      weekStart: pickEnum('weekStart', WeekStart.values, d.weekStart),
      bracket: pick<String>('bracket', d.bracket),
      aliases: rawAliases is Map
          ? {
              for (final e in rawAliases.entries)
                if (e.value is String) '${e.key}': e.value as String,
            }
          : const {},
      hiddenApps: rawHidden is List
          ? rawHidden.whereType<String>().toSet()
          : const {},
      reelsInstagramBlocked: pick<bool>(
        'reelsInstagramBlocked',
        d.reelsInstagramBlocked,
      ),
      reelsSnapchatBlocked: pick<bool>(
        'reelsSnapchatBlocked',
        d.reelsSnapchatBlocked,
      ),
      reelsAllowedApps: j['reelsAllowedApps'] is List
          ? (j['reelsAllowedApps'] as List).whereType<String>().toSet()
          : const {},
      colourIcons: pick<bool>('colourIcons', d.colourIcons),
      quickApps:
          j['quickApps'] is List &&
              (j['quickApps'] as List).whereType<String>().length == 2
          ? (j['quickApps'] as List).whereType<String>().toList(growable: false)
          : d.quickApps,
      agentBackend: choices.contains(j['agentBackend'])
          ? j['agentBackend'] as String
          : d.agentBackend,
      customAgents: custom,
      voiceProvider: voiceProviders.contains(j['voiceProvider'])
          ? j['voiceProvider'] as String
          : d.voiceProvider,
      voiceModel: pick<String>('voiceModel', d.voiceModel),
      speechServerTarget: pick<String>(
        'speechServerTarget',
        d.speechServerTarget,
      ).trim(),
      speechServerCommand: pick<String>(
        'speechServerCommand',
        d.speechServerCommand,
      ).trim(),
      voiceTrigger: pick<bool>('voiceTrigger', d.voiceTrigger),
      agentModel: pick<String>('agentModel', d.agentModel),
      apiProvider: legacyProvider,
      apiModel: legacyModel,
      apiBaseUrl: legacyBaseUrl,
      apiEffort: legacyEffort,
      apiFast: legacyFast,
      apiProfiles: List.unmodifiable(profiles),
      apiActiveProfile: active,
      // Keys of providers not in use may still be in the key store.
      apiKeysToAdopt: upgrading || pick<bool>('apiKeysToAdopt', false),
      theme: launcherThemes.contains(j['theme'])
          ? j['theme'] as String
          : d.theme,
      homeApps: j['homeApps'] is List
          ? (j['homeApps'] as List)
                .whereType<String>()
                .where(isHomeAppEntry)
                .toList(growable: false)
          : d.homeApps,
      homeAppPositions: j['homeAppPositions'] is Map
          ? {
              for (final e in (j['homeAppPositions'] as Map).entries)
                if (e.key is String &&
                    e.value is List &&
                    (e.value as List).length == 2 &&
                    (e.value as List)[0] is num &&
                    (e.value as List)[1] is num &&
                    ((e.value as List)[0] as num).isFinite &&
                    ((e.value as List)[1] as num).isFinite)
                  e.key as String: (
                    x: ((e.value as List)[0] as num).toDouble().clamp(0.0, 1.0),
                    y: ((e.value as List)[1] as num).toDouble().clamp(0.0, 1.0),
                  ),
            }
          : d.homeAppPositions,
      homeCalendar: pick<bool>('homeCalendar', d.homeCalendar),
      showAppLabels: pick<bool>('showAppLabels', d.showAppLabels),
      askBeforeActing: pick<bool>('askBeforeActing', d.askBeforeActing),
      namedTasks: NamedTaskSummary.listFromJson(j['namedTasks']),
      scheduledTasks: ScheduledTask.listFromJson(j['scheduledTasks']),
    );
  }

  String? get currentWallpaperPath {
    if (wallpapers.isEmpty) return bgImagePath;
    final index = wallpaperIndex.clamp(0, wallpapers.length - 1);
    return wallpapers[index];
  }
}

/// An agent the user added: [command] runs in Arch's bash (as the built-in
/// agents do, with the same rights: it can run anything). The prompt goes in
/// where the command says `{prompt}` (as one quoted argument, never as shell
/// text), or on its input when it doesn't. What it prints is its reply.
class CustomAgent {
  const CustomAgent({
    required this.name,
    required this.command,
    this.workdir = '',
  });

  /// Lowercase letters, digits, - and _; not a built-in agent's name.
  final String name;
  final String command;

  /// Where it runs in Arch; empty is the home folder.
  final String workdir;

  static const placeholder = '{prompt}';
  static final _validName = RegExp(r'^[a-z0-9][a-z0-9_-]{0,23}$');

  /// The prompt goes in by `{prompt}` (true) or on the input (false).
  bool get promptInCommand => command.contains(placeholder);

  /// Why [name] can't be used, or null. [taken] are the names in use.
  static String? nameProblem(String name, Iterable<String> taken) {
    if (name.isEmpty) return 'give it a name';
    if (!_validName.hasMatch(name))
      return 'lowercase letters, digits, - and _ only (up to 24)';
    if (Settings.agentBackends.contains(name) || name == 'agent')
      return '$name is a built-in agent';
    if (taken.contains(name)) return 'there is already an agent called $name';
    return null;
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'command': command,
    if (workdir.isNotEmpty) 'workdir': workdir,
  };

  /// Valid entries only, each name once.
  static List<CustomAgent> listFromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <CustomAgent>[];
    for (final e in raw.whereType<Map>()) {
      final name = e['name'];
      final command = e['command'];
      final workdir = e['workdir'];
      if (name is! String || command is! String || command.trim().isEmpty)
        continue;
      if (nameProblem(name, [for (final c in out) c.name]) != null) continue;
      out.add(
        CustomAgent(
          name: name,
          command: command,
          workdir: workdir is String ? workdir : '',
        ),
      );
    }
    return List.unmodifiable(out);
  }

  @override
  bool operator ==(Object other) =>
      other is CustomAgent &&
      other.name == name &&
      other.command == command &&
      other.workdir == workdir;

  @override
  int get hashCode => Object.hash(name, command, workdir);
}

// ---------------------------------------------------------------- command results

enum LineKind { command, output, error }

class LogLine {
  const LogLine(this.text, [this.kind = LineKind.output]);
  final String text;
  final LineKind kind;
}

enum PaneKind { apps, calls, files }

/// One row in a list pane. [action] is what tap / enter does.
class PaneRow {
  const PaneRow({
    required this.title,
    this.leading, // 'folder' | 'file' | 'up' | 'out' | 'in' | 'miss' | app package
    this.detail = '',
    this.trailing = '',
    required this.action,
  });
  final String title;
  final String? leading;
  final String detail;
  final String trailing;
  final PaneAction action;
}

sealed class PaneAction {
  const PaneAction();
}

class LaunchAppAction extends PaneAction {
  const LaunchAppAction(this.package);
  final String package;
}

class CallAction extends PaneAction {
  const CallAction(this.number, this.name);
  final String number;
  final String name;
}

/// Runs a command line as if typed (used by the files pane: `cd x`, `open x`).
class RunCommandAction extends PaneAction {
  const RunCommandAction(this.commandLine);
  final String commandLine;
}

class PaneSpec {
  const PaneSpec({required this.kind, required this.title, required this.rows});
  final PaneKind kind;
  final String title;
  final List<PaneRow> rows;
}

/// What a command returns. The UI appends [lines] to the log, then opens,
/// refreshes or closes the pane, then applies [settings] if not null.
class CommandResult {
  const CommandResult({
    this.lines = const [],
    this.pane,
    this.closePane = false,
    this.keepPane = false,
    this.settings,
    this.clearLog = false,
    this.pending,
    this.agent,
  });

  /// Set when the line is for the home bar's agent (anything that isn't a
  /// known command) or is an `agent ...` / `voice` command the UI carries out.
  final AgentRequest? agent;
  final List<LogLine> lines;
  final PaneSpec? pane;
  final bool closePane;
  final bool keepPane; // file commands keep the files pane open (spec 7)
  final Settings? settings;
  final bool clearLog;

  /// Set when the command waits for the next input line instead of a new
  /// command (numbered choice for `call`, `y` for a large `rm -r`).
  final PendingPrompt? pending;

  static CommandResult out(String s) => CommandResult(lines: [LogLine(s)]);
  static CommandResult err(String s) =>
      CommandResult(lines: [LogLine(s, LineKind.error)]);
}

enum AgentRequestKind {
  /// Send [AgentRequest.text] to the agent as a prompt.
  prompt,

  /// Show which agents are installed and logged in.
  status,

  /// Open a terminal tab that logs in to [AgentRequest.text] (a backend).
  login,

  /// Start a new conversation.
  reset,

  /// Continue the conversation in a terminal tab (the agent's own screen).
  open,

  /// Install the agents in Linux (again).
  install,

  /// Stop the answer that is running.
  stop,

  /// Voice mode on or off.
  voice,
}

class AgentRequest {
  const AgentRequest(this.kind, [this.text = '']);
  final AgentRequestKind kind;
  final String text;
}

/// A question waiting for the next line. [answer] gets the raw text typed.
class PendingPrompt {
  const PendingPrompt(this.answer);
  final Future<CommandResult> Function(String input) answer;
}

/// A suggestion: [display] is shown, [replacement] replaces the whole prompt.
/// [package] is set when it names an app (`start <app>`): those show as the
/// app search grid on home, not in the completion row.
class Suggestion {
  const Suggestion(this.display, this.replacement, {this.package});
  final String display;
  final String replacement;
  final String? package;
}

// ---------------------------------------------------------------- engine facade

/// The UI talks to the engine only through this. Implemented by
/// `Shell` in lib/engine/shell.dart.
abstract class ShellApi {
  /// Loads settings, history, apps and contacts. Call once at start.
  Future<void> init();

  Settings get settings;

  /// Applies a complete settings snapshot using the engine's validation and
  /// persistence path. Used by the settings sheet for values without a
  /// standalone command; commands use the same path internally.
  Future<CommandResult> updateSettings(Settings settings);

  /// Asked before anything turns reels blocking off: `reels <app> allow`, the
  /// settings switch, `reels forget`, or a settings snapshot. [what] names the
  /// apps. True lets the change through. While unset, unblocking is refused.
  abstract Future<bool> Function(String what)? unblockGate;

  /// The home screen's notices (the strip under the calendar), set by the
  /// launcher's UI; `notices` lists and clears them. Null: no UI.
  abstract HomeNotices? notices;

  /// Current directory as shown in the prompt: `~`, `~/DCIM/Camera`.
  String get promptDir;

  /// True while a [PendingPrompt] waits for an answer.
  bool get awaitingAnswer;

  /// Runs one typed line (aliases expanded, bare app names -> start).
  /// Never throws: failures come back as error lines.
  Future<CommandResult> run(String line);

  /// Up to four completions for [line] with the cursor at the end.
  /// Synchronous and fast (spec: < 30 ms with 300 apps, 2000 contacts).
  List<Suggestion> suggest(String line);

  /// Command history, oldest first, max 200, persisted.
  List<String> get history;

  /// Notified when settings, cwd, apps or contacts change.
  Stream<void> get changes;

  /// Icon bytes for an app (cached).
  Future<List<int>?> iconFor(String package);

  /// Opens exactly this package (a tapped row in the apps pane). Never throws.
  Future<CommandResult> launchPackage(String package);

  /// The apps an app search on the prompt finds, best first (at most
  /// [appSearchLimit]): one word typed, `start <app>` / `run <app>`, or a few
  /// words that start an app's name. Empty when the line is not an app search.
  List<AppInfo> searchApps(String line);

  /// Pins exactly this package to home (what `home add <app>` does). Already
  /// pinned: says so and changes nothing. Never throws.
  Future<CommandResult> pinApp(String package);

  /// Reads the installed apps again when the cached list is stale (older
  /// than a couple of minutes), or always when [force] is true. Package
  /// installs and removals already refresh it while the launcher runs.
  Future<void> refreshApps({bool force = false});
}

/// How many apps the home search grid shows at most (three rows of four).
const appSearchLimit = 12;

/// How to set up [Settings.voiceTrigger] on the phone (settings and `voice trigger on`).
const voiceTriggerSetup =
    'set this app as the digital assistant app (Settings > Apps > Default apps); then a long press of '
    'the side button (Side button settings: press and hold > digital assistant) or of your earbuds (Galaxy Buds: '
    'Galaxy Wearable > touch and hold > Voice command) turns voice on, and again off';
