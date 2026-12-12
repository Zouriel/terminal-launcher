/// Pure-Dart model and DST-safe next-run / boot-catchup calculator for
/// scheduled tasks (Settings -> Agent -> Scheduled tasks).
library;

enum ScheduleRepeat { once, daily, weekdays, weekly, monthly, customDays }

typedef LocalTimeResolver = int Function(
  int year,
  int month,
  int day,
  int hour,
  int minute,
);

typedef LocalDateParts = ({int year, int month, int day, int weekday});

typedef EpochToLocalDate = LocalDateParts Function(int epochMs);

class ScheduledTask {
  const ScheduledTask({
    required this.id,
    required this.date,
    required this.hour,
    required this.minute,
    this.name = '',
    this.taskSlug,
    this.prompt = '',
    this.repeat = ScheduleRepeat.once,
    this.weekdays = const [],
    this.dayOfMonth,
    this.enabled = true,
    this.nextRunAtMs,
    this.lastRunAtMs,
    this.lastStatus = '',
    this.lastResult = '',
  });

  final String id;
  final String name;

  /// Non-null when this schedule runs a [NamedTaskSummary]; null when it runs
  /// [prompt] directly.
  final String? taskSlug;
  final String prompt;

  /// Anchor local date (`YYYY-MM-DD`) chosen in the date+time picker.
  final String date;
  final int hour;
  final int minute;
  final ScheduleRepeat repeat;

  /// ISO weekday numbers `1..7` (`1 = Monday ... 7 = Sunday`) for
  /// [ScheduleRepeat.weekly].
  final List<int> weekdays;
  final int? dayOfMonth;
  final bool enabled;

  /// Persisted epoch millis of the pending exact alarm.
  final int? nextRunAtMs;
  final int? lastRunAtMs;

  /// `''`, `'running'`, `'done'`, `'failed'`, or `'missed'`.
  final String lastStatus;
  final String lastResult;

  bool get isNamedTask => taskSlug != null && taskSlug!.trim().isNotEmpty;

