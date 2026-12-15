import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/shell_test.dart' show FakePlatform;

import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/canvas_history.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/home_history.dart';
import 'package:terminal_launcher/ui/blob_content.dart';
import 'package:terminal_launcher/ui/home_feed.dart';
import 'package:terminal_launcher/ui/rail.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';

import 'fake_shell.dart';

/// The platform with the over-app card: records what Flutter asks it to show.
class _PillPlatform extends FakePlatform implements OverAppPillPlatform {
  final historyRows = <List<Map<String, Object?>>>[];
  final canvases = <(List<String>, String)>[];
  final texts = <Map<String, Object?>>[];
  final updates = <Map<String, Object?>>[];

  /// The card still shows the live entry (false: closed or another row).
  bool liveShown = true;

  @override
  Future<bool> pillHistory(List<Map<String, Object?>> rows) async {
    historyRows.add(rows);
    return true;
  }

  @override
  Future<bool> pillShowCanvas(List<String> events, String title) async {
    canvases.add((events, title));
    return true;
  }

  @override
  Future<bool> pillShowText({
    required String title,
    required String text,
    bool mono = true,
    bool detail = false,
    bool reply = false,
    bool live = false,
  }) async {
    texts.add({
      'title': title,
      'text': text,
      'mono': mono,
      'detail': detail,
      'reply': reply,
      'live': live,
    });
    return true;
  }

  @override
  Future<bool> pillUpdateText({
    required String title,
    required String text,
    bool mono = true,
    bool live = true,
  }) async {
    if (!liveShown) return false;
    updates.add({'title': title, 'text': text, 'live': live});
    return true;
  }

  final rowUpdates = <List<Map<String, Object?>>>[];

  @override
  Future<bool> pillHistoryRows(List<Map<String, Object?>> rows) async {
    rowUpdates.add(rows);
    return true;
  }
}

/// The over-app card platform that is also the voice button's: records the
/// pill states Flutter sends.
class _VoicePillPlatform extends _PillPlatform implements VoiceTriggerPlatform {
  final pills = <Map<String, Object?>>[];

  @override
  Future<void> setVoiceTrigger(bool on) async {}

  @override
  Future<void> voiceActive(bool on) async {}

  @override
  Future<bool> voicePill(Map<String, Object?> state) async {
    pills.add(state);
    return true;
  }
}

/// Keeps what the launcher saves (file IO doesn't finish in widget tests).
class _MemStore extends CanvasHistoryStore {
  _MemStore() : super('unused');
  List<CanvasHistoryEntry> last = const [];

  @override
  Future<List<CanvasHistoryEntry>> load() async => const [];

  @override
  Future<void> save(List<CanvasHistoryEntry> entries) async => last = entries;
}

/// Canvases an earlier run saved.
class _LoadedStore extends CanvasHistoryStore {
  _LoadedStore(this.saved) : super('unused');
  final List<CanvasHistoryEntry> saved;

  @override
  Future<List<CanvasHistoryEntry>> load() async => saved;

  @override
  Future<void> save(List<CanvasHistoryEntry> entries) async {}
}

/// A home log saved by an earlier run (file IO doesn't finish in widget tests).
class _MemLog extends HomeHistoryStore {
  _MemLog(this.saved) : super('unused');
  final List<LogLine> saved;
  List<LogLine>? last;

  @override
  Future<List<LogLine>> load() async => saved;

  @override
  Future<void> save(List<LogLine> lines) async => last = lines;
}

String _show(String title, String text) =>
    'agentShow:${jsonEncode({
      'v': 2,
      'title': title,
      'blocks': [
        {
          'id': title,
          'type': 'text',
          'nodes': [
            {
              't': 'p',
              'runs': [
                {'text': text},
              ],
            },
          ],
        },
      ],
    })}';

