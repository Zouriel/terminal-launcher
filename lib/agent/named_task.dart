import 'dart:convert';
import 'dart:io';

import '../core/contracts.dart' show Suggestion;
import '../engine/matcher.dart' show matchRank;

export 'task_replay.dart' show TaskReplayStep, parseTaskReplay;

/// Redacted placeholder written whenever a password field (`isPassword`) is
/// encountered during task recording.
const passwordPlaceholder = '<password: ask the user>';

/// Compact index entry stored in [Settings.namedTasks].
class NamedTaskSummary {
  const NamedTaskSummary({
    required this.slug,
    required this.name,
    this.preview = '',
    this.rawLogPath = '',
    this.updatedAtMs = 0,
  });

  final String slug;
  final String name;
  final String preview;
  final String rawLogPath;
  final int updatedAtMs;

  /// Readable Markdown file inside the Linux home.
  String get linuxPath => '~/tasks/$slug.md';

  NamedTaskSummary copyWith({
    String? slug,
    String? name,
    String? preview,
    String? rawLogPath,
    int? updatedAtMs,
  }) => NamedTaskSummary(
    slug: slug ?? this.slug,
    name: name ?? this.name,
    preview: preview ?? this.preview,
    rawLogPath: rawLogPath ?? this.rawLogPath,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  Map<String, Object?> toJson() => {
    'slug': slug,
    'name': name,
    if (preview.isNotEmpty) 'preview': preview,
    if (rawLogPath.isNotEmpty) 'rawLogPath': rawLogPath,
    if (updatedAtMs > 0) 'updatedAtMs': updatedAtMs,
  };

  static NamedTaskSummary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final slug = raw['slug'];
    final name = raw['name'];
    if (slug is! String || slug.trim().isEmpty || !isValidSlug(slug)) {
      return null;
    }
    if (name is! String || name.trim().isEmpty) return null;
    return NamedTaskSummary(
      slug: slug,
      name: name.trim(),
      preview: raw['preview'] is String ? raw['preview'] as String : '',
      rawLogPath: raw['rawLogPath'] is String
          ? raw['rawLogPath'] as String
          : '',
      updatedAtMs: raw['updatedAtMs'] is num
          ? (raw['updatedAtMs'] as num).toInt()
          : 0,
    );
  }

