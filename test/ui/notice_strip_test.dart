import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/core/canvas_history.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/home_history.dart';
import 'package:terminal_launcher/core/home_notices.dart';
import 'package:terminal_launcher/core/update_check.dart';
import 'package:terminal_launcher/ui/blob_content.dart';
import 'package:terminal_launcher/ui/home_feed.dart';
import 'package:terminal_launcher/ui/notice_strip.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';

import 'fake_shell.dart';

/// Notices saved by an earlier run (file IO doesn't finish in widget tests).
class _MemNotices extends HomeNoticeStore {
  _MemNotices(this.saved) : super('unused');
  final List<HomeNotice> saved;
  List<HomeNotice>? last;

  @override
  Future<List<HomeNotice>> load() async => saved;

  @override
  Future<void> save(List<HomeNotice> notices) async =>
      last = [for (final n in notices) HomeNotice.fromJson(n.toJson())!];
}

class _MemLog extends HomeHistoryStore {
  _MemLog(this.saved) : super('unused');
  final List<LogLine> saved;
  List<LogLine>? last;

  @override
  Future<List<LogLine>> load() async => saved;

  @override
  Future<void> save(List<LogLine> lines) async => last = lines;
}

class _NoCanvases extends CanvasHistoryStore {
  _NoCanvases() : super('unused');
  @override
  Future<List<CanvasHistoryEntry>> load() async => const [];
  @override
  Future<void> save(List<CanvasHistoryEntry> entries) async {}
}

/// Android's self-update, faked: 1.10.56 is out, this build is 1.10.50.
class _Updates implements SelfUpdatePlatform {
  bool newer = true;
  int installs = 0;
  @override
  Future<Map<String, Object?>> updateInstallInfo() async => {
    'version': '1.10.50',
    'freshInstall': false,
  };
  @override
  Future<Map<String, Object?>?> updateCheck() async => {
    'current': '1.10.50',
    'latest': newer ? '1.10.56' : '1.10.50',
    'apkUrl': 'https://example.invalid/tl.apk',
  };
  @override
  Future<String> updateInstall() async {
    installs++;
    return 'downloading 1.10.56...';
  }

  @override
  Future<String?> updateNotes(String version) async => null;
  @override
  Future<String?> markdownCanvasEvent(String title, String markdown) async =>
      null;
}

HomeNotice _notice(
  String id, {
  String? title,
  DateTime? at,
  DateTime? historyAt,
  HomeNoticeKind kind = HomeNoticeKind.inbox,
}) => HomeNotice(
  id: id,
  kind: kind,
  title: title ?? 'notice $id',
  body: 'the text of $id',
  createdAt: at ?? DateTime(2026, 12, 19, 14, 6),
  historyAt: historyAt,
);

Widget _app(Widget child) => UiApp(theme: UiThemeName.dark, home: child);

