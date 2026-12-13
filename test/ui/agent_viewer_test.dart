import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

/// `phone show` reaches the shell as an `agentShow:{json}` platform event: canvas blocks.
var _ids = 0;
String _canvasEvent(
  List<Map<String, Object?>> blocks, {
  String title = '',
  bool fresh = false,
}) =>
    'agentShow:${jsonEncode({
      'v': 2,
      'title': title,
      'new': fresh,
      'blocks': [
        for (final b in blocks) {'id': 'b${_ids++}', ...b},
      ],
    })}';

Map<String, Object?> _para(String text) => {
  'type': 'text',
  'nodes': [
    {
      't': 'p',
      'runs': [
        {'text': text},
      ],
    },
  ],
};

String _textEvent(String text, {String title = '', bool fresh = false}) =>
    _canvasEvent([_para(text)], title: title, fresh: fresh);

String _imageEvent() => _canvasEvent([
  {
    'type': 'gallery',
    'images': [
      {'path': '/nonexistent/phone-show/show-1.png', 'caption': 'first'},
      {'path': '/nonexistent/phone-show/show-2.png', 'caption': 'second'},
      {'path': '/nonexistent/phone-show/show-3.png', 'caption': ''},
    ],
  },
], title: 'shots');

final _viewer = find.byKey(const ValueKey('agent-canvas'));

class _Pty implements TerminalPty {
  final output$ = StreamController<Uint8List>.broadcast();
  final exit = Completer<int>();

  @override
  Stream<Uint8List> get output => output$.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  bool kill() {
    if (!exit.isCompleted) exit.complete(-15);
    return true;
  }

  @override
  void resize(int rows, int columns) {}
  @override
  void write(Uint8List data) {}

  void dispose() {
    output$.close();
    if (!exit.isCompleted) exit.complete(0);
  }
}

class _Platform implements PlatformServices, InlineAskPlatform {
  @override
  Future<void> setOverlayTheme(String theme) async {}
  final eventsController = StreamController<String>.broadcast();
  final musicEventsController = StreamController<MusicState?>.broadcast();

  void dispose() {
    eventsController.close();
    musicEventsController.close();
  }

  @override
  Stream<String> get events => eventsController.stream;
  @override
  Stream<MusicState?> get musicEvents => musicEventsController.stream;
  @override
  Future<MusicState?> currentMusicState() async => null;
  @override
  Future<Uint8List?> systemWallpaper(int maxWidth) async => null;
  @override
  Future<void> setShowSystemWallpaper(bool show) async {}
  @override
  Future<SystemUsage?> systemUsage() async => null;
  @override
  Future<List<AppInfo>> listApps() async => const [];
  @override
  Future<bool> hasPermission(LauncherPermission p) async => false;
  @override
  Future<void> setTerminalSessions(int count) async {}
  @override
  Future<AslCommand?> userlandShell(String? cwd) async => null;
  @override
  Future<bool> bootstrapInstalled() async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<void> answerInlineAsk(String token, String answer) async {}
  @override
  Future<void> browseInlineAskPhotos(String token) async {}
  @override
  Future<void> dismissInlineAsk(String token) async {}
  @override
  Future<Uint8List?> inlineAskImage(
    String token,
    int index, {
    int size = 480,
  }) async => null;
  @override
  Future<void> pickInlineAskImage(String token, int index) async {}
  @override
  Future<void> touchInlineAsk(String token) async {}
}

