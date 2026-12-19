import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'contracts.dart' show SelfUpdatePlatform;

// Self-update, the launcher's side: whether a newer release is out (checked
// when the launcher opens, at most hourly; Android also checks once a day and
// notifies), and whether to show "What's new" after the version changed.
// Android (SelfUpdate.kt) does the network, the download and the installer.
// The UI reads [UpdateChecker.available]; anything can ask [UpdateChecker.check].

/// A release newer than this build.
@immutable
class AvailableUpdate {
  const AvailableUpdate({
    required this.version,
    this.notes = '',
    this.apkUrl,
    this.sha256Url,
  });

  /// `1.10.57` (no `v`).
  final String version;

  /// The release notes (Markdown).
  final String notes;

  /// The APK for this phone's ABI; null when the release has none.
  final String? apkUrl;

  /// The release's SHA256SUMS (the download is checked against it).
  final String? sha256Url;

  @override
  bool operator ==(Object other) =>
      other is AvailableUpdate &&
      other.version == version &&
      other.notes == notes &&
      other.apkUrl == apkUrl &&
      other.sha256Url == sha256Url;

  @override
  int get hashCode => Object.hash(version, notes, apkUrl, sha256Url);
}

/// The result of one check against GitHub.
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.current,
    required this.latest,
    this.notes = '',
    this.update,
  });
  final String current;
  final String latest;

  /// The latest release's notes (Markdown).
  final String notes;

  /// Set when [latest] is newer than [current].
  final AvailableUpdate? update;

  static UpdateCheckResult? fromMap(Map<String, Object?>? m) {
    if (m == null) return null;
    final current = cleanVersion('${m['current'] ?? ''}');
    final latest = cleanVersion('${m['latest'] ?? ''}');
    if (latest.isEmpty) return null;
    String? s(String k) =>
        m[k] is String && (m[k] as String).isNotEmpty ? m[k] as String : null;
    final newer = isNewerVersion(latest, current);
    return UpdateCheckResult(
      current: current,
      latest: latest,
      notes: s('notes') ?? '',
      update: newer
          ? AvailableUpdate(
              version: latest,
              notes: s('notes') ?? '',
              apkUrl: s('apkUrl'),
              sha256Url: s('sumsUrl'),
            )
          : null,
    );
  }
}

/// `v1.10.56`, `1.10.56+4098` -> `1.10.56`.
String cleanVersion(String v) {
  var s = v.trim();
  if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
  final plus = s.indexOf(RegExp('[+-]'));
  return plus < 0 ? s : s.substring(0, plus);
}

/// Major, minor, patch; null when [v] isn't X.Y.Z (a missing part is 0).
List<int>? parseVersion(String v) {
  final parts = cleanVersion(v).split('.');
  if (parts.isEmpty || parts.length > 3) return null;
  final nums = <int>[];
  for (final p in parts) {
    final n = int.tryParse(p);
    if (n == null || n < 0) return null;
    nums.add(n);
  }
  while (nums.length < 3) {
    nums.add(0);
  }
  return nums;
}

/// Negative, zero or positive as [a] is older than, the same as or newer
/// than [b]; null when either isn't a version.
int? compareVersions(String a, String b) {
  final x = parseVersion(a), y = parseVersion(b);
  if (x == null || y == null) return null;
  for (var i = 0; i < 3; i++) {
    if (x[i] != y[i]) return x[i].compareTo(y[i]);
  }
  return 0;
}

bool isNewerVersion(String latest, String current) =>
    (compareVersions(latest, current) ?? 0) > 0;

/// What to do about "What's new" when the launcher opens.
enum WhatsNewStep {
  /// Nothing changed.
  none,

  /// Remember this version without showing anything (a fresh install, a
  /// downgrade).
  record,

  /// Show "What's new in `current`".
  show,

  /// Shown offline earlier: fetch the notes again and show them if they come.
  retryNotes,
}

/// [lastSeen]: the version the launcher last opened as (null before this
/// feature ran). [notesPending]: a version whose notes couldn't be fetched
/// when its canvas showed.
WhatsNewStep whatsNewStep({
  required String? lastSeen,
  required String current,
  required bool freshInstall,
  String? notesPending,
}) {
  if (parseVersion(current) == null) return WhatsNewStep.none;
  if (lastSeen == null) {
    return freshInstall ? WhatsNewStep.record : WhatsNewStep.show;
  }
  final c = compareVersions(current, lastSeen);
  if (c == null) return WhatsNewStep.record;
  if (c > 0) return WhatsNewStep.show;
  if (c < 0) return WhatsNewStep.record;
  return notesPending == current ? WhatsNewStep.retryNotes : WhatsNewStep.none;
}

/// The canvas for "What's new": its title and Markdown.
({String title, String markdown}) whatsNewCanvas(
  String version,
  String? notes,
) {
  final body = notes?.trim() ?? '';
  return (
    title: "What's new in $version",
    markdown: body.isEmpty
        ? 'Updated to $version. The release notes show here once the phone is online.'
        : body,
  );
}