void main() {
  final now = DateTime(2026, 12, 19, 17);

  testWidgets('no notices: nothing shows', (tester) async {
    await tester.pumpWidget(_app(NoticeStrip(notices: const [], now: now)));
    expect(find.byKey(const ValueKey('notice-strip')), findsNothing);
  });

  testWidgets('three rows tall at most, then it scrolls', (tester) async {
    final notices = [for (var i = 0; i < 5; i++) _notice('n$i')];
    await tester.pumpWidget(
      _app(
        Center(
          child: NoticeStrip(notices: notices, now: now),
        ),
      ),
    );
    final strip = tester.getSize(find.byKey(const ValueKey('notice-strip')));
    expect(strip.height, closeTo(3 * noticeRowHeight + 8, 0.5));
    expect(find.text('notice n0'), findsOneWidget);
    expect(find.text('notice n4'), findsNothing);
    await tester.drag(
      find.byKey(const ValueKey('notice-strip-list')),
      const Offset(0, -200),
    );
    await tester.pump();
    expect(find.text('notice n4'), findsOneWidget);
    // Each row has its time.
    expect(find.text('14:06'), findsWidgets);
  });

  testWidgets('tap gives the row\'s place; a swipe dismisses', (tester) async {
    HomeNotice? opened;
    Rect? from;
    HomeNotice? dismissed;
    await tester.pumpWidget(
      _app(
        Center(
          child: NoticeStrip(
            notices: [_notice('a'), _notice('b')],
            now: now,
            onOpen: (n, r) {
              opened = n;
              from = r;
            },
            onDismiss: (n) => dismissed = n,
          ),
        ),
      ),
    );
    await tester.tap(find.text('notice a'));
    expect(opened?.id, 'a');
    expect(from!.height, noticeRowHeight);
    await tester.drag(find.text('notice b'), const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(dismissed?.id, 'b');
  });

  Future<
    ({
      _MemNotices notices,
      _MemLog log,
      State<TerminalShell> state,
      FakeShell shell,
    })
  >
  pumpShell(
    WidgetTester tester, {
    List<HomeNotice> notices = const [],
    List<LogLine> log = const [],
    UpdateChecker? updates,
  }) async {
    final shell = FakeShell();
    addTearDown(shell.dispose);
    final noticeStore = _MemNotices(notices);
    final logStore = _MemLog(log);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        TerminalShell(
          shell: shell,
          homeNoticeStore: noticeStore,
          homeHistoryStore: logStore,
          canvasHistoryStore: _NoCanvases(),
          updates: updates,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return (
      notices: noticeStore,
      log: logStore,
      state: tester.state<State<TerminalShell>>(find.byType(TerminalShell)),
      shell: shell,
    );
  }

  testWidgets(
    'a notice flies into the rail and opens its history entry, for good',
    (tester) async {
      // An inbox turn from before: its line, and the notice linked to it.
      final at = DateTime(2026, 12, 19, 14, 6, 0, 0, 321);
      final line = LogLine('[inbox · pc] Test FYI', LineKind.command);
      stampLogLine(line, at);
      final s = await pumpShell(
        tester,
        log: [line, const LogLine('relayed it')],
        notices: [
          _notice('inbox-1', title: 'pc: Test FYI', at: at, historyAt: at),
          HomeNotice(
            id: 'seen',
            kind: HomeNoticeKind.inbox,
            title: 'already read',
            createdAt: DateTime(2026, 12, 18),
            opened: true,
          ),
        ],
      );
      expect(find.byKey(const ValueKey('notice-strip')), findsOneWidget);
      expect(find.text('pc: Test FYI'), findsOneWidget);
      expect(find.text('already read'), findsNothing);
      expect(s.shell.notices, isNotNull);

      await tester.tap(find.text('pc: Test FYI'));
      await tester.pump();
      // In flight: the strip is gone and the row is on its way to the rail.
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('notice-flight')), findsOneWidget);
      final mid = tester.getRect(find.byKey(const ValueKey('notice-flight')));
      final rail = tester.getRect(find.byKey(const ValueKey('rail-tab')));
      expect(mid.center.dy, lessThan(rail.center.dy));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('notice-flight')), findsNothing);
      expect(find.byKey(const ValueKey('notice-strip')), findsNothing);

      // The history is open on that entry.
      expect(find.byKey(const ValueKey('blob-full-entry')), findsOneWidget);
      expect(find.textContaining('relayed it'), findsWidgets);
      expect(
        s.notices.last!.firstWhere((n) => n.id == 'inbox-1').opened,
        isTrue,
      );

      // Back to the list: the entry is there with its time.
      final nav = tester.state<HistoryBlobNavigatorState>(
        find.byType(HistoryBlobNavigator),
      );
      nav.back();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-row-time')), findsOneWidget);
      expect(find.text(historyTimeLabel(at, DateTime.now())), findsWidgets);
    },
  );

  testWidgets(
    'a notice with no entry becomes one; a swiped one too, unopened',
    (tester) async {
      final s = await pumpShell(
        tester,
        notices: [
          _notice(
            'sched',
            kind: HomeNoticeKind.scheduled,
            title: 'morning brief',
            at: DateTime(2026, 12, 19, 8),
          ),
          _notice('gone', title: 'swipe me', at: DateTime(2026, 12, 19, 9)),
        ],
      );
      await tester.drag(find.text('swipe me'), const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(find.text('swipe me'), findsNothing);
      expect(find.byKey(const ValueKey('blob-history')), findsNothing);

      await tester.tap(find.text('morning brief'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('notice-strip')), findsNothing);
      expect(find.byKey(const ValueKey('blob-full-entry')), findsOneWidget);
      expect(find.textContaining('the text of sched'), findsWidgets);

      // Both are entries of the saved home log now, with their times.
      await tester.pump(const Duration(seconds: 1));
      final entries = feedEntries(s.log.last!);
      final byLine = {
        for (final e in entries) e.command!.text: logLineTime(e.command),
      };
      expect(byLine['[inbox] swipe me'], DateTime(2026, 12, 19, 9));
      expect(byLine['[scheduled] morning brief'], DateTime(2026, 12, 19, 8));
      // Saved as read, linked to their entries (no second copy on a reopen).
      final saved = {for (final n in s.notices.last!) n.id: n};
      expect(saved['gone']!.opened, isTrue);
      expect(saved['sched']!.historyAt, DateTime(2026, 12, 19, 8));
    },
  );

  testWidgets('a notice added while home shows the strip', (tester) async {
    final s = await pumpShell(tester);
    expect(find.byKey(const ValueKey('notice-strip')), findsNothing);
    s.shell.notices!.add(_notice('live', title: 'just in'));
    await tester.pumpAndSettle();
    expect(find.text('just in'), findsOneWidget);
    s.shell.notices!.markAllOpened();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-strip')), findsNothing);
  });

  testWidgets('an update shows in the strip; a tap installs, not the history', (
    tester,
  ) async {
    final platform = _Updates();
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('tl-update'),
    );
    addTearDown(() => dir!.delete(recursive: true));
    final updates = UpdateChecker(
      platform: platform,
      statePath: '${dir!.path}/state.json',
    );
    final s = await pumpShell(tester, updates: updates);
    await tester.runAsync(updates.check);
    await tester.pumpAndSettle();
    expect(find.text('Update available: 1.10.56'), findsOneWidget);
    // The same version again: still one row.
    await tester.runAsync(updates.check);
    await tester.pumpAndSettle();
    expect(find.text('Update available: 1.10.56'), findsOneWidget);

    await tester.tap(find.text('Update available: 1.10.56'));
    await tester.pumpAndSettle();
    expect(platform.installs, 1);
    expect(find.byKey(const ValueKey('notice-strip')), findsNothing);
    expect(find.byKey(const ValueKey('blob-full-entry')), findsNothing);
    expect(find.byKey(const ValueKey('blob-history')), findsNothing);
    expect(s.notices.last!.single.opened, isTrue);

    // A check that finds none: the notice is gone, read or not.
    platform.newer = false;
    await tester.runAsync(updates.check);
    await tester.pumpAndSettle();
    expect(s.shell.notices!.all, isEmpty);
  });

  testWidgets('a saved update notice for the running version is dropped', (
    tester,
  ) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('tl-update'),
    );
    addTearDown(() => dir!.delete(recursive: true));
    final s = await pumpShell(
      tester,
      notices: [
        _notice(
          'update-1.10.50',
          kind: HomeNoticeKind.update,
          title: 'Update available: 1.10.50',
        ),
        _notice(
          'update-1.10.51',
          kind: HomeNoticeKind.update,
          title: 'Update available: 1.10.51',
        ),
      ],
      updates: UpdateChecker(
        platform: _Updates(),
        statePath: '${dir!.path}/state.json',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Update available: 1.10.50'), findsNothing);
    // Newer than this build, not checked yet this run: kept, and tapping it installs.
    expect(find.text('Update available: 1.10.51'), findsOneWidget);
    expect(s.shell.notices!.byId('update-1.10.51')!.onOpen, isNotNull);
  });
}