  String get displayTitle {
    if (name.trim().isNotEmpty) return name.trim();
    if (isNamedTask) return taskSlug!;
    final flat = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.isEmpty) return 'scheduled task';
    return flat.length <= 36 ? flat : '${flat.substring(0, 35)}…';
  }

  String get timeString =>
      '${hour.clamp(0, 23).toString().padLeft(2, '0')}:${minute.clamp(0, 59).toString().padLeft(2, '0')}';

  /// Combined local ISO string (`YYYY-MM-DDTHH:MM`) for `UiDateTimePicker`.
  String get dateTimeString => '${date}T$timeString';

  static const weekdayShortNames = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  String scheduleSummary({bool clock24 = true}) {
    final shownTime = _formatTime(hour, minute, clock24: clock24);
    return switch (repeat) {
      ScheduleRepeat.once => 'Once, $date at $shownTime',
      ScheduleRepeat.daily => 'Daily at $shownTime',
      ScheduleRepeat.weekdays => 'Weekdays at $shownTime',
      ScheduleRepeat.weekly => () {
        final day = normalizedWeekdays.isEmpty
            ? ScheduleCalculator.parseIsoDate(date)?.weekday ?? 1
            : normalizedWeekdays.first;
        return 'Weekly on ${weekdayShortNames[day - 1]} at $shownTime';
      }(),
      ScheduleRepeat.monthly =>
        'Monthly on the ${_ordinal(normalizedDayOfMonth)} at $shownTime',
      ScheduleRepeat.customDays => () {
        final days = normalizedWeekdays
            .map((d) => weekdayShortNames[d - 1])
            .join(', ');
        return '${days.isEmpty ? 'Mon' : days} at $shownTime';
      }(),
    };
  }

  String? lastRunSummary({bool clock24 = true}) {
    if (lastRunAtMs == null && lastStatus.isEmpty) return null;
    final stamp = lastRunAtMs == null
        ? ''
        : formatTimestamp(lastRunAtMs!, clock24: clock24);
    final status = lastStatus.isEmpty ? 'ran' : lastStatus;
    final detail = lastResult.trim().isEmpty ? '' : ': ${lastResult.trim()}';
    return [if (stamp.isNotEmpty) stamp, '$status$detail'].join(' · ');
  }

  List<int> get normalizedWeekdays {
    final s = {
      for (final d in weekdays)
        if (d >= 1 && d <= 7) d,
    }.toList()..sort();
    return s;
  }

  int get normalizedDayOfMonth =>
      (dayOfMonth ?? ScheduleCalculator.parseIsoDate(date)?.day ?? 1).clamp(
        1,
        31,
      );

  static const Object _unset = Object();

  ScheduledTask copyWith({
    String? id,
    String? name,
    Object? taskSlug = _unset,
    String? prompt,
    String? date,
    int? hour,
    int? minute,
    ScheduleRepeat? repeat,
    List<int>? weekdays,
    int? dayOfMonth,
    bool? enabled,
    Object? nextRunAtMs = _unset,
    Object? lastRunAtMs = _unset,
    String? lastStatus,
    String? lastResult,
  }) => ScheduledTask(
    id: id ?? this.id,
    name: name ?? this.name,
    taskSlug: taskSlug == _unset ? this.taskSlug : taskSlug as String?,
    prompt: prompt ?? this.prompt,
    date: date ?? this.date,
    hour: hour ?? this.hour,
    minute: minute ?? this.minute,
    repeat: repeat ?? this.repeat,
    weekdays: weekdays ?? this.weekdays,
    dayOfMonth: dayOfMonth ?? this.dayOfMonth,
    enabled: enabled ?? this.enabled,
    nextRunAtMs: nextRunAtMs == _unset ? this.nextRunAtMs : nextRunAtMs as int?,
    lastRunAtMs: lastRunAtMs == _unset ? this.lastRunAtMs : lastRunAtMs as int?,
    lastStatus: lastStatus ?? this.lastStatus,
    lastResult: lastResult ?? this.lastResult,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    if (name.isNotEmpty) 'name': name,
    if (taskSlug != null && taskSlug!.isNotEmpty) 'taskSlug': taskSlug,
    if (prompt.isNotEmpty) 'prompt': prompt,
    'date': date,
    'hour': hour.clamp(0, 23),
    'minute': minute.clamp(0, 59),
    'repeat': repeat.name,
    if (normalizedWeekdays.isNotEmpty) 'weekdays': normalizedWeekdays,
    if (repeat == ScheduleRepeat.monthly) 'dayOfMonth': normalizedDayOfMonth,
    'enabled': enabled,
    if (nextRunAtMs != null) 'nextRunAtMs': nextRunAtMs,
    if (lastRunAtMs != null) 'lastRunAtMs': lastRunAtMs,
    if (lastStatus.isNotEmpty) 'lastStatus': lastStatus,
    if (lastResult.isNotEmpty) 'lastResult': lastResult,
  };

  static ScheduledTask? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final date = raw['date'];
    if (id is! String || id.trim().isEmpty) return null;
    if (date is! String || ScheduleCalculator.parseIsoDate(date) == null) {
      return null;
    }
    final hour = raw['hour'] is num ? (raw['hour'] as num).toInt() : -1;
    final minute = raw['minute'] is num ? (raw['minute'] as num).toInt() : -1;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;

    final repName = raw['repeat'];
    var repeat = ScheduleRepeat.values.firstWhere(
      (r) => r.name == repName,
      orElse: () => ScheduleRepeat.once,
    );
    final rawDays = raw['weekdays'];
    final days = rawDays is List
        ? [
            for (final d in rawDays)
              if (d is num && d.toInt() >= 1 && d.toInt() <= 7) d.toInt(),
          ]
        : const <int>[];
    final normalizedDays = {...days}.toList()..sort();
    // Older weekly schedules could hold multiple days. They are now the
    // explicit multi-day recurrence, without losing any selected weekday.
    if (repeat == ScheduleRepeat.weekly && normalizedDays.length > 1) {
      repeat = ScheduleRepeat.customDays;
    }
    final dayOfMonth = raw['dayOfMonth'] is num
        ? (raw['dayOfMonth'] as num).toInt().clamp(1, 31)
        : ScheduleCalculator.parseIsoDate(date)?.day;
    final slug =
        raw['taskSlug'] is String &&
            (raw['taskSlug'] as String).trim().isNotEmpty
        ? (raw['taskSlug'] as String).trim()
        : null;
    final prompt = raw['prompt'] is String ? raw['prompt'] as String : '';
    if (slug == null && prompt.trim().isEmpty) return null;

    return ScheduledTask(
      id: id.trim(),
      name: raw['name'] is String ? (raw['name'] as String).trim() : '',
      taskSlug: slug,
      prompt: prompt,
      date: date,
      hour: hour,
      minute: minute,
      repeat: repeat,
      weekdays: List.unmodifiable(normalizedDays),
      dayOfMonth: dayOfMonth,
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : true,
      nextRunAtMs: raw['nextRunAtMs'] is num
          ? (raw['nextRunAtMs'] as num).toInt()
          : null,
      lastRunAtMs: raw['lastRunAtMs'] is num
          ? (raw['lastRunAtMs'] as num).toInt()
          : null,
      lastStatus: raw['lastStatus'] is String
          ? raw['lastStatus'] as String
          : '',
      lastResult: raw['lastResult'] is String
          ? raw['lastResult'] as String
          : '',
    );
  }

  static List<ScheduledTask> listFromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <ScheduledTask>[];
    final ids = <String>{};
    for (final item in raw) {
      final parsed = fromJson(item);
      if (parsed != null && ids.add(parsed.id)) {
        out.add(parsed);
      }
    }
    return List.unmodifiable(out);
  }

  static String formatTimestamp(int epochMs, {bool clock24 = true}) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d ${_formatTime(dt.hour, dt.minute, clock24: clock24)}';
  }

  static String _formatTime(int h, int m, {required bool clock24}) {
    final mm = m.toString().padLeft(2, '0');
    if (clock24) return '${h.toString().padLeft(2, '0')}:$mm';
    final period = h >= 12 ? 'PM' : 'AM';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:$mm $period';
  }

  @override
  bool operator ==(Object other) {
    if (other is! ScheduledTask) return false;
    if (id != other.id ||
        name != other.name ||
        taskSlug != other.taskSlug ||
        prompt != other.prompt ||
        date != other.date ||
        hour != other.hour ||
        minute != other.minute ||
        repeat != other.repeat ||
        normalizedDayOfMonth != other.normalizedDayOfMonth ||
        enabled != other.enabled ||
        nextRunAtMs != other.nextRunAtMs ||
        lastRunAtMs != other.lastRunAtMs ||
        lastStatus != other.lastStatus ||
        lastResult != other.lastResult ||
        normalizedWeekdays.length != other.normalizedWeekdays.length) {
      return false;
    }
    final a = normalizedWeekdays, b = other.normalizedWeekdays;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    taskSlug,
    prompt,
    date,
    hour,
    minute,
    repeat,
    normalizedDayOfMonth,
    enabled,
    nextRunAtMs,
    lastRunAtMs,
    lastStatus,
    lastResult,
  );
}

