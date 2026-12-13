import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/canvas_history.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/home_history.dart';
import 'package:terminal_launcher/ui/blob_content.dart';
import 'package:terminal_launcher/ui/home_feed.dart';

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('home-history-test-');
  });
  tearDown(() => dir.delete(recursive: true));

  test(
    'the home log comes back after a restart: lines, kinds, times',
    () async {
      final store = HomeHistoryStore('${dir.path}/home-history/log.json');
      final first = LogLine('“what time is it”', LineKind.command);
      final second = LogLine('ls', LineKind.command);
      stampLogLine(first, DateTime(2026, 12, 13, 10, 0, 0, 0, 123));
      stampLogLine(second, DateTime(2026, 12, 13, 10, 5));
      final reply = 'It is ten.\n\nA second paragraph\nwith lines.';
      await store.save([
        LogLine('setting up'),
        first,
        LogLine('  › Bash: date', LineKind.command),
        LogLine(reply),
        second,
        LogLine('no such file', LineKind.error),
      ]);

      final restored = await HomeHistoryStore(store.path).load();
      expect(restored.map((l) => l.text), [
        'setting up',
        '“what time is it”',
        '  › Bash: date',
        reply,
        'ls',
        'no such file',
      ]);
      expect(restored.map((l) => l.kind), [
        LineKind.output,
        LineKind.command,
        LineKind.command,
        LineKind.output,
        LineKind.command,
        LineKind.error,
      ]);
      expect(
        logLineTime(restored[1]),
        DateTime(2026, 12, 13, 10, 0, 0, 0, 123),
      );
      expect(logLineTime(restored[4]), DateTime(2026, 12, 13, 10, 5));
      // The history shows them as before: the full reply in its entry.
      final entries = feedEntries(restored).where((e) => e.command != null);
      expect(entries.first.output.map((l) => l.text), [
        '  › Bash: date',
        reply,
      ]);
      expect(entries.last.failed, isTrue);
    },
  );

  test('the saved log keeps the last hundred entries', () async {
    final store = HomeHistoryStore('${dir.path}/log.json');
    await store.save([
      for (var i = 0; i < 130; i++) ...[
        LogLine('cmd $i', LineKind.command),
        LogLine('out $i'),
      ],
    ]);
    final restored = await store.load();
    final commands = restored.where((l) => l.kind == LineKind.command);
    expect(commands, hasLength(HomeHistoryStore.maxEntries));
    expect(restored.first.text, 'cmd 30');
    expect(restored.last.text, 'out 129');
  });

  test('a missing or broken file is an empty history', () async {
    expect(await HomeHistoryStore('${dir.path}/none.json').load(), isEmpty);
    final bad = File('${dir.path}/bad.json')..writeAsStringSync('{nope');
    expect(await HomeHistoryStore(bad.path).load(), isEmpty);
  });

  test('a canvas keeps its place among restored entries, by time', () async {
    final a = LogLine('“first”', LineKind.command);
    final b = LogLine('“second”', LineKind.command);
    stampLogLine(a, DateTime(2026, 12, 13, 9));
    stampLogLine(b, DateTime(2026, 12, 13, 9, 1));
    final canvas = CanvasHistoryEntry(
      events: const ['agentShow:{}'],
      title: 'Chart',
      time: DateTime(2026, 12, 13, 9, 0, 30),
      after: a,
      afterTime: logLineTime(a),
    );
    // Saved and loaded (a restart): the lines and the canvas are new objects.
    final logStore = HomeHistoryStore('${dir.path}/log.json');
    await logStore.save([a, LogLine('one'), b, LogLine('two')]);
    final lines = await logStore.load();
    final canvasStore = CanvasHistoryStore('${dir.path}/canvases.json');
    await canvasStore.save([canvas]);
    final canvases = await canvasStore.load();
    expect(canvases.single.after, isNull);
    expect(
      jsonDecode(File(canvasStore.path).readAsStringSync())['entries'][0],
      containsPair('afterTime', isA<String>()),
    );

    final items = historyItems(feedEntries(lines), canvases);
    expect(
      [
        for (final item in items)
          switch (item) {
            HistoryEntryItem(:final entry) => entry.command!.text,
            HistoryCanvasItem(:final canvas) => canvas.title,
          },
      ],
      ['“first”', 'Chart', '“second”'],
    );
  });

  test('trimHomeLog keeps lines before the first entry when under cap', () {
    final log = [LogLine('note'), LogLine('x', LineKind.command)];
    expect(trimHomeLog(log), same(log));
    expect(trimHomeLog(log, lines: 1).single.text, 'x');
  });

  test(
    'a notice logged on the next start does not join the last entry',
    () async {
      final store = HomeHistoryStore('${dir.path}/log.json');
      final ask = LogLine('“zeta”', LineKind.command);
      // Run 1: an answered question. Run 2 starts with an error notice.
      await store.save([ask, LogLine('answer')]);
      final restored = await store.load();
      final run2 = [
        ...restored,
        runStart,
        LogLine('not logged in', LineKind.error),
      ];
      var entries = feedEntries(run2);
      expect(entries.first.command!.text, '“zeta”');
      expect(entries.first.failed, isFalse);
      expect(entries.last.command, isNull);
      // The boundary is saved too: after another restart it still holds.
      await store.save(run2);
      entries = feedEntries(await store.load());
      expect(entries.first.failed, isFalse);
      expect(entries.last.output.single.text, 'not logged in');
      expect(
        jsonDecode(File(store.path).readAsStringSync())['lines'],
        contains(equals({'run': true})),
      );
    },
  );
}
