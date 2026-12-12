import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/agent_viewer.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

/// `phone show` reaches the shell as an `agentShow:{json}` platform event.
String _textEvent(String text, {String title = ''}) =>
    'agentShow:${jsonEncode({'kind': 'text', 'title': title, 'text': text, 'path': null, 'truncated': false})}';

String _imageEvent() =>
    'agentShow:${jsonEncode({'kind': 'image', 'title': 'shot.png', 'text': null, 'path': '/nonexistent/phone-show/show-1', 'truncated': false})}';

final _viewer = find.byKey(const ValueKey('agent-viewer'));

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

class _Platform implements PlatformServices {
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
}

Future<(_Platform, List<_Pty>)> _pump(WidgetTester tester) async {
  // A phone: 390 x 844 at 3x.
  tester.view.devicePixelRatio = 3;
  tester.view.physicalSize = const Size(1170, 2532);
  addTearDown(tester.view.reset);
  // Pinches and pans compete with the scroll views under them, as on a phone.
  tester.view.gestureSettings = ui.GestureSettings(physicalTouchSlop: 8 * tester.view.devicePixelRatio);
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
        ptyFactory: ({required home, required rows, required columns, required spec}) {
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

Future<void> _show(WidgetTester tester, _Platform platform, String event) async {
  platform.eventsController.add(event);
  await tester.pump();
  await tester.pumpAndSettle();
}

/// The viewer grows out of the rail tab: the blob's foot sits on it.
void _expectFromRail(WidgetTester tester) {
  expect(_viewer, findsOneWidget);
  expect(find.ancestor(of: _viewer, matching: find.byKey(const ValueKey('rail-blob'))), findsOneWidget);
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
      .firstWhere((l) => l.startsWith('home, ') || l.startsWith('terminal tab '));
  final m = RegExp(r'^terminal tab (\d+) of').firstMatch(label);
  return m == null ? 0 : int.parse(m.group(1)!);
}

void main() {
  testWidgets('phone show text opens the viewer from the rail on home: scrolls, selectable, copies; outside closes it',
      (tester) async {
    final (platform, ptys) = await _pump(tester);
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final long = List.generate(200, (i) => 'line $i of a long answer').join('\n');
    await _show(tester, platform, _textEvent(long, title: 'answer.txt'));
    _expectFromRail(tester);
    expect(find.text('answer.txt'), findsOneWidget);
    expect(tester.getRect(find.byKey(const ValueKey('rail-blob'))).height, lessThanOrEqualTo(844 * 0.7 + 40));

    // Selectable text in a scroll view that really scrolls.
    expect(find.descendant(of: _viewer, matching: find.byType(SelectableRegion)), findsOneWidget);
    final scroll = find.descendant(of: find.byKey(const ValueKey('agent-viewer-text')), matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.pixels, 0);
    await tester.drag(find.byKey(const ValueKey('agent-viewer-text')), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(100));
    expect(_viewer, findsOneWidget, reason: 'scrolling inside keeps it open');

    // A tap inside doesn't close it; the copy button copies all of it.
    await tester.tap(find.byKey(const ValueKey('agent-viewer-copy')));
    await tester.pumpAndSettle();
    expect(copied, [long]);
    expect(_viewer, findsOneWidget);
    expect(find.text('copied'), findsOneWidget);

    await _tapOutside(tester);
    expect(_viewer, findsNothing);
    expect(find.byKey(const ValueKey('rail-blob')), findsNothing);
    await _done(tester, ptys);
  });

  testWidgets('phone show image: InteractiveViewer pinch-zooms (1..5) and pans; outside closes it', (tester) async {
    final (platform, ptys) = await _pump(tester);
    await _show(tester, platform, _imageEvent());
    _expectFromRail(tester);
    expect(find.text('shot.png'), findsOneWidget);
    final viewerFinder = find.byKey(const ValueKey('agent-viewer-image'));
    expect(viewerFinder, findsOneWidget);
    final iv = tester.widget<InteractiveViewer>(viewerFinder);
    expect(iv.minScale, 1);
    expect(iv.maxScale, 5);
    final zoom = iv.transformationController!;
    expect(zoom.value.getMaxScaleOnAxis(), 1);

    final centre = tester.getCenter(viewerFinder);
    final a = await tester.startGesture(centre - const Offset(20, 0), pointer: 1);
    final b = await tester.startGesture(centre + const Offset(20, 0), pointer: 2);
    await tester.pump();
    for (var i = 1; i <= 6; i++) {
      await a.moveTo(centre - Offset(20 + 12.0 * i, 0));
      await b.moveTo(centre + Offset(20 + 12.0 * i, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    final scale = zoom.value.getMaxScaleOnAxis();
    expect(scale, greaterThan(2));
    expect(scale, lessThanOrEqualTo(5));
    expect(_viewer, findsOneWidget, reason: 'a pinch inside keeps it open');

    // Zoomed in, a drag pans the picture.
    final before = zoom.value.getTranslation().x;
    await tester.dragFrom(centre, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(zoom.value.getTranslation().x, isNot(moreOrLessEquals(before, epsilon: 1)));
    expect(_viewer, findsOneWidget);

    await _tapOutside(tester);
    expect(_viewer, findsNothing);
    await _done(tester, ptys);
  });

  testWidgets('in a terminal tab the viewer opens from that rail too, and a tap outside closes it', (tester) async {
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
    expect(find.byKey(const ValueKey('agent-viewer-image')), findsOneWidget);
    await _tapOutside(tester);
    expect(_viewer, findsNothing);
    expect(_railPage(tester), 1, reason: 'closing it stays in the tab');
    await _done(tester, ptys);
  });

  test('agentShow events parse; anything else is ignored', () {
    final text = AgentViewerContent.fromEvent(_textEvent('hi', title: 't'))!;
    expect(text.text, 'hi');
    expect(text.title, 't');
    final image = AgentViewerContent.fromEvent(_imageEvent(), cacheWidth: 1080)!;
    expect(image.text, isNull);
    expect(image.image, isA<ResizeImage>());
    expect(AgentViewerContent.fromEvent('voicePill:history'), isNull);
    expect(AgentViewerContent.fromEvent('agentShow:{broken'), isNull);
    expect(AgentViewerContent.fromEvent('agentShow:{"kind":"image"}'), isNull);
  });
}