Future<(_Platform, List<_Pty>)> _pump(WidgetTester tester) async {
  // A phone: 390 x 844 at 3x.
  tester.view.devicePixelRatio = 3;
  tester.view.physicalSize = const Size(1170, 2532);
  addTearDown(tester.view.reset);
  // Pinches and pans compete with the scroll views under them, as on a phone.
  tester.view.gestureSettings = ui.GestureSettings(
    physicalTouchSlop: 8 * tester.view.devicePixelRatio,
  );
  addTearDown(tester.view.resetGestureSettings);
  final platform = _Platform();
  addTearDown(platform.dispose);
  final ptys = <_Pty>[];
  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.dark,
      home: TerminalShell(
        shell: FakeShell(),
        platform: platform,
        clock: () => DateTime(2026, 1, 2, 9, 41),
        ptyFactory:
            ({required home, required rows, required columns, required spec}) {
              final pty = _Pty();
              ptys.add(pty);
              return pty;
            },
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return (platform, ptys);
}

Future<void> _show(
  WidgetTester tester,
  _Platform platform,
  String event,
) async {
  platform.eventsController.add(event);
  await tester.pump();
  await tester.pumpAndSettle();
}

/// The viewer grows out of the rail tab: the blob's foot sits on it.
void _expectFromRail(WidgetTester tester) {
  expect(_viewer, findsOneWidget);
  expect(
    find.ancestor(
      of: _viewer,
      matching: find.byKey(const ValueKey('rail-blob')),
    ),
    findsOneWidget,
  );
  final blob = tester.getRect(find.byKey(const ValueKey('rail-blob')));
  final foot = tester.getRect(find.byKey(const ValueKey('rail-blob-pill')));
  expect(foot.bottom, moreOrLessEquals(blob.bottom, epsilon: 0.5));
  // Bigger than the agent blob: up to 70% of the screen, as wide as fits.
  expect(blob.width, moreOrLessEquals(390 - 16, epsilon: 0.5));
}

Future<void> _tapOutside(WidgetTester tester) async {
  await tester.tapAt(const Offset(195, 40));
  await tester.pumpAndSettle();
}

Future<void> _openTab(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.tap(find.byKey(const ValueKey('home-new-tab')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _swipeHome(WidgetTester tester) async {
  final gesture = await tester.startGesture(const Offset(195, 100));
  // Inspect the transition frames as well as its settled result.
  for (var i = 0; i < 4; i++) {
    await gesture.moveBy(const Offset(50, 0));
  }
  await tester.pump(const Duration(milliseconds: 16));
  await gesture.up();
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.takeException(), isNull);
  }
}

Future<void> _done(WidgetTester tester, List<_Pty> ptys) async {
  for (final p in ptys) {
    p.dispose();
  }
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

/// The page the rail shows: 0 home, 1.. the terminal tabs.
int _railPage(WidgetTester tester) {
  final label = tester
      .widgetList<Semantics>(find.byType(Semantics))
      .map((s) => s.properties.label ?? '')
      .firstWhere(
        (l) => l.startsWith('home, ') || l.startsWith('terminal tab '),
      );
  final m = RegExp(r'^terminal tab (\d+) of').firstMatch(label);
  return m == null ? 0 : int.parse(m.group(1)!);
}

void main() {
  testWidgets(
    'phone show opens the canvas from the rail on home: scrolls, selectable; swipe-down keeps it; outside closes it',
    (tester) async {
      final (platform, ptys) = await _pump(tester);
      final long = List.generate(
        200,
        (i) => 'line $i of a long answer',
      ).join('\n');
      await _show(tester, platform, _textEvent(long, title: 'answer'));
      _expectFromRail(tester);
      expect(find.text('answer'), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const ValueKey('rail-blob'))).height,
        lessThanOrEqualTo(844 * 0.7 + 40),
      );
      expect(
        find.descendant(of: _viewer, matching: find.byType(SelectableRegion)),
        findsOneWidget,
      );

      // One scrolling document that really scrolls; the scroll doesn't close it.
      final scroll = find
          .descendant(of: _viewer, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(scroll).position;
      expect(position.pixels, 0);
      await tester.dragFrom(tester.getCenter(scroll), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(100));
      await tester.dragFrom(tester.getCenter(scroll), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(_viewer, findsOneWidget, reason: 'scrolling inside keeps it open');

      await _tapOutside(tester);
      expect(_viewer, findsNothing);
      expect(find.byKey(const ValueKey('rail-blob')), findsNothing);
      await _done(tester, ptys);
    },
  );

  testWidgets(
    'each show appends to the open canvas; --new and a closed canvas start fresh',
    (tester) async {
      final (platform, ptys) = await _pump(tester);
      await _show(
        tester,
        platform,
        _textEvent('first answer', title: 'Peridot'),
      );
      await _show(tester, platform, _imageEvent());
      expect(find.text('first answer'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('canvas-gallery-counter')),
        findsOneWidget,
      );
      expect(
        find.text('shots'),
        findsOneWidget,
        reason: 'the newest title wins',
      );
      // Many blocks: the newest is scrolled into view.
      for (var i = 0; i < 6; i++) {
        await _show(
          tester,
          platform,
          _textEvent(List.generate(12, (j) => 'more $i.$j').join('\n')),
        );
      }
      expect(find.textContaining('more 5.0'), findsOneWidget);
      final last = tester.getRect(find.textContaining('more 5.0'));
      final canvas = tester.getRect(_viewer);
      expect(last.top, greaterThanOrEqualTo(canvas.top));
      expect(last.top, lessThan(canvas.bottom));

      await _show(tester, platform, _textEvent('fresh start', fresh: true));
      expect(find.text('first answer'), findsNothing);
      expect(find.text('fresh start'), findsOneWidget);
      expect(
        find.text('canvas'),
        findsOneWidget,
        reason: 'a fresh canvas drops the old title',
      );

      await _tapOutside(tester);
      await _show(tester, platform, _textEvent('after closing'));
      expect(find.text('fresh start'), findsNothing);
      expect(find.text('after closing'), findsOneWidget);
      await _tapOutside(tester);
      await _done(tester, ptys);
    },
  );

  testWidgets(
    'in a terminal tab the canvas opens from that rail too, and a tap outside closes it',
    (tester) async {
      final (platform, ptys) = await _pump(tester);
      expect(_railPage(tester), 0);
      await _openTab(tester);
      expect(_railPage(tester), 1);
      await _show(tester, platform, _textEvent('hello from the agent'));
      _expectFromRail(tester);
      expect(find.text('hello from the agent'), findsOneWidget);
      await _tapOutside(tester);
      expect(_viewer, findsNothing);

      await _show(tester, platform, _imageEvent());
      expect(
        find.byKey(const ValueKey('canvas-gallery-pages')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('agent-canvas-close')));
      await tester.pumpAndSettle();
      expect(_viewer, findsNothing);
      expect(_railPage(tester), 1, reason: 'closing it stays in the tab');
      await _done(tester, ptys);
    },
  );

  testWidgets(
    'home agent surfaces survive terminal-to-home transition frames',
    (tester) async {
      final (platform, ptys) = await _pump(tester);
      final shell = tester.state<State<TerminalShell>>(
        find.byType(TerminalShell),
      );
      final agent = homeAgentOf(shell);
      await _openTab(tester);

      // A reply is present in the agent bar while a terminal is selected.
      agent.log([const LogLine('a complete agent reply')]);
      agent.activity.value = const AgentActivity(
        ActivityState.done,
        title: 'done',
        detail: 'a complete agent reply',
      );
      // Canvas blocks cover text, gallery, and video; update it while the tab
      // flight is active, the timing that formerly exposed zero-size geometry.
      final event = _canvasEvent([
        _para('canvas text'),
        {
          'type': 'gallery',
          'images': [
            {'path': '/does-not-exist.png'},
          ],
        },
        {
          'type': 'video',
          'urls': ['https://example.invalid/video.mp4'],
          'title': 'video',
        },
      ]);
      await _show(tester, platform, event);
      expect(find.byKey(const ValueKey('agent-canvas')), findsOneWidget);
      platform.eventsController.add(_textEvent('rebuilt while offstage'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull);
      await _swipeHome(tester);

      // A pending inline question is also part of the rail blob's home state.
      platform.eventsController.add(
        'phoneAsk:${jsonEncode({
          'token': 'transition',
          'question': 'Continue?',
          'kind': 'options',
          'options': ['yes', 'no'],
        })}',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ask-card')), findsOneWidget);
    platform.eventsController.add(
        'phoneAsk:${jsonEncode({
          'token': 'transition-2',
          'question': 'Still continue?',
          'kind': 'options',
          'options': ['yes', 'no'],
        })}',
      );
      await tester.pumpAndSettle();
      await _swipeHome(tester);
      expect(tester.takeException(), isNull);
      await _done(tester, ptys);
    },
  );
}