void main() {
  group('history rows', () {
    CanvasHistoryEntry canvas(String title, int s, {LogLine? after}) =>
        CanvasHistoryEntry(
          events: [_show(title, title)],
          title: title,
          time: DateTime(2026, 1, 1, 0, 0, s),
          after: after,
        );

    test(
      'canvases are listed oldest first, each after the line it followed',
      () {
        const ls = LogLine('ls', LineKind.command);
        const pwd = LogLine('pwd', LineKind.command);
        final entries = [
          FeedEntry(ls, const [LogLine('a')]),
          FeedEntry(pwd, const [LogLine('/root')]),
        ];
        // Newest first, as the store keeps them.
        final canvases = [
          canvas('after pwd', 3, after: pwd),
          canvas('after ls', 2, after: ls),
          canvas('older', 1),
        ];
        final items = historyItems(entries, canvases);
        String name(HistoryItem i) => switch (i) {
          HistoryCanvasItem(:final canvas) => 'canvas ${canvas.title}',
          HistoryEntryItem(:final entry) => entry.command!.text,
        };
        expect(items.map(name), [
          'canvas older',
          'ls',
          'canvas after ls',
          'pwd',
          'canvas after pwd',
        ]);
      },
    );

    test(
      'a load merges with canvases that arrived meanwhile, no duplicates',
      () {
        final arrived = canvas('new', 9);
        final saved = [canvas('b', 2), canvas('a', 1)];
        final merged = mergeCanvasHistory([arrived, saved.first], saved);
        expect(merged.map((e) => e.title), ['new', 'b', 'a']);
      },
    );
  });

  group('over-app pill', () {
    late _MemStore store;
    late FakeShell shell;
    late _PillPlatform platform;

    Future<void> start(WidgetTester tester) async {
      store = _MemStore();
      shell = FakeShell();
      platform = _PillPlatform();
      addTearDown(shell.dispose);
      addTearDown(platform.eventsController.close);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(
            shell: shell,
            platform: platform,
            canvasHistoryStore: store,
          ),
        ),
      );
      await tester.pump();
    }

    Future<List<CanvasHistoryEntry>> saved(WidgetTester tester) async {
      await tester.pump();
      return store.last;
    }

    testWidgets(
      'the side button summons the ready pill; a request typed there runs as '
      'one typed in the home bar; put away it goes',
      (tester) async {
        shell = FakeShell();
        final voice = _VoicePillPlatform();
        platform = voice;
        addTearDown(shell.dispose);
        addTearDown(voice.eventsController.close);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          UiApp(
            theme: UiThemeName.dark,
            home: TerminalShell(
              shell: shell,
              platform: voice,
              canvasHistoryStore: _MemStore(),
            ),
          ),
        );
        await tester.pump();
        // Something half typed in the home bar stays there.
        await tester.enterText(find.byType(EditableText).first, 'half');
        await tester.pump();

        voice.eventsController.add('assistReady');
        await tester.pump();
        expect(voice.pills.last['ready'], isTrue);
        expect(voice.pills.last['on'], isFalse);

        voice.eventsController.add('voicePill:send:what is on my screen');
        await tester.pump();
        await tester.pump();
        expect(shell.entered.last, 'what is on my screen');
        expect(
          tester.widget<EditableText>(find.byType(EditableText).first)
              .controller
              .text,
          'half',
        );
        expect(voice.pills.last['ready'], isTrue, reason: 'still up');

        voice.eventsController.add('voicePill:dismiss');
        await tester.pump();
        expect(voice.pills.last['ready'], isFalse);
        expect(voice.pills.last['on'], isFalse);

        // Summoned again, then the screen goes off: it goes.
        voice.eventsController.add('assistReady');
        await tester.pump();
        expect(voice.pills.last['ready'], isTrue);
        voice.eventsController.add('screenOff');
        await tester.pump();
        expect(voice.pills.last['ready'], isFalse);

        // Summoned again, then home comes to the front: it goes.
        voice.eventsController.add('assistReady');
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(voice.pills.last['ready'], isFalse);
      },
    );

    testWidgets('the side button with home in front focuses the home bar', (
      tester,
    ) async {
      await start(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      final field = find.byType(EditableText).first;
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isFalse);
      platform.eventsController.add('assistReady:home');
      await tester.pump();
      await tester.pump();
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    });

    testWidgets('a canvas shown over another app is saved to history', (
      tester,
    ) async {
      await start(tester);
      platform.eventsController.add(
        '$agentShowRecordPrefix${_show('Over app', 'one')}',
      );
      await tester.pump();
      // A second show that added to the open card joins its row.
      platform.eventsController.add(
        '${agentShowRecordPrefix}+${_show('Over app', 'two')}',
      );
      await tester.pump();
      final rows = await saved(tester);
      expect(rows, hasLength(1));
      expect(rows.single.title, 'Over app');
      expect(rows.single.overApp, isTrue);
      expect(rows.single.events, hasLength(2));
      // A new show (not added to the open card) is a row of its own.
      platform.eventsController.add(
        '$agentShowRecordPrefix${_show('Second', 'three')}',
      );
      await tester.pump();
      expect((await saved(tester)).map((e) => e.title), ['Second', 'Over app']);
    });

    testWidgets('long press over an app lists history there; a row reopens', (
      tester,
    ) async {
      await start(tester);
      platform.eventsController.add(
        '$agentShowRecordPrefix${_show('Listed', 'body')}',
      );
      await tester.pump();
      platform.eventsController.add('voicePill:historyOverApp');
      await tester.pump();
      expect(platform.historyRows, hasLength(1));
      final rows = platform.historyRows.single;
      final i = rows.indexWhere((r) => r['title'] == 'Listed');
      expect(i, isNonNegative);
      expect(rows[i]['kind'], 'canvas');
      expect(rows[i]['subtitle'], startsWith('canvas over an app'));

      platform.eventsController.add('voicePill:historyOpen:$i');
      await tester.pump();
      expect(platform.canvases, hasLength(1));
      expect(platform.canvases.single.$2, 'Listed');
      expect(platform.canvases.single.$1.single, contains('body'));
    });

    testWidgets('a running entry opened from history over an app grows live', (
      tester,
    ) async {
      await start(tester);
      final agent = homeAgentOf(
        tester.state<State<TerminalShell>>(find.byType(TerminalShell)),
      );
      addTearDown(() => agent.debugBusy = false);
      agent.log([const LogLine('“why is it slow”', LineKind.command)]);
      agent.log([const LogLine('first part')]);
      agent.debugBusy = true;
      agent.activity.value = const AgentActivity(
        ActivityState.running,
        title: 'answering',
      );
      await tester.pump();
      platform.eventsController.add('voicePill:historyOverApp');
      await tester.pump();
      final rows = platform.historyRows.single;
      final i = rows.indexWhere(
        (r) => '${r['title']}'.contains('why is it slow'),
      );
      expect(i, isNonNegative);
      expect(rows[i]['state'], 'running');
      platform.eventsController.add('voicePill:historyOpen:$i');
      await tester.pump();
      expect(platform.texts.single['detail'], isTrue);
      expect(platform.texts.single['live'], isTrue);
      expect(platform.texts.single['text'], contains('first part'));

      // More of the answer: the card gets it (not a frozen snapshot).
      agent.log([const LogLine('second part')]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(platform.updates.last['text'], contains('second part'));
      expect(platform.updates.last['live'], isTrue);

      // It finishes: a last update, then no more.
      agent.debugBusy = false;
      agent.activity.value = const AgentActivity(
        ActivityState.done,
        title: 'done',
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(platform.updates.last['live'], isFalse);
      // The list Back returns to no longer shows it running.
      final fresh = platform.rowUpdates.single;
      expect(fresh[i]['title'], rows[i]['title']);
      expect(fresh[i]['state'], 'done');
      final count = platform.updates.length;
      agent.log([const LogLine('later line')]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(platform.updates, hasLength(count));
    });

    testWidgets('live updates stop once the card shows something else', (
      tester,
    ) async {
      await start(tester);
      final agent = homeAgentOf(
        tester.state<State<TerminalShell>>(find.byType(TerminalShell)),
      );
      addTearDown(() => agent.debugBusy = false);
      agent.log([const LogLine('“count to ten”', LineKind.command)]);
      agent.debugBusy = true;
      agent.activity.value = const AgentActivity(
        ActivityState.running,
        title: 'answering',
      );
      await tester.pump();
      platform.eventsController.add('voicePill:historyOverApp');
      await tester.pump();
      final i = platform.historyRows.single.indexWhere(
        (r) => '${r['title']}'.contains('count to ten'),
      );
      platform.eventsController.add('voicePill:historyOpen:$i');
      await tester.pump();
      expect(
        platform.texts.single['text'],
        '…',
        reason: 'nothing yet, as home',
      );
      platform.liveShown = false; // back at the list, or closed
      agent.log([const LogLine('one')]);
      await tester.pump(const Duration(milliseconds: 300));
      agent.log([const LogLine('two')]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(platform.updates, isEmpty);
      platform.liveShown = true;
      agent.log([const LogLine('three')]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(platform.updates, isEmpty, reason: 'it stopped asking');
    });
  });

  testWidgets('after a restart the history has the earlier entries and '
      'canvases in time order, on home and over an app', (tester) async {
    // What the killed run saved: two agent turns and a canvas after the first.
    final first = LogLine('“first question”', LineKind.command);
    final second = LogLine('“second question”', LineKind.command);
    stampLogLine(first, DateTime(2026, 12, 13, 9));
    stampLogLine(second, DateTime(2026, 12, 13, 9, 2));
    final log = _MemLog([
      first,
      LogLine('first answer'),
      second,
      LogLine('second answer\nin full'),
    ]);
    final canvas = CanvasHistoryEntry(
      events: [_show('Chart', 'body')],
      title: 'Chart',
      time: DateTime(2026, 12, 13, 9, 1),
      afterTime: DateTime(2026, 12, 13, 9),
    );
    final shell = FakeShell();
    final platform = _PillPlatform();
    addTearDown(shell.dispose);
    addTearDown(platform.eventsController.close);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(
          shell: shell,
          platform: platform,
          canvasHistoryStore: _LoadedStore([canvas]),
          homeHistoryStore: log,
        ),
      ),
    );
    await tester.pump();

    platform.eventsController.add('voicePill:historyOverApp');
    await tester.pump();
    final rows = platform.historyRows.single;
    expect(
      [for (final r in rows) '${r['title']}'],
      [contains('first question'), 'Chart', contains('second question')],
    );
    // A restored entry opens with its whole reply.
    platform.eventsController.add('voicePill:historyOpen:2');
    await tester.pump();
    expect(platform.texts.single['text'], contains('second answer\nin full'));

    // A new turn is saved after the restored ones.
    final agent = homeAgentOf(
      tester.state<State<TerminalShell>>(find.byType(TerminalShell)),
    );
    agent.log([LogLine('“third question”', LineKind.command)]);
    await tester.pump(const Duration(seconds: 1));
    final saved = log.last!;
    expect(saved.where((l) => l.kind == LineKind.command).map((l) => l.text), [
      '“first question”',
      '“second question”',
      '“third question”',
    ]);
    expect(logLineTime(saved.last), isNotNull);
  });

  testWidgets(
    'a blob first built closed reports closed and hides its content',
    (tester) async {
      var closed = 0;
      final link = LayerLink();
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: Stack(
            children: [
              Positioned(
                left: 100,
                bottom: 100,
                child: CompositedTransformTarget(
                  link: link,
                  child: const SizedBox(width: 60, height: 20),
                ),
              ),
              Positioned.fill(
                child: RailBlob(
                  link: link,
                  open: false,
                  width: 300,
                  pillWidth: 60,
                  pill: const SizedBox(),
                  pinContentVisible: true,
                  onClosed: () => closed++,
                  child: const Text('stale reply'),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        closed,
        1,
        reason: 'built closed while backgrounded: it is closed',
      );
      expect(
        find.byKey(const ValueKey('rail-blob-pinned-content')),
        findsNothing,
        reason: 'closed content is not pinned visible',
      );
      final fade = tester.widget<FadeTransition>(
        find
            .ancestor(
              of: find.text('stale reply'),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      final shown = fade.opacity.value;
      expect(shown, 0, reason: 'no faint reply left behind the home screen');
    },
  );
}
