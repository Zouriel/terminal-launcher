import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/scheduled_task.dart';

void main() {
  int utc(int y, int m, int d, int h, int minute) =>
      DateTime.utc(y, m, d, h, minute).millisecondsSinceEpoch;
  LocalDateParts local(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    return (year: d.year, month: d.month, day: d.day, weekday: d.weekday);
  }

  ScheduledTask task(ScheduleRepeat repeat, {List<int> days = const []}) =>
      ScheduledTask(
        id: 'a',
        prompt: 'work',
        date: '2026-03-06',
        hour: 9,
        minute: 0,
        repeat: repeat,
        weekdays: days,
      );

  test('next run handles once, daily, weekdays and selected weekly days', () {
    final now = utc(2026, 3, 6, 10, 0); // Friday
    expect(
      ScheduleCalculator.nextRunAtMs(
        task(ScheduleRepeat.once),
        nowMs: now,
        resolveLocal: utc,
        epochToLocal: local,
      ),
      isNull,
    );
    expect(
      ScheduleCalculator.nextRunAtMs(
        task(ScheduleRepeat.daily),
        nowMs: now,
        resolveLocal: utc,
        epochToLocal: local,
      ),
      utc(2026, 3, 7, 9, 0),
    );
    expect(
      ScheduleCalculator.nextRunAtMs(
        task(ScheduleRepeat.weekdays),
        nowMs: now,
        resolveLocal: utc,
        epochToLocal: local,
      ),
      utc(2026, 3, 9, 9, 0),
    );
    expect(
      ScheduleCalculator.nextRunAtMs(
        task(ScheduleRepeat.weekly, days: [2, 5]),
        nowMs: now,
        resolveLocal: utc,
        epochToLocal: local,
      ),
      utc(2026, 3, 10, 9, 0),
    );
  });

  test(
    'boot reconciliation catches up under one hour and marks older work missed',
    () {
      final due = utc(2026, 3, 6, 9, 0);
      final base = task(ScheduleRepeat.once).copyWith(nextRunAtMs: due);
      final catchup = ScheduleCalculator.reconcileOnBoot(
        base,
        nowMs: due + 30 * 60 * 1000,
        resolveLocal: utc,
        epochToLocal: local,
      );
      expect(catchup.runCatchUpNow, isTrue);
      final missed = ScheduleCalculator.reconcileOnBoot(
        base,
        nowMs: due + 60 * 60 * 1000,
        resolveLocal: utc,
        epochToLocal: local,
      );
      expect(missed.markedMissed, isTrue);
      expect(missed.task.lastStatus, 'missed');
    },
  );

  test('monthly uses last day in short months and handles leap February', () {
    final monthly = task(ScheduleRepeat.monthly)
        .copyWith(date: '2026-01-31', dayOfMonth: 31);
    expect(
      ScheduleCalculator.nextRunAtMs(
        monthly,
        nowMs: utc(2026, 2, 27, 12, 0),
        resolveLocal: utc,
        epochToLocal: local,
      ),
      utc(2026, 2, 28, 9, 0),
    );
    expect(
      ScheduleCalculator.nextRunAtMs(
        monthly.copyWith(date: '2028-01-31'),
        nowMs: utc(2028, 2, 28, 12, 0),
        resolveLocal: utc,
        epochToLocal: local,
      ),
      utc(2028, 2, 29, 9, 0),
    );
  });

  test('monthly keeps a wall-clock time through a DST resolver', () {
    // The resolver is intentionally a wall-clock authority (as Android's
    // ZonedDateTime is); the calculator never adds 24 hours to an instant.
    final calls = <String>[];
    final result = ScheduleCalculator.nextRunAtMs(
      task(ScheduleRepeat.monthly).copyWith(dayOfMonth: 8),
      nowMs: utc(2026, 3, 7, 12, 0),
      resolveLocal: (y, m, d, h, min) {
        calls.add('$y-$m-$d $h:$min');
        return utc(y, m, d, h, min) + (d >= 8 ? 60 * 60 * 1000 : 0);
      },
      epochToLocal: local,
    );
    expect(result, utc(2026, 3, 8, 10, 0));
    expect(calls, contains('2026-3-8 9:0'));
  });

  test('custom days and legacy multi-day weekly JSON retain every weekday', () {
    final custom = task(ScheduleRepeat.customDays, days: [1, 3, 5]);
    expect(
      ScheduleCalculator.nextRunAtMs(
        custom,
        nowMs: utc(2026, 3, 6, 10, 0),
        resolveLocal: utc,
        epochToLocal: local,
      ),
      utc(2026, 3, 9, 9, 0),
    );
    final migrated = ScheduledTask.fromJson({
      ...task(ScheduleRepeat.weekly, days: [1, 3, 5]).toJson(),
      'repeat': 'weekly',
    })!;
    expect(migrated.repeat, ScheduleRepeat.customDays);
    expect(migrated.normalizedWeekdays, [1, 3, 5]);
    expect(migrated.toJson()['repeat'], 'customDays');
  });

  test('weekly remains one selected weekday', () {
    final weekly = task(ScheduleRepeat.weekly, days: [2]);
    expect(weekly.scheduleSummary(), 'Weekly on Tue at 09:00');
    expect(
      ScheduleCalculator.nextRunAtMs(
        weekly,
        nowMs: utc(2026, 3, 6, 10, 0),
        resolveLocal: utc,
        epochToLocal: local,
      ),
      utc(2026, 3, 10, 9, 0),
    );
  });

  test('legacy task value overrides are ignored', () {
    final parsed = ScheduledTask.fromJson({
      ...task(ScheduleRepeat.once).toJson(),
      'taskValues': {'amount': '300'},
    });
    expect(parsed, isNotNull);
    expect(parsed!.toJson().containsKey('taskValues'), isFalse);
  });
}
