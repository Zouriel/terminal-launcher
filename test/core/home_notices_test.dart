import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/home_history.dart';
import 'package:terminal_launcher/core/home_notices.dart';
import 'package:terminal_launcher/engine/file_store.dart';
import 'package:terminal_launcher/engine/shell.dart';
import 'package:terminal_launcher/ui/blob_content.dart' show historyEntryTime;
import 'package:terminal_launcher/ui/home_feed.dart';

import '../engine/shell_test.dart' show FakePlatform;

void main() {
  group('historyTimeLabel', () {
    final now = DateTime(2026, 12, 19, 17, 30);

    test('today: the time only, 24 h', () {
      expect(historyTimeLabel(DateTime(2026, 12, 19, 14, 6), now), '14:06');
      expect(historyTimeLabel(DateTime(2026, 12, 19, 0, 0), now), '00:00');
      expect(historyTimeLabel(DateTime(2026, 12, 19, 23, 59), now), '23:59');
    });

    test('earlier this year: day and month', () {
      expect(
        historyTimeLabel(DateTime(2026, 12, 17, 14, 6), now),
        '17 Dec 14:06',
      );
      expect(
        historyTimeLabel(DateTime(2026, 12, 18, 23, 59), now),
        '18 Dec 23:59',
      );
      expect(historyTimeLabel(DateTime(2026, 1, 3, 9, 5), now), '3 Jan 09:05');
    });

    test('an earlier year: with the year', () {
      expect(
        historyTimeLabel(DateTime(2025, 12, 17, 14, 6), now),
        '17 Dec 2025 14:06',
      );
    });

    test('a UTC time shows in local time', () {
      final local = DateTime(2026, 12, 19, 8, 15);
      expect(historyTimeLabel(local.toUtc(), now), '08:15');
    });
  });

  group('history entry times', () {
    test('a saved entry keeps its time; an old one without has none', () async {
      final dir = Directory.systemTemp.createTempSync('home-history');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/log.json';
      File(path).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'lines': [
            {'text': 'old one', 'kind': 'command'},
            {'text': 'old answer', 'kind': 'output'},
            {
              'text': 'new one',
              'kind': 'command',
              'time': DateTime(2026, 12, 17, 14, 6).toIso8601String(),
            },
          ],
        }),
      );
      final lines = await HomeHistoryStore(path).load();
      final entries = feedEntries(lines);
      final now = DateTime(2026, 12, 19, 12);
      expect(historyEntryTime(entries[0], now), isNull);
      expect(historyEntryTime(entries[1], now), '17 Dec 14:06');
    });
  });

  group('HomeNotices', () {
    HomeNotice notice(String id, {DateTime? at, HomeNoticeKind? kind}) =>
        HomeNotice(
          id: id,
          kind: kind ?? HomeNoticeKind.inbox,
          title: 'title $id',
          body: 'body $id',
          createdAt: at ?? DateTime(2026, 12, 19, 10),
        );

    test('new ones on top; opened ones leave the strip', () {
      final n = HomeNotices();
      var changes = 0;
      n.addListener(() => changes++);
      n.add(notice('a'));
      n.add(notice('b'));
      expect([for (final x in n.unopened) x.id], ['b', 'a']);
      n.markOpened('b');
      expect([for (final x in n.unopened) x.id], ['a']);
      expect(n.all.length, 2);
      expect(changes, 3);
      expect(n.markAllOpened(), 1);
      expect(n.unopened, isEmpty);
    });

    test('the same id replaces it and stays read', () {
      final n = HomeNotices()..add(notice('u', kind: HomeNoticeKind.update));
      n.markOpened('u', historyAt: DateTime(2026, 12, 19, 9));
      var opened = 0;
      n.add(
        HomeNotice(
          id: 'u',
          kind: HomeNoticeKind.update,
          title: 'again',
          onOpen: () => opened++,
        ),
      );
      expect(n.all.single.title, 'again');
      expect(n.all.single.opened, isTrue);
      expect(n.all.single.historyAt, DateTime(2026, 12, 19, 9));
      n.all.single.onOpen!();
      expect(opened, 1);
      n.remove('u');
      expect(n.all, isEmpty);
    });

    test('keeps at most maxNotices, dropping read ones first', () {
      final n = HomeNotices();
      n.add(notice('keep-unread'));
      for (var i = 0; i < HomeNotices.maxNotices; i++) {
        n.add(notice('r$i'));
        n.markOpened('r$i');
      }
      expect(n.all.length, HomeNotices.maxNotices);
      expect(n.byId('keep-unread'), isNotNull);
      expect(n.byId('r0'), isNull);
    });

    test('persist across restarts, with what was read', () async {
      final dir = Directory.systemTemp.createTempSync('home-notices');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/notices/notices.json';
      final first = HomeNotices(store: HomeNoticeStore(path));
      await first.load();
      first.add(notice('a', at: DateTime(2026, 12, 19, 9)));
      first.add(
        HomeNotice(
          id: 'b',
          kind: HomeNoticeKind.scheduled,
          title: 'morning brief',
          body: 'done',
          createdAt: DateTime(2026, 12, 19, 10),
          historyAt: DateTime(2026, 12, 19, 9, 59, 30, 0, 123),
        ),
      );
      first.markOpened('a');
      await first.save();

      final second = HomeNotices(store: HomeNoticeStore(path));
      await second.load();
      expect([for (final x in second.all) x.id], ['b', 'a']);
      expect([for (final x in second.unopened) x.id], ['b']);
      final b = second.byId('b')!;
      expect(b.kind, HomeNoticeKind.scheduled);
      expect(b.body, 'done');
      expect(
        b.historyAt!.microsecondsSinceEpoch,
        DateTime(2026, 12, 19, 9, 59, 30, 0, 123).microsecondsSinceEpoch,
      );
      expect(second.byId('a')!.opened, isTrue);
    });

    test('ones added before the file is read stay on top of it', () async {
      final dir = Directory.systemTemp.createTempSync('home-notices');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/notices.json';
      await HomeNoticeStore(path).save([notice('old', at: DateTime(2026, 1, 1))]);
      final n = HomeNotices(store: HomeNoticeStore(path));
      n.add(notice('new', at: DateTime(2026, 12, 19)));
      await n.load();
      expect([for (final x in n.unopened) x.id], ['new', 'old']);
      await n.save();
      final again = await HomeNoticeStore(path).load();
      expect([for (final x in again) x.id], ['new', 'old']);
    });

    test('a broken or missing file is no notices', () async {
      final dir = Directory.systemTemp.createTempSync('home-notices');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(await HomeNoticeStore('${dir.path}/none.json').load(), isEmpty);
      File('${dir.path}/bad.json').writeAsStringSync('{nope');
      expect(await HomeNoticeStore('${dir.path}/bad.json').load(), isEmpty);
      expect(HomeNotice.fromJson({'id': 'x'}), isNull);
      expect(
        HomeNotice.fromJson({
          'id': 'x',
          'title': 't',
          'kind': 'from-the-future',
          'createdAt': DateTime(2026).toIso8601String(),
        })!.kind,
        HomeNoticeKind.other,
      );
    });

    test('a notice with no entry yet has a history line of its own', () {
      expect(notice('s', kind: HomeNoticeKind.scheduled).historyLine,
          '[scheduled] title s');
    });
  });

  group('notices command', () {
    test('lists the new ones and clears them', () async {
      final shell = Shell(platform: FakePlatform(), store: MemoryFileStore());
      await shell.init();
      expect((await shell.run('notices')).lines.single.kind, LineKind.error);
      final n = HomeNotices();
      shell.notices = n;
      expect((await shell.run('notices')).lines.single.text, 'no new notices');
      n.add(
        HomeNotice(
          id: 'a',
          kind: HomeNoticeKind.inbox,
          title: 'pc: Test FYI',
          createdAt: DateTime.now(),
        ),
      );
      final listed = await shell.run('notices');
      expect(listed.lines.single.text, contains('inbox'));
      expect(listed.lines.single.text, contains('pc: Test FYI'));
      expect(
        (await shell.run('notices clear')).lines.single.text,
        'cleared 1 notice',
      );
      expect(n.unopened, isEmpty);
      expect((await shell.run('notices nope')).lines.single.kind, LineKind.error);
    });
  });
}