/// Checks for updates and keeps what the launcher needs across restarts
/// (when it last checked, the version it last opened as).
class UpdateChecker {
  UpdateChecker({
    required this.platform,
    required this.statePath,
    DateTime Function()? clock,
    this.interval = const Duration(hours: 1),
  }) : _clock = clock ?? DateTime.now;

  final SelfUpdatePlatform platform;

  /// A JSON file in the app's private storage.
  final String statePath;
  final DateTime Function() _clock;

  /// The launcher checks no more often than this when it opens.
  final Duration interval;

  final ValueNotifier<AvailableUpdate?> _available = ValueNotifier(null);

  /// The newer release, while there is one (null otherwise or not yet known).
  ValueListenable<AvailableUpdate?> get available => _available;

  /// The last check's result (this run).
  UpdateCheckResult? get last => _last;
  UpdateCheckResult? _last;

  Map<String, Object?>? _state;
  Future<UpdateCheckResult?>? _checking;

  Future<Map<String, Object?>> _load() async {
    final cached = _state;
    if (cached != null) return cached;
    try {
      final raw = jsonDecode(await File(statePath).readAsString());
      if (raw is Map) return _state = raw.cast<String, Object?>();
    } catch (_) {}
    return _state = <String, Object?>{};
  }

  Future<void> _save() async {
    final state = _state;
    if (state == null) return;
    try {
      final file = File(statePath);
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(state), flush: true);
    } catch (_) {}
  }

  /// Checks now (one at a time); null when GitHub can't be reached.
  Future<UpdateCheckResult?> check() =>
      _checking ??= _check().whenComplete(() => _checking = null);

  Future<UpdateCheckResult?> _check() async {
    final state = await _load();
    state['checkedAt'] = _clock().toIso8601String();
    await _save();
    UpdateCheckResult? result;
    try {
      result = UpdateCheckResult.fromMap(await platform.updateCheck());
    } catch (_) {}
    if (result != null) {
      _last = result;
      _available.value = result.update;
    }
    return result;
  }

  /// When the launcher opens: checks unless it did within [interval].
  Future<UpdateCheckResult?> checkIfDue() async {
    final state = await _load();
    final at = DateTime.tryParse('${state['checkedAt'] ?? ''}');
    if (at != null && _clock().difference(at) < interval) return _last;
    return check();
  }

  /// Downloads and installs the latest release (Android does the work).
  Future<String> install() => platform.updateInstall();

  /// The latest release's version and notes (checks first unless this run
  /// already did); null when GitHub can't be reached.
  Future<({String version, String notes})?> latestNotes() async {
    final r = _last ?? await check();
    return r == null ? null : (version: r.latest, notes: r.notes);
  }

  /// When the launcher opens: the "What's new" canvas to show (title and
  /// Markdown), or null. Remembers the version so it shows once.
  Future<({String title, String markdown})?> whatsNew() async {
    final info = await platform.updateInstallInfo();
    final current = cleanVersion('${info['version'] ?? ''}');
    final state = await _load();
    final step = whatsNewStep(
      lastSeen: state['lastSeen'] as String?,
      current: current,
      freshInstall: info['freshInstall'] == true,
      notesPending: state['notesPending'] as String?,
    );
    switch (step) {
      case WhatsNewStep.none:
        return null;
      case WhatsNewStep.record:
        state['lastSeen'] = current;
        state.remove('notesPending');
        await _save();
        return null;
      case WhatsNewStep.show:
        // Seen from now on, whether or not the notes come.
        state['lastSeen'] = current;
        await _save();
        final notes = await _notesOrNull(current);
        if (notes == null) {
          state['notesPending'] = current;
        } else {
          state.remove('notesPending');
        }
        await _save();
        return whatsNewCanvas(current, notes);
      case WhatsNewStep.retryNotes:
        final notes = await _notesOrNull(current);
        if (notes == null) return null;
        state.remove('notesPending');
        await _save();
        return whatsNewCanvas(current, notes);
    }
  }

  Future<String?> _notesOrNull(String version) async {
    try {
      final notes = await platform.updateNotes(version);
      return notes == null || notes.trim().isEmpty ? null : notes;
    } catch (_) {
      return null;
    }
  }
}

/// The id of the home strip's notice for [version] (one per version).
String updateNoticeId(String version) => 'update-${cleanVersion(version)}';

/// The version an update notice's [id] is about; null when it isn't one.
String? updateNoticeVersion(String id) =>
    id.startsWith('update-') ? id.substring('update-'.length) : null;

/// Whether the update notice [id] should leave the strip: this build
/// ([current], when known) is already that version or newer (it was
/// installed), or a check this run ([checked]) found no update or another one
/// ([available]).
bool updateNoticeStale(
  String id, {
  String? current,
  required bool checked,
  AvailableUpdate? available,
}) {
  final version = updateNoticeVersion(id);
  if (version == null) return true;
  if (current != null &&
      parseVersion(current) != null &&
      !isNewerVersion(version, current)) {
    return true;
  }
  return checked && available?.version != version;
}