class BootReconcileDecision {
  const BootReconcileDecision({
    required this.task,
    required this.runCatchUpNow,
    required this.markedMissed,
  });

  final ScheduledTask task;
  final bool runCatchUpNow;
  final bool markedMissed;
}

class ScheduleCalculator {
  /// Missed runs `< 1h` late run once at next boot; `>= 1h` late are marked missed.
  static const bootCatchUpWindowMs = 60 * 60 * 1000;

  static int _defaultResolveLocal(
    int year,
    int month,
    int day,
    int hour,
    int minute,
  ) => DateTime(year, month, day, hour, minute).millisecondsSinceEpoch;

  static LocalDateParts _defaultEpochToLocal(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    return (year: dt.year, month: dt.month, day: dt.day, weekday: dt.weekday);
  }

  static LocalDateParts? parseIsoDate(String s) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s.trim());
    if (m == null) return null;
    final y = int.parse(m.group(1)!);
    final mo = int.parse(m.group(2)!);
    final d = int.parse(m.group(3)!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    // Validate calendar day (rejects e.g. Feb 30).
    final check = DateTime.utc(y, mo, d);
    if (check.year != y || check.month != mo || check.day != d) return null;
    return (year: y, month: mo, day: d, weekday: check.weekday);
  }

  static String formatIsoDate(int year, int month, int day) =>
      '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

  /// Pure Gregorian calendar step by [days] without DST drift.
  static LocalDateParts addCalendarDays(
    int year,
    int month,
    int day,
    int days,
  ) {
    final dt = DateTime.utc(year, month, day + days);
    return (year: dt.year, month: dt.month, day: dt.day, weekday: dt.weekday);
  }

  static int _compareDate(LocalDateParts a, LocalDateParts b) {
    if (a.year != b.year) return a.year.compareTo(b.year);
    if (a.month != b.month) return a.month.compareTo(b.month);
    return a.day.compareTo(b.day);
  }

  static bool matchesRepeatDay(
    ScheduledTask task,
    LocalDateParts candidate,
    LocalDateParts anchor,
  ) {
    switch (task.repeat) {
      case ScheduleRepeat.once:
        return _compareDate(candidate, anchor) == 0;
      case ScheduleRepeat.daily:
        return true;
      case ScheduleRepeat.weekdays:
        return candidate.weekday >= DateTime.monday &&
            candidate.weekday <= DateTime.friday;
      case ScheduleRepeat.weekly:
        final allowed = task.normalizedWeekdays;
        if (allowed.isEmpty) return candidate.weekday == anchor.weekday;
        return allowed.contains(candidate.weekday);
      case ScheduleRepeat.monthly:
        return candidate.day ==
            _lastDayOfMonth(
              candidate.year,
              candidate.month,
              task.normalizedDayOfMonth,
            );
      case ScheduleRepeat.customDays:
        final allowed = task.normalizedWeekdays;
        if (allowed.isEmpty) return candidate.weekday == anchor.weekday;
        return allowed.contains(candidate.weekday);
    }
  }

  /// Next epoch millis strictly after [nowMs] when [task] should fire, or null
  /// when disabled or a [ScheduleRepeat.once] timestamp has already passed.
  static int? nextRunAtMs(
    ScheduledTask task, {
    required int nowMs,
    LocalTimeResolver resolveLocal = _defaultResolveLocal,
    EpochToLocalDate epochToLocal = _defaultEpochToLocal,
  }) {
    if (!task.enabled) return null;
    final anchor = parseIsoDate(task.date);
    if (anchor == null) return null;

    if (task.repeat == ScheduleRepeat.once) {
      final at = resolveLocal(
        anchor.year,
        anchor.month,
        anchor.day,
        task.hour,
        task.minute,
      );
      return at > nowMs ? at : null;
    }

    final today = epochToLocal(nowMs);
    // Recurrences deliberately ignore their old date anchor: repeat editors
    // have no date field, and their first run is the next matching time now.
    // Keep a one-day look-back for a local/DST boundary, while the timestamp
    // comparison below remains authoritative.
    final start = today;
    const baseOffset = -1;
    // This reaches a full year ahead, including a monthly 31st through
    // February, while preserving the DST-boundary look-back.
    for (var offset = baseOffset; offset <= 400; offset++) {
      final candidate = addCalendarDays(
        start.year,
        start.month,
        start.day,
        offset,
      );
      if (!matchesRepeatDay(task, candidate, anchor)) continue;
      final candidateMs = resolveLocal(
        candidate.year,
        candidate.month,
        candidate.day,
        task.hour,
        task.minute,
      );
      if (candidateMs > nowMs) return candidateMs;
    }
    return null;
  }

  /// Evaluates a persisted schedule at `BOOT_COMPLETED` against [nowMs]:
  /// - If a pending run was missed while the phone was off and the most recent
  ///   missed occurrence was `< 1h` late, `runCatchUpNow` is true (runs once)
  ///   and `nextRunAtMs` advances to the next future occurrence (or disables a
  ///   `once` schedule after running).
  /// - If `>= 1h` late, marks the task `missed` and schedules the next future
  ///   occurrence (disabling if `once`).
  static BootReconcileDecision reconcileOnBoot(
    ScheduledTask task, {
    required int nowMs,
    int catchUpWindowMs = bootCatchUpWindowMs,
    LocalTimeResolver resolveLocal = _defaultResolveLocal,
    EpochToLocalDate epochToLocal = _defaultEpochToLocal,
  }) {
    if (!task.enabled) {
      return BootReconcileDecision(
        task: task.copyWith(nextRunAtMs: null),
        runCatchUpNow: false,
        markedMissed: false,
      );
    }

    final due = task.nextRunAtMs;
    if (due == null || due > nowMs) {
      final recomputed = nextRunAtMs(
        task,
        nowMs: nowMs,
        resolveLocal: resolveLocal,
        epochToLocal: epochToLocal,
      );
      return BootReconcileDecision(
        task: task.copyWith(
          nextRunAtMs: recomputed,
          enabled: recomputed == null && task.repeat == ScheduleRepeat.once
              ? false
              : task.enabled,
        ),
        runCatchUpNow: false,
        markedMissed: false,
      );
    }

    // `due <= nowMs`: find the most recent scheduled occurrence `<= nowMs`
    // starting from `due` (in case the phone was off across multiple days).
    var latestDue = due;
    if (task.repeat != ScheduleRepeat.once) {
      var probe = due;
      for (var guard = 0; guard < 400; guard++) {
        final afterProbe = nextRunAtMs(
          task,
          nowMs: probe,
          resolveLocal: resolveLocal,
          epochToLocal: epochToLocal,
        );
        if (afterProbe == null || afterProbe > nowMs) break;
        latestDue = afterProbe;
        probe = afterProbe;
      }
    }

    final lateMs = nowMs - latestDue;
    final futureNext = task.repeat == ScheduleRepeat.once
        ? null
        : nextRunAtMs(
            task,
            nowMs: nowMs,
            resolveLocal: resolveLocal,
            epochToLocal: epochToLocal,
          );

    if (lateMs < catchUpWindowMs) {
      return BootReconcileDecision(
        task: task.copyWith(
          nextRunAtMs: futureNext,
          enabled: task.repeat == ScheduleRepeat.once ? false : true,
        ),
        runCatchUpNow: true,
        markedMissed: false,
      );
    }

    return BootReconcileDecision(
      task: task.copyWith(
        nextRunAtMs: futureNext,
        enabled: task.repeat == ScheduleRepeat.once ? false : true,
        lastRunAtMs: latestDue,
        lastStatus: 'missed',
        lastResult: 'missed while phone was off',
      ),
      runCatchUpNow: false,
      markedMissed: true,
    );
  }

  static int _lastDayOfMonth(int year, int month, int wantedDay) {
    final last = DateTime.utc(year, month + 1, 0).day;
    return wantedDay.clamp(1, last);
  }
}

String _ordinal(int value) {
  final mod100 = value % 100;
  final suffix = mod100 >= 11 && mod100 <= 13
      ? 'th'
      : switch (value % 10) {
          1 => 'st',
          2 => 'nd',
          3 => 'rd',
          _ => 'th',
        };
  return '$value$suffix';
}