  static List<NamedTaskSummary> listFromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <NamedTaskSummary>[];
    final slugs = <String>{};
    for (final item in raw) {
      final parsed = fromJson(item);
      if (parsed != null && slugs.add(parsed.slug)) {
        out.add(parsed);
      }
    }
    return List.unmodifiable(out);
  }

  static final _slugPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$');
  static bool isValidSlug(String s) => _slugPattern.hasMatch(s);

  /// Why [name] cannot be used as a task name, or null when valid.
  static String? nameProblem(String name, Iterable<String> takenNames) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'give the task a name';
    if (trimmed.length > 60) return 'keep the name under 60 characters';
    if (trimmed.startsWith('/')) return 'leave off the leading /';
    final lower = trimmed.toLowerCase();
    for (final existing in takenNames) {
      if (existing.trim().toLowerCase() == lower) {
        return 'there is already a task called $trimmed';
      }
    }
    return null;
  }

  /// Safe filename slug for [name], avoiding collisions with [takenSlugs].
  static String slugFor(String name, [Iterable<String> takenSlugs = const []]) {
    final taken = takenSlugs.toSet();
    var base = name
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (base.isEmpty) {
      // Non-ASCII names still get a stable ASCII filename slug.
      var h = 0x811c9dc5;
      for (final unit in name.trim().codeUnits) {
        h ^= unit;
        h = (h * 0x01000193) & 0xffffffff;
      }
      base = 'task-${h.toRadixString(16).padLeft(8, '0')}';
    }
    if (base.length > 48) {
      base = base.substring(0, 48).replaceAll(RegExp(r'-+$'), '');
    }
    if (base.isEmpty) base = 'task';
    if (!taken.contains(base)) return base;
    var suffix = 2;
    while (taken.contains('$base-$suffix')) {
      suffix++;
    }
    return '$base-$suffix';
  }

  @override
  bool operator ==(Object other) {
    if (other is! NamedTaskSummary) return false;
    if (slug != other.slug ||
        name != other.name ||
        preview != other.preview ||
        rawLogPath != other.rawLogPath ||
        updatedAtMs != other.updatedAtMs) {
      return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(slug, name, preview, rawLogPath, updatedAtMs);
}

/// Full readable task stored at `~/tasks/<slug>.md`.
class NamedTaskFile {
  const NamedTaskFile({
    required this.slug,
    required this.name,
    required this.steps,
    this.rawLogPath = '',
    this.updatedAtMs = 0,
  });

  final String slug;
  final String name;
  final String steps;
  final String rawLogPath;
  final int updatedAtMs;

  String get linuxPath => '~/tasks/$slug.md';

  /// Short one-line summary for the Settings list.
  String get preview => summarizeSteps(steps);

  NamedTaskSummary toSummary({int? updatedAtMs}) => NamedTaskSummary(
    slug: slug,
    name: name,
    preview: preview,
    rawLogPath: rawLogPath,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  String toMarkdown() {
    final buf = StringBuffer('# $name\n');
    if (rawLogPath.isNotEmpty) {
      buf.write('\nRaw log: $rawLogPath\n');
    }
    buf
      ..write('\n## Steps\n')
      ..write(steps.trim())
      ..write('\n');
    return buf.toString();
  }

  /// Parses `~/tasks/<slug>.md`, or user-edited instructions text.
  static NamedTaskFile parseMarkdown(
    String content, {
    required String slug,
    String fallbackName = '',
    String fallbackRawLogPath = '',
    int updatedAtMs = 0,
  }) {
    final normalized = content.replaceAll('\r\n', '\n');
    final lines = normalized.split('\n');
    var name = fallbackName.trim().isEmpty ? slug : fallbackName.trim();
    var rawLogPath = fallbackRawLogPath;
    final stepLines = <String>[];

    var section = 'header';
    var sawStepsHeading = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (section == 'header' && trimmed.startsWith('# ')) {
        final heading = trimmed.substring(2).trim();
        if (heading.isNotEmpty) name = heading;
        continue;
      }
      if (section != 'steps' && trimmed.toLowerCase().startsWith('raw log:')) {
        rawLogPath = trimmed.substring('raw log:'.length).trim();
        continue;
      }
      if (RegExp(
        r'^##\s+variables\s*$',
        caseSensitive: false,
      ).hasMatch(trimmed)) {
        section = 'variables';
        continue;
      }
      if (RegExp(r'^##\s+steps\s*$', caseSensitive: false).hasMatch(trimmed)) {
        section = 'steps';
        sawStepsHeading = true;
        continue;
      }
      if (section == 'variables') continue;
      if (section == 'steps') {
        stepLines.add(line);
      }
    }

    final stepsText = sawStepsHeading
        ? stepLines.join('\n').trim()
        : normalized.trim();
    return NamedTaskFile(
      slug: slug,
      name: name,
      steps: _replaceLegacyVariables(stepsText),
      rawLogPath: rawLogPath,
      updatedAtMs: updatedAtMs,
    );
  }

  /// Converts legacy placeholders to their recorded literals on read.
  static String _replaceLegacyVariables(String steps) => steps.replaceAllMapped(
    RegExp(
      r'\{[a-z][a-z0-9_]{0,31}\}\s*\((?:recorded|default):\s*([^\)\r\n]*)\)',
    ),
    (m) => m.group(1)!,
  );

  static String summarizeSteps(String steps) {
    final cleanLines = steps
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .map((l) => l.replaceFirst(RegExp(r'^\d+[.)]\s*|^[-*]\s*'), ''))
        .toList();
    final stepCount = cleanLines.length;
    if (cleanLines.isEmpty) return 'no steps yet';
    // This is shown in the task list and is deliberately complete: recorded
    // values are often the only way to distinguish two otherwise similar
    // tasks. The settings UI wraps it rather than clipping it.
    final first = cleanLines.first;
    final countNote = stepCount > 1 ? ' ($stepCount steps)' : '';
    return '$first$countNote';
  }
}

/// Persistent file store for `~/tasks/<slug>.md` and raw JSONL logs.
class TaskStore {
  TaskStore(this.dirPath);

  /// Host directory mapping to `~/tasks` (e.g. `<rootfs>/root/tasks`, or
  /// `<privateDir>/tasks` when Linux is not yet installed).
  final String dirPath;

  String taskFilePath(String slug) => '$dirPath/$slug.md';
  String rawLogFilePath(String slug) => '$dirPath/$slug.raw.jsonl';
  String replayFilePath(String slug) => '$dirPath/$slug.replay.json';
  String gestureFilePath(String slug, int step) =>
      '$dirPath/$slug/gestures/step-$step.json';

  Future<void> save(NamedTaskFile task) async {
    if (!NamedTaskSummary.isValidSlug(task.slug)) {
      throw ArgumentError.value(task.slug, 'slug', 'invalid task slug');
    }
    final dir = Directory(dirPath);
    await dir.create(recursive: true);
    final target = taskFilePath(task.slug);
    final tmp = File('$target.tmp');
    await tmp.writeAsString(task.toMarkdown(), flush: true);
    await tmp.rename(target);
  }

  Future<String> saveRawLog(String slug, String jsonl) async {
    if (!NamedTaskSummary.isValidSlug(slug)) {
      throw ArgumentError.value(slug, 'slug', 'invalid task slug');
    }
    final dir = Directory(dirPath);
    await dir.create(recursive: true);
    final target = rawLogFilePath(slug);
    final tmp = File('$target.tmp');
    await tmp.writeAsString(jsonl, flush: true);
    await tmp.rename(target);
    return '~/tasks/$slug.raw.jsonl';
  }

  /// Gesture paths are deliberately separate from prose so a refined task can
  /// describe an action without losing the user's physical motion.
  Future<String> saveGesture(
    String slug,
    int step,
    List<List<RecordedTouchPoint>> paths,
  ) async {
    if (!NamedTaskSummary.isValidSlug(slug))
      throw ArgumentError.value(slug, 'slug');
    final file = File(gestureFilePath(slug, step));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'pointers': [
          for (final p in paths) [for (final q in p) q.toJson()],
        ],
      }),
      flush: true,
    );
    return '~/tasks/$slug/gestures/step-$step.json';
  }

  Future<NamedTaskFile?> load(String slug, {NamedTaskSummary? summary}) async {
    if (!NamedTaskSummary.isValidSlug(slug)) return null;
    try {
      final file = File(taskFilePath(slug));
      if (!await file.exists()) return null;
      final content = await file.readAsString();
      return NamedTaskFile.parseMarkdown(
        content,
        slug: slug,
        fallbackName: summary?.name ?? slug,
        fallbackRawLogPath: summary?.rawLogPath ?? '',
        updatedAtMs: summary?.updatedAtMs ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> delete(String slug) async {
    if (!NamedTaskSummary.isValidSlug(slug)) return;
    for (final path in [
      taskFilePath(slug),
      rawLogFilePath(slug),
      replayFilePath(slug),
    ]) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    // Per-step screenshots live in a sibling directory, rather than beside
    // the markdown task file. Remove them with the task as well.
    try {
      final shots = Directory('$dirPath/$slug');
      if (await shots.exists()) await shots.delete(recursive: true);
    } catch (_) {}
  }
}

// ------------------------------------------------------------ event recording

typedef ScreenBounds = ({int left, int top, int right, int bottom});

class RecordedTouchPoint {
  const RecordedTouchPoint(this.x, this.y, this.tMs);
  final double x;
  final double y;
  final int tMs;
  Map<String, Object> toJson() => {'x': x, 'y': y, 'tMs': tMs};
  static RecordedTouchPoint? fromJson(Object? value) {
    if (value is! Map ||
        value['x'] is! num ||
        value['y'] is! num ||
        value['tMs'] is! num)
      return null;
    return RecordedTouchPoint(
      (value['x'] as num).toDouble(),
      (value['y'] as num).toDouble(),
      (value['tMs'] as num).toInt(),
    );
  }
}

/// One raw accessibility action recorded during **Learn**.
class RecordedTaskEvent {
  const RecordedTaskEvent({
    required this.type,
    this.atMs = 0,
    this.package = '',
    this.appLabel = '',
    this.title = '',
    this.texts = const [],
    this.text = '',
    this.desc = '',
    this.viewId = '',
    this.hint = '',
    this.isPassword = false,
    this.bounds,
    this.direction = '',
    this.key = '',
    this.waitMs = 0,
    this.x,
    this.y,
    this.x2,
    this.y2,
    this.startSpan,
    this.endSpan,
    this.paths = const [],
    this.gesturePath = '',
    this.shot = '',
    this.touchObserved,
  });

  /// Accessibility and raw touch actions, including tap, swipe, and pinch.
  final String type;
  final int atMs;
  final String package;
  final String appLabel;
  final String title;
  final List<String> texts;
  final String text;
  final String desc;
  final String viewId;
  final String hint;
  final bool isPassword;
  final ScreenBounds? bounds;
  final String direction;
  final String key;
  final int waitMs;
  final double? x;
  final double? y;
  final double? x2;
  final double? y2;
  final double? startSpan;
  final double? endSpan;
  final List<List<RecordedTouchPoint>> paths;

  /// File written from [paths] after the raw log is persisted.
  final String gesturePath;
  final String shot;

  /// Whether Android exposed non-consuming raw touch events for this recording.
  final bool? touchObserved;

  int? get centerX =>
      bounds == null ? null : (bounds!.left + bounds!.right) ~/ 2;
  int? get centerY =>
      bounds == null ? null : (bounds!.top + bounds!.bottom) ~/ 2;

  Map<String, Object?> toJson() => {
    'type': type,
    'atMs': atMs,
    if (package.isNotEmpty) 'package': package,
    if (appLabel.isNotEmpty) 'appLabel': appLabel,
    if (title.isNotEmpty) 'title': title,
    if (texts.isNotEmpty) 'texts': texts,
    if (isPassword)
      'text': passwordPlaceholder
    else if (text.isNotEmpty)
      'text': text,
    if (desc.isNotEmpty) 'desc': desc,
    if (viewId.isNotEmpty) 'viewId': viewId,
    if (hint.isNotEmpty) 'hint': hint,
    if (isPassword) 'isPassword': true,
    if (bounds != null)
      'bounds': [bounds!.left, bounds!.top, bounds!.right, bounds!.bottom],
    if (direction.isNotEmpty) 'direction': direction,
    if (key.isNotEmpty) 'key': key,
    if (waitMs > 0) 'waitMs': waitMs,
    if (x != null) 'x': x,
    if (y != null) 'y': y,
    if (x2 != null) 'x2': x2,
    if (y2 != null) 'y2': y2,
    if (startSpan != null) 'startSpan': startSpan,
    if (endSpan != null) 'endSpan': endSpan,
    if (paths.isNotEmpty)
      'paths': [
        for (final path in paths) [for (final point in path) point.toJson()],
      ],
    if (gesturePath.isNotEmpty) 'gesturePath': gesturePath,
    if (shot.isNotEmpty) 'shot': shot,
    if (touchObserved != null) 'touchObserved': touchObserved,
  };

  static RecordedTaskEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['type'];
    if (type is! String || type.isEmpty) return null;
    final isPwd =
        raw['isPassword'] == true || raw['text'] == passwordPlaceholder;
    ScreenBounds? b;
    final rb = raw['bounds'];
    if (rb is List && rb.length == 4 && rb.every((e) => e is num)) {
      b = (
        left: (rb[0] as num).toInt(),
        top: (rb[1] as num).toInt(),
        right: (rb[2] as num).toInt(),
        bottom: (rb[3] as num).toInt(),
      );
    }
    final rawTexts = raw['texts'];
    final rawPaths = raw['paths'];
    return RecordedTaskEvent(
      type: type,
      atMs: raw['atMs'] is num ? (raw['atMs'] as num).toInt() : 0,
      package: raw['package'] is String ? raw['package'] as String : '',
      appLabel: raw['appLabel'] is String ? raw['appLabel'] as String : '',
      title: raw['title'] is String ? raw['title'] as String : '',
      texts: rawTexts is List
          ? rawTexts
                .whereType<String>()
                .where((s) => s.trim().isNotEmpty)
                .toList(growable: false)
          : const [],
      text: isPwd
          ? passwordPlaceholder
          : (raw['text'] is String ? raw['text'] as String : ''),
      desc: raw['desc'] is String ? raw['desc'] as String : '',
      viewId: raw['viewId'] is String ? raw['viewId'] as String : '',
      hint: raw['hint'] is String ? raw['hint'] as String : '',
      isPassword: isPwd,
      bounds: b,
      direction: raw['direction'] is String ? raw['direction'] as String : '',
      key: raw['key'] is String ? raw['key'] as String : '',
      waitMs: raw['waitMs'] is num ? (raw['waitMs'] as num).toInt() : 0,
      x: raw['x'] is num ? (raw['x'] as num).toDouble() : null,
      y: raw['y'] is num ? (raw['y'] as num).toDouble() : null,
      x2: raw['x2'] is num ? (raw['x2'] as num).toDouble() : null,
      y2: raw['y2'] is num ? (raw['y2'] as num).toDouble() : null,
      startSpan: raw['startSpan'] is num
          ? (raw['startSpan'] as num).toDouble()
          : null,
      endSpan: raw['endSpan'] is num
          ? (raw['endSpan'] as num).toDouble()
          : null,
      paths: rawPaths is List
          ? [
              for (final path in rawPaths)
                if (path is List)
                  [
                    for (final p in path)
                      if (RecordedTouchPoint.fromJson(p) case final point?)
                        point,
                  ],
            ]
          : const [],
      gesturePath: raw['gesturePath'] is String
          ? raw['gesturePath'] as String
          : '',
      shot: raw['shot'] is String ? raw['shot'] as String : '',
      touchObserved: raw['touchObserved'] is bool
          ? raw['touchObserved'] as bool
          : null,
    );
  }

  static List<RecordedTaskEvent> parseJsonl(String jsonl) {
    final out = <RecordedTaskEvent>[];
    for (final line in const LineSplitter().convert(jsonl)) {
      final t = line.trim();
      if (t.isEmpty) continue;
      try {
        final decoded = jsonDecode(t);
        final event = fromJson(decoded);
        if (event != null) out.add(event);
      } catch (_) {}
    }
    return out;
  }

  static String encodeJsonl(Iterable<RecordedTaskEvent> events) =>
      [for (final e in events) jsonEncode(e.toJson())].join('\n');

  RecordedTaskEvent copyWith({String? gesturePath}) => RecordedTaskEvent(
    type: type,
    atMs: atMs,
    package: package,
    appLabel: appLabel,
    title: title,
    texts: texts,
    text: text,
    desc: desc,
    viewId: viewId,
    hint: hint,
    isPassword: isPassword,
    bounds: bounds,
    direction: direction,
    key: key,
    waitMs: waitMs,
    x: x,
    y: y,
    x2: x2,
    y2: y2,
    startSpan: startSpan,
    endSpan: endSpan,
    paths: paths,
    shot: shot,
    touchObserved: touchObserved,
    gesturePath: gesturePath ?? this.gesturePath,
  );
}

/// Deterministic event-log -> plain-text step-by-step formatter, plus prompt
/// builder and output validator for the optional one-shot agent refinement.
class TaskEventFormatter {
  /// Minimum gap between consecutive events to emit an explicit wait step.
  static const autoWaitThresholdMs = 2000;

  static NamedTaskFile format({
    required String slug,
    required String name,
    required List<RecordedTaskEvent> events,
    String rawLogPath = '',
    int updatedAtMs = 0,
  }) {
    final steps = <String>[];
    int? prevAtMs;

    void addStep(String text) {
      steps.add('${steps.length + 1}. $text');
    }

    var started = false;
    for (final e in events) {
      // These are raw-log context only. A change screenshot is deliberately
      // left for refinement to compare; it is not an executable baseline step.
      if (e.type == 'meta' || e.type == 'change') {
        if (e.atMs > 0) prevAtMs = e.atMs;
        continue;
      }
      // Ignore overview/task-view artifacts emitted while HOME settles.
      final noise =
          '${e.package} ${e.appLabel} ${e.title} ${e.texts.join(' ')} ${e.text} ${e.desc}'
              .toLowerCase();
      if (!started &&
          (noise.contains('recent apps') ||
              noise.contains('recents') ||
              noise.contains('taskview'))) {
        continue;
      }
      if (e.type == 'app' ||
          e.type == 'click' ||
          e.type == 'long_click' ||
          e.type.startsWith('touch_') ||
          e.type == 'type' ||
          e.type == 'scroll' ||
          e.type == 'key') {
        started = true;
      }
      if (e.type != 'wait' &&
          prevAtMs != null &&
          e.atMs > 0 &&
          prevAtMs > 0 &&
          e.atMs - prevAtMs >= autoWaitThresholdMs) {
        final secs = ((e.atMs - prevAtMs) / 1000).round().clamp(1, 600);
        addStep('Wait ${secs}s for the screen to update.');
      }
      if (e.atMs > 0) prevAtMs = e.atMs;

      switch (e.type) {
        case 'wait':
          final secs = (e.waitMs / 1000).round().clamp(1, 600);
          addStep('Wait ${secs}s.');
        case 'app':
          final appName = e.appLabel.trim().isNotEmpty
              ? e.appLabel.trim()
              : e.package.trim();
          final pkgSuffix =
              e.package.trim().isNotEmpty && e.package.trim() != appName
              ? ' (${e.package.trim()})'
              : '';
          if (appName.isNotEmpty) {
            addStep('Launch "$appName"$pkgSuffix.');
          }
        case 'screen':
          final parts = <String>[];
          if (e.title.trim().isNotEmpty) {
            parts.add('title "${_singleLine(e.title)}"');
          }
          if (e.texts.isNotEmpty) {
            final shown = e.texts
                .take(6)
                .map((t) => '"${_singleLine(t)}"')
                .join(', ');
            parts.add('visible text $shown');
          }
          if (parts.isNotEmpty) {
            addStep('Verify screen shows ${parts.join(' with ')}.');
          }
        case 'click' || 'long_click':
          final verb = e.type == 'long_click' ? 'Long-press' : 'Tap';
          addStep('$verb ${_describeTarget(e)}.');
        case 'touch_tap':
          addStep(
            'Tap at (${_n(e.x)}, ${_n(e.y)})${_labelSuffix(e)} (`phone screen tap ${_n(e.x)} ${_n(e.y)}`).${_shotSuffix(e)}',
          );
        case 'touch_long':
          addStep(
            'Long-press at (${_n(e.x)}, ${_n(e.y)}) for ${e.waitMs} ms.${_gestureSuffix(e)}${_shotSuffix(e)}',
          );
        case 'touch_swipe':
          addStep(
            'Swipe from (${_n(e.x)}, ${_n(e.y)}) to (${_n(e.x2)}, ${_n(e.y2)}) over ${e.waitMs} ms (`phone screen ${e.gesturePath.isEmpty ? 'swipe ${_n(e.x)} ${_n(e.y)} ${_n(e.x2)} ${_n(e.y2)} ${e.waitMs}' : 'gesture ${e.gesturePath}'}`).${_shotSuffix(e)}',
          );
        case 'touch_pinch':
          final zoom = (e.endSpan ?? 0) >= (e.startSpan ?? 0) ? 'in' : 'out';
          addStep(
            'Pinch to zoom $zoom at (${_n(e.x)}, ${_n(e.y)}) from span ${_n(e.startSpan)} to ${_n(e.endSpan)} over ${e.waitMs} ms (`phone screen ${e.gesturePath.isEmpty ? 'pinch ${_n(e.x)} ${_n(e.y)} ${_n(e.startSpan)} ${_n(e.endSpan)} ${e.waitMs}' : 'gesture ${e.gesturePath}'}`).${_shotSuffix(e)}',
          );
        case 'type':
          final fieldDesc = _describeField(e);
          if (e.isPassword || e.text == passwordPlaceholder) {
            addStep(
              'Focus $fieldDesc and enter $passwordPlaceholder (ask the user via `phone ask --text` or `--auth`; never guess).',
            );
          } else {
            addStep('Type "${e.text}" into $fieldDesc.');
          }
        case 'scroll':
          final dir = e.direction.trim().isEmpty ? 'down' : e.direction.trim();
          final idPart = e.viewId.trim().isEmpty
              ? ''
              : ' on #${_shortId(e.viewId)}';
          addStep('Scroll $dir$idPart.');
        case 'key':
          final k = e.key.trim().isEmpty ? 'back' : e.key.trim();
          addStep('Press key `$k` (`phone screen key $k`).');
      }
    }

    if (steps.isEmpty) {
      steps.add('1. (No actions were recorded.)');
    }

    return NamedTaskFile(
      slug: slug,
      name: name,
      steps: steps.join('\n'),
      rawLogPath: rawLogPath,
      updatedAtMs: updatedAtMs,
    );
  }

  /// Prompt for the configured agent's one-shot non-interactive conversion on
  /// Stop. Supplies both the raw event log and the deterministic baseline so
  /// no literal, number, or coordinate is ever lost.
  static String buildRefinementPrompt({
    required String taskName,
    required List<RecordedTaskEvent> events,
    required NamedTaskFile baseline,
  }) {
    final visualEvents = events
        .where((e) => e.shot.isNotEmpty)
        .map((e) {
          final path = _absoluteLinuxPath(e.shot);
          return '- ${e.type} at ${e.atMs}ms: $path';
        })
        .join('\n');
    return [
      'Convert this recorded Android accessibility log for task "$taskName" into plain-text numbered step-by-step instructions.',
      'Hard rules:',
      '- Output ONLY the numbered steps (1., 2., 3., ...), plain text, no markdown fences, no commentary.',
      '- Keep EVERY number and literal value EXACTLY as recorded (amounts, account numbers, phone numbers, contact names, labels, view IDs, and fallback tap x, y coordinates).',
      '- Never include any password: keep `$passwordPlaceholder` verbatim for password fields.',
      '- Keep every recorded typed value literally in the steps; never replace it with a variable or placeholder.',
      '- Keep EVERY recorded action. Keep exact `phone screen ...` commands and coordinates as the executable part of touch steps.',
      '- Each screenshot is the screen shortly AFTER its listed touch and therefore also shows the state BEFORE the next touch. Use view_image (or your file tool) to inspect the relevant screenshots before naming what a touch did. Include that screenshot path in its step so the runner can compare.',
      '- `change` screenshots mark a visible change between recorded actions when Android could not observe a custom-view touch. Compare consecutive screenshots and infer the missing user action: for example opening a picker, typing a search, choosing an item, pinch-zooming, moving or rotating an item, or taking a photo. Add it as a numbered step marked `(inferred from screenshots)` with its screenshot reference and an estimated executable `phone screen tap x y`, `phone screen type`, `phone screen pinch cx cy startSpan endSpan ms`, or `phone screen swipe` command. These inferred steps add to, never replace or alter, recorded actions or typed values.',
      '- Write what happened in plain words around the executable action, e.g. `Tap the sticker button (tap 980, 410)`, `Type "heart" in the sticker search`, `Pinch to enlarge the sticker until it covers the photo (pinch 540 1100 200 900 400ms)`, `Tap Send`.',
      if (visualEvents.isNotEmpty) ...[
        '',
        'Recorded screenshot files (absolute Linux paths; inspect them):',
        visualEvents,
      ],
      '',
      'Baseline steps:',
      baseline.steps,
      '',
      'Raw event log (JSONL):',
      RecordedTaskEvent.encodeJsonl(events),
    ].join('\n');
  }

  /// Validates an agent's refined steps against [baseline] & [events]. Falls
  /// back to [baseline] if the output is empty or dropped any recorded literal
  /// value, number, or password placeholder.
  static NamedTaskFile validateOrFallback({
    required String? agentOutput,
    required NamedTaskFile baseline,
    required List<RecordedTaskEvent> events,
  }) {
    if (agentOutput == null) return baseline;
    var cleaned = agentOutput.trim();
    if (cleaned.startsWith('```')) {
      cleaned = cleaned
          .replaceFirst(RegExp(r'^```[a-zA-Z]*\n?'), '')
          .replaceFirst(RegExp(r'\n?```$'), '')
          .trim();
    }
    if (cleaned.isEmpty) return baseline;

    // Must contain numbered or bulleted steps.
    if (!RegExp(r'^\s*(?:1[.)]|[-*])\s+', multiLine: true).hasMatch(cleaned)) {
      return baseline;
    }

    // Password placeholder must survive whenever any password event existed.
    final hadPassword = events.any(
      (e) => e.isPassword || e.text == passwordPlaceholder,
    );
    if (hadPassword && !cleaned.contains(passwordPlaceholder)) {
      return baseline;
    }

    // Every non-password typed value and every multi-digit / decimal number in
    // typed/clicked events must appear verbatim in the output.
    for (final e in events) {
      if (e.isPassword) continue;
      if (e.type == 'type' && e.text.isNotEmpty) {
        if (!cleaned.contains(e.text)) return baseline;
      }
      for (final source in [e.text, e.desc]) {
        for (final numMatch in RegExp(r'\d+(?:[.,]\d+)?').allMatches(source)) {
          final token = numMatch.group(0)!;
          if (!cleaned.contains(token)) return baseline;
        }
      }
      if (!_actionWasRetained(cleaned, e)) return baseline;
      if (e.shot.isNotEmpty &&
          !cleaned.contains(e.shot) &&
          !cleaned.contains(_absoluteLinuxPath(e.shot))) {
        return baseline;
      }
    }

    return NamedTaskFile(
      slug: baseline.slug,
      name: baseline.name,
      steps: NamedTaskFile._replaceLegacyVariables(cleaned),
      rawLogPath: baseline.rawLogPath,
      updatedAtMs: baseline.updatedAtMs,
    );
  }

  static String _singleLine(String s) =>
      s.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _n(double? value) => (value ?? 0).round().toString();

  static String _labelSuffix(RecordedTaskEvent e) {
    final label = e.text.trim().isNotEmpty ? e.text.trim() : e.desc.trim();
    return label.isEmpty ? '' : ' on "${_singleLine(label)}"';
  }

  static String _shotSuffix(RecordedTaskEvent e) =>
      e.shot.isEmpty ? '' : ' (screenshot: ${e.shot}, look with view_image)';
  static String _gestureSuffix(RecordedTaskEvent e) =>
      e.gesturePath.isEmpty ? '' : ' (`phone screen gesture ${e.gesturePath}`)';

  static String _absoluteLinuxPath(String path) =>
      path.startsWith('~/') ? '/root/${path.substring(2)}' : path;

  /// The language around an action may improve, but its executable identity
  /// must survive refinement. This deliberately accepts the deterministic
  /// baseline wording as well as richer prose.
  static bool _actionWasRetained(String output, RecordedTaskEvent e) {
    switch (e.type) {
      case 'touch_tap':
        return output.contains('phone screen tap ${_n(e.x)} ${_n(e.y)}');
      case 'touch_swipe':
        if (e.gesturePath.isNotEmpty &&
            output.contains('phone screen gesture ${e.gesturePath}'))
          return true;
        return output.contains(
          'phone screen swipe ${_n(e.x)} ${_n(e.y)} ${_n(e.x2)} ${_n(e.y2)} ${e.waitMs}',
        );
      case 'touch_pinch':
        if (e.gesturePath.isNotEmpty &&
            output.contains('phone screen gesture ${e.gesturePath}'))
          return true;
        return output.contains(
          'phone screen pinch ${_n(e.x)} ${_n(e.y)} ${_n(e.startSpan)} ${_n(e.endSpan)} ${e.waitMs}',
        );
      case 'touch_long':
        return (e.gesturePath.isNotEmpty &&
                output.contains('phone screen gesture ${e.gesturePath}')) ||
            (output.contains('${_n(e.x)}, ${_n(e.y)}') &&
                output.contains('${e.waitMs} ms'));
      case 'key':
        return e.key.isEmpty || output.contains('phone screen key ${e.key}');
      case 'app':
        return e.appLabel.isEmpty
            ? e.package.isEmpty || output.contains(e.package)
            : output.contains(e.appLabel);
      case 'click':
      case 'long_click':
        final target = e.text.isNotEmpty
            ? e.text
            : (e.desc.isNotEmpty ? e.desc : e.viewId);
        return target.isEmpty || output.contains(target);
      case 'type':
      case 'wait':
      case 'screen':
      case 'scroll':
        return true;
      default:
        return true;
    }
  }

  static String _shortId(String id) {
    final idx = id.indexOf(':id/');
    return idx >= 0 ? id.substring(idx + 4) : id;
  }

  static String _describeTarget(RecordedTaskEvent e) {
    final parts = <String>[];
    if (!e.isPassword && e.text.trim().isNotEmpty) {
      parts.add('"${_singleLine(e.text)}"');
    }
    if (e.desc.trim().isNotEmpty && e.desc.trim() != e.text.trim()) {
      parts.add('(${_singleLine(e.desc)})');
    }
    if (e.viewId.trim().isNotEmpty) {
      parts.add('#${_shortId(e.viewId)}');
    }
    final cx = e.centerX, cy = e.centerY;
    final coord = cx != null && cy != null ? 'fallback tap $cx, $cy' : '';
    if (parts.isEmpty) {
      return coord.isEmpty ? 'screen element' : 'at $cx, $cy';
    }
    return '${parts.join(' ')}${coord.isEmpty ? '' : ' ($coord)'}';
  }

  static String _describeField(RecordedTaskEvent e) {
    final label = e.hint.trim().isNotEmpty
        ? e.hint.trim()
        : (e.desc.trim().isNotEmpty ? e.desc.trim() : '');
    final id = e.viewId.trim().isEmpty ? '' : '#${_shortId(e.viewId)}';
    final cx = e.centerX, cy = e.centerY;
    final coord = cx != null && cy != null ? 'fallback tap $cx, $cy' : '';
    final extras = [if (id.isNotEmpty) id, if (coord.isNotEmpty) coord];
    final suffix = extras.isEmpty ? '' : ' (${extras.join(', ')})';
    if (label.isNotEmpty) return 'field "${_singleLine(label)}"$suffix';
    if (id.isNotEmpty) {
      return 'field $id${coord.isEmpty ? '' : ' ($coord)'}';
    }
    return coord.isEmpty ? 'focused text field' : 'text field ($coord)';
  }
}

// -------------------------------------------------- chat matching & execution

class ResolvedTaskInvocation {
  const ResolvedTaskInvocation({required this.task});

  final NamedTaskSummary task;
}

class TaskMatcher {
  /// Matching named-task suggestion chips for the home chat bar (prefix or
  /// fuzzy match at the start of the message or after `/`).
  static List<Suggestion> suggest(
    String line,
    List<NamedTaskSummary> tasks, {
    int limit = 4,
  }) {
    if (tasks.isEmpty) return const [];
    final trimmedLeft = line.trimLeft();
    if (trimmedLeft.isEmpty) return const [];
    final slash = trimmedLeft.startsWith('/');
    final body = slash ? trimmedLeft.substring(1) : trimmedLeft;
    final query = body.trim();

    // Bare `/` lists the first named tasks immediately.
    if (slash && query.isEmpty) {
      return [
        for (final t in tasks.take(limit))
          Suggestion('/${t.name}', '/${t.name}'),
      ];
    }
    if (query.isEmpty) return const [];

    final scored = <({NamedTaskSummary task, int rank, int index})>[];
    for (var i = 0; i < tasks.length; i++) {
      final t = tasks[i];
      final rank = matchRank(query, t.name);
      if (rank < 999) {
        scored.add((task: t, rank: rank, index: i));
      }
    }
    scored.sort(
      (a, b) => a.rank != b.rank ? a.rank - b.rank : a.index - b.index,
    );
    return [
      for (final hit in scored.take(limit))
        Suggestion(
          slash ? '/${hit.task.name}' : hit.task.name,
          '${slash ? '/' : ''}${hit.task.name}',
        ),
    ];
  }

  /// Checks if a submitted chat line invokes one of [tasks] exactly.
  static ResolvedTaskInvocation? resolveInvocation(
    String line,
    List<NamedTaskSummary> tasks,
  ) {
    if (tasks.isEmpty) return null;
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;
    final candidate = trimmed.startsWith('/')
        ? trimmed.substring(1).trimLeft()
        : trimmed;
    if (candidate.isEmpty) return null;

    final lowerCandidate = candidate.toLowerCase();
    for (final task in tasks) {
      final lowerName = task.name.trim().toLowerCase();
      if (lowerName.isEmpty) continue;
      if (lowerCandidate == lowerName) {
        return ResolvedTaskInvocation(task: task);
      }
    }
    return null;
  }
}

/// Builds the exact prompt sent to [HomeAgent] to run a named task (either from
/// Settings -> Run, the chat bar, or a scheduled task).
String buildNamedTaskPrompt({
  required NamedTaskFile task,
  bool scheduled = false,
}) {
  final lines = <String>[
    if (scheduled)
      'Scheduled run of named task "${task.name}" (${task.linuxPath}):'
    else
      'Run named task "${task.name}" (${task.linuxPath}):',
    _strictTaskRules(task.name),
    'For every action, try its recorded anchor first (visible text/description/view id, e.g. `phone screen tap-text`); only then compare the live screen with its recorded screenshot using `view_image` before using its recorded coordinate or gesture fallback. After EACH action, verify the expected recorded screen text.',
    'A step may name a screenshot captured during recording. When unsure whether the current screen matches, inspect that file first with `view_image` (or your file tool), then use the recorded coordinates or `phone screen gesture <file>` fallback.',
    'After a successful complete run, write ~/tasks/${task.slug}.replay.json as a JSON array. Every non-password item must be exactly {"cmd":"phone ...","wait_ms":<integer 0..600000>,"expect":{"package":"exact.package.optional","texts_any":["one visible text or description"]}}; expect may be {}. Only expect.package and expect.texts_any are allowed. Include only phone launch/screen tap/tap-text/type/gesture/key commands, in execution order. Never save passwords: use {"password":true,"cmd":"<password: ask the user>","wait_ms":0,"expect":{}} for those steps. This is required for fast deterministic future runs.',
    if (scheduled) 'If the phone is locked or the screen is off when a recorded step needs the screen, run `phone unlock --timeout 600` first. If it times out, follow the STRICT MODE abort procedure.',
  ];

  lines
    ..add('')
    ..add('Steps:')
    ..add(task.steps.trim());
  return lines.join('\n');
}

String _strictTaskRules(String taskName) =>
    'STRICT MODE: do the recorded steps exactly and take no unrecorded app action. If any step fails, a command errors, the screen does not match what that step expects (its text or recorded screenshot), or you would need to ask or decide anything not in the recorded steps, ABORT immediately. Take no further action in the app: run `phone screenshot` and retain its returned path; run `phone screen key home`; if the phone was locked when this task started, run `phone screen key lock` again. End with a short report naming the step, what was expected, what was seen, and the screenshot path. Also run `phone notify "Task $taskName aborted" "step N: short reason"`. Never use `phone ask` during this task, except a recorded `$passwordPlaceholder` password/fingerprint/PIN step, which may use `phone ask --auth` or `phone ask --text`.';

/// Builds the prompt sent to [HomeAgent] for a free-prompt scheduled task.
String buildScheduledPrompt({required String title, required String prompt}) =>
    [
      'Scheduled task "$title":',
      _strictTaskRules(title),
      'If a step needs the phone screen while the phone is locked or the screen is off, run `phone unlock --timeout 600` first. If it times out, follow the STRICT MODE abort procedure.',
      '',
      prompt.trim(),
    ].join('\n');
