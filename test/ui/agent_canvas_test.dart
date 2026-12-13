import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/agent_canvas.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

/// Records what the canvas asks of the platform; videos "play" when told to.
class _Media implements CanvasMediaPlatform {
  final opened = <CanvasVideoSource>[];
  final commands = <(int, String, num?)>[];
  final closed = <int>[];
  final saved = <CanvasMediaRef>[];
  final shared = <CanvasMediaRef>[];
  final _playing = <int, bool>{};
  var _next = 1;

  @override
  Future<CanvasVideoHandle?> openVideo(CanvasVideoSource source) async {
    opened.add(source);
    final id = _next++;
    return CanvasVideoHandle(id, 100 + id);
  }

  @override
  Future<void> videoCommand(int id, String command, {num? value}) async {
    commands.add((id, command, value));
    if (command == 'play') _playing[id] = true;
    if (command == 'pause') _playing[id] = false;
  }

  @override
  Future<CanvasVideoState?> videoState(int id) async => CanvasVideoState(
    duration: 60000,
    position: 1000,
    playing: _playing[id] ?? false,
    width: 1280,
    height: 720,
  );

  @override
  Future<void> closeVideo(int id) async => closed.add(id);

  @override
  Future<String> saveMedia(CanvasMediaRef media) async {
    saved.add(media);
    return 'saved to Pictures/Terminal Launcher';
  }

  @override
  Future<bool> shareMedia(CanvasMediaRef media) async {
    shared.add(media);
    return true;
  }
}

var _ids = 0;
Map<String, Object?> _block(Map<String, Object?> b) => {
  'id': 'b${_ids++}',
  ...b,
};

Map<String, Object?> _text(List<Map<String, Object?>> nodes) =>
    _block({'type': 'text', 'nodes': nodes});
Map<String, Object?> _p(String text) => {
  't': 'p',
  'runs': [
    {'text': text},
  ],
};
Map<String, Object?> _h(String text) => {
  't': 'h',
  'level': 2,
  'runs': [
    {'text': text},
  ],
};
Map<String, Object?> _gallery(int n) => _block({
  'type': 'gallery',
  'images': [
    for (var i = 0; i < n; i++)
      {'path': '/nonexistent/show-$i.png', 'caption': 'photo $i'},
  ],
});
Map<String, Object?> _video(String url, {String title = ''}) => _block({
  'type': 'video',
  'urls': [url],
  'headers': {'Referer': 'https://example.com/'},
  'title': title,
  'caption': '',
  'page': 'https://example.com/watch',
});
Map<String, Object?> _pdf() => _block({
  'type': 'pdf',
  'path': '/nonexistent/show-9.pdf',
  'name': 'report.pdf',
  'pages': ['/nonexistent/show-9-p0.png', '/nonexistent/show-9-p1.png'],
  'pageCount': 60,
  'caption': 'the report',
});

CanvasUpdate _update(
  List<Map<String, Object?>> blocks, {
  String title = '',
  bool fresh = false,
}) => CanvasUpdate.fromEvent(
  'agentShow:${jsonEncode({'v': 2, 'title': title, 'new': fresh, 'blocks': blocks})}',
)!;

Future<void> _pump(
  WidgetTester tester,
  CanvasDoc doc, {
  _Media? media,
  int revision = 0,
  int? focus,
  List<String>? links,
}) async {
  tester.view.devicePixelRatio = 3;
  tester.view.physicalSize = const Size(1170, 2532);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.dark,
      home: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: 374,
          child: AgentCanvas(
            doc: doc,
            revision: revision,
            focus: focus,
            media: media,
            onOpenLink: links == null
                ? null
                : (url) async {
                    links.add(url);
                    return true;
                  },
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

final _counter = find.byKey(const ValueKey('canvas-gallery-counter'));
String _counterText(WidgetTester tester) => tester
    .widget<Text>(find.descendant(of: _counter, matching: find.byType(Text)))
    .data!;

void main() {
  group('CanvasUpdate and CanvasDoc', () {
    test('parse every block type; anything else is ignored', () {
      final u = _update(
        [
          _text([_h('Peridot'), _p('August')]),
          _block({'type': 'mono', 'text': 'ls -l', 'truncated': true}),
          _gallery(2),
          _video('https://v/a.mp4', title: 'clip'),
          _pdf(),
          _block({'type': 'notice', 'text': "couldn't play"}),
          _block({'type': 'mystery'}),
          _block({'type': 'gallery', 'images': []}),
        ],
        title: 'Gems',
        fresh: true,
      );
      expect(u.title, 'Gems');
      expect(u.fresh, isTrue);
      expect(u.blocks.map((b) => b.runtimeType), [
        CanvasTextBlock,
        CanvasMonoBlock,
        CanvasGalleryBlock,
        CanvasVideoBlock,
        CanvasPdfBlock,
        CanvasNoticeBlock,
      ]);
      final text = u.blocks[0] as CanvasTextBlock;
      expect(text.nodes.first.t, 'h');
      expect(text.nodes.first.runs.single.text, 'Peridot');
      final video = u.blocks[3] as CanvasVideoBlock;
      expect(video.headers, {'Referer': 'https://example.com/'});
      expect(video.savable, isTrue);
      expect(video.ref.url, 'https://v/a.mp4');
      expect((u.blocks[4] as CanvasPdfBlock).pageCount, 60);
      expect(CanvasUpdate.fromEvent('voicePill:history'), isNull);
      expect(CanvasUpdate.fromEvent('agentShow:{broken'), isNull);
      expect(CanvasUpdate.fromEvent('agentShow:{"blocks":[]}'), isNull);
    });

    test('appends while open; a fresh update or a closed canvas replaces it; capped', () {
      final doc = CanvasDoc();
      expect(
        doc.apply(
          _update([
            _text([_p('a')]),
          ], title: 'T'),
          open: false,
        ),
        0,
      );
      expect(
        doc.apply(
          _update([
            _gallery(3),
            _text([_p('b')]),
          ]),
          open: true,
        ),
        1,
      );
      expect(doc.blocks.length, 3);
      expect(doc.title, 'T', reason: 'no title keeps the old one');
      expect(
        doc.apply(
          _update([
            _text([_p('c')]),
          ], fresh: true),
          open: true,
        ),
        0,
      );
      expect(doc.blocks.length, 1);
      expect(doc.title, '');
      expect(
        doc.apply(
          _update([
            _text([_p('d')]),
          ], title: 'new'),
          open: false,
        ),
        0,
      );
      expect(doc.blocks.length, 1);
      expect(doc.title, 'new');
      for (var i = 0; i < CanvasDoc.maxBlocks + 5; i++) {
        doc.apply(
          _update([
            _text([_p('x$i')]),
          ]),
          open: true,
        );
      }
      expect(doc.blocks.length, CanvasDoc.maxBlocks);
      expect(
        ((doc.blocks.last as CanvasTextBlock).nodes.single.runs.single.text),
        'x${CanvasDoc.maxBlocks + 4}',
      );
    });

    test('times read as m:ss or h:mm:ss', () {
      expect(canvasTime(0), '0:00');
      expect(canvasTime(75500), '1:15');
      expect(canvasTime(3723000), '1:02:03');
    });
  });

  testWidgets(
    'a mixed canvas stacks text, a gallery, a video, a PDF and a notice in order',
    (tester) async {
      final doc = CanvasDoc();
      doc.apply(
        _update([
          _text([_h('Peridot'), _p('August birthstone')]),
          _gallery(3),
          _text([_p('More text')]),
          _video('https://v/a.mp4', title: 'A clip'),
          _pdf(),
          _block({'type': 'notice', 'text': "couldn't play https://x"}),
        ], title: 'Gems'),
        open: false,
      );
      await _pump(tester, doc);
      expect(find.text('Gems'), findsOneWidget);
      final scroll = find
          .descendant(
            of: find.byKey(const ValueKey('agent-canvas')),
            matching: find.byType(Scrollable),
          )
          .first;
      double top(Finder f) => tester.getRect(f).top;
      final order = <double>[];
      for (final f in [
        find.text('Peridot'),
        find.byKey(const ValueKey('canvas-gallery-pages')).first,
        find.text('More text'),
        find.text('A clip'),
        find.text('report.pdf'),
        find.textContaining("couldn't play"),
      ]) {
        await tester.scrollUntilVisible(f, 100, scrollable: scroll);
        order.add(
          top(f) + tester.state<ScrollableState>(scroll).position.pixels,
        );
      }
      for (var i = 1; i < order.length; i++) {
        expect(
          order[i],
          greaterThan(order[i - 1]),
          reason: 'block $i comes after block ${i - 1}',
        );
      }
      expect(find.text('first 2 of 60 pages'), findsOneWidget);
      expect(find.text('page 1/60'), findsOneWidget);
      await _end(tester);
    },
  );

  testWidgets('long press canvas text opens Copy and writes the selection', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final doc = CanvasDoc();
    doc.apply(
      _update([
        _text([_p('copyable canvas text')]),
      ]),
      open: false,
    );
    await _pump(tester, doc);

    final text = find.text('copyable canvas text');
    final gesture = await tester.startGesture(
      tester.getCenter(text),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 700));
    await gesture.moveBy(const Offset(12, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('agent-viewer-copy-selection')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('agent-viewer-copy-selection')));
    await tester.pump();
    expect(clipboard, isNotNull);
    expect(clipboard, 'canvas');
    debugDefaultTargetPlatformOverride = null;
    await _end(tester);
  });

  testWidgets(
    'a gallery swipes with a counter and the caption follows; append keeps it and shows the new block',
    (tester) async {
      final doc = CanvasDoc();
      doc.apply(
        _update([
          _text([_p('Three photos:')]),
          _gallery(3),
        ]),
        open: false,
      );
      await _pump(tester, doc);
      expect(_counterText(tester), '1/3');
      expect(find.text('photo 0'), findsOneWidget);
      await tester.drag(
        find.byKey(const ValueKey('canvas-gallery-pages')),
        const Offset(-300, 0),
      );
      await tester.pumpAndSettle();
      expect(_counterText(tester), '2/3');
      expect(find.text('photo 1'), findsOneWidget);
      expect(find.text('photo 0'), findsNothing);

      // Another show appends below; the gallery keeps its place.
      final focus = doc.apply(
        _update([
          _text([for (var i = 0; i < 30; i++) _p('line $i')]),
          _text([_p('the newest')]),
        ]),
        open: true,
      );
      await _pump(tester, doc, revision: 1, focus: focus);
      await tester.pumpAndSettle();
      expect(find.text('the newest'), findsOneWidget);
      final canvas = tester.getRect(find.byKey(const ValueKey('agent-canvas')));
      final first = tester.getRect(find.text('line 0'));
      expect(
        first.top,
        greaterThanOrEqualTo(canvas.top),
        reason: 'scrolled to the first new block',
      );
      expect(first.top, lessThan(canvas.bottom));
      await tester.scrollUntilVisible(
        _counter,
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(_counterText(tester), '2/3');
      await _end(tester);
    },
  );

  testWidgets(
    'Markdown renders headings, bold, lists, code, tables and tappable links',
    (tester) async {
      final links = <String>[];
      final doc = CanvasDoc();
      doc.apply(
        _update([
          _text([
            {
              't': 'h',
              'level': 1,
              'runs': [
                {'text': 'Title'},
              ],
            },
            {
              't': 'p',
              'runs': [
                {'text': 'very ', 'bold': false},
                {'text': 'bold', 'bold': true},
                {'text': ' and a '},
                {'text': 'link', 'link': 'https://example.com/x'},
              ],
            },
            {
              't': 'li',
              'marker': '•',
              'depth': 0,
              'runs': [
                {'text': 'item one'},
              ],
            },
            {
              't': 'li',
              'marker': '2.',
              'depth': 1,
              'runs': [
                {'text': 'nested'},
              ],
            },
            {'t': 'code', 'lang': 'sh', 'text': 'echo hi'},
            {'t': 'hr'},
            {
              't': 'table',
              'align': ['l', 'r'],
              'rows': [
                [
                  [
                    {'text': 'Gem'},
                  ],
                  [
                    {'text': 'Month'},
                  ],
                ],
                [
                  [
                    {'text': 'Peridot'},
                  ],
                  [
                    {'text': 'Aug'},
                  ],
                ],
              ],
            },
          ]),
        ]),
        open: false,
      );
      await _pump(tester, doc, links: links);
      expect(find.text('Title'), findsOneWidget);
      expect(find.text('•'), findsOneWidget);
      expect(find.text('2.'), findsOneWidget);
      expect(find.text('echo hi'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas-table')), findsOneWidget);
      expect(find.text('Peridot'), findsOneWidget);
      final para = find.textContaining('very bold and a link');
      expect(para, findsOneWidget);
      final rich = tester.widget<RichText>(
        find.descendant(of: para, matching: find.byType(RichText)).first,
      );
      final spans = <TextSpan>[];
      rich.text.visitChildren((s) {
        if (s is TextSpan && s.text != null) spans.add(s);
        return true;
      });
      expect(
        spans.firstWhere((s) => s.text == 'bold').style?.fontWeight,
        FontWeight.w700,
      );
      await tester.tapOnText(find.textRange.ofSubstring('link'));
      await tester.pump();
      expect(links, ['https://example.com/x']);
      await _end(tester);
    },
  );

  testWidgets(
    'videos open on the platform, play one at a time, and close with the canvas',
    (tester) async {
      final media = _Media();
      final doc = CanvasDoc();
      doc.apply(
        _update([
          _video('https://v/a.mp4', title: 'first'),
          _video('https://v/b.mp4', title: 'second'),
        ]),
        open: false,
      );
      await _pump(tester, doc, media: media);
      await tester.pump(const Duration(milliseconds: 400));
      expect(media.opened.map((s) => s.urls.single), [
        'https://v/a.mp4',
        'https://v/b.mp4',
      ]);
      expect(media.opened.first.headers, {'Referer': 'https://example.com/'});
      expect(find.byType(Texture), findsNWidgets(2));

      final plays = find.byKey(const ValueKey('canvas-video-play'));
      await tester.tap(plays.first);
      await tester.pump(const Duration(milliseconds: 400));
      expect(media.commands.last, (1, 'play', null));
      await tester.scrollUntilVisible(
        plays.last,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(plays.last);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        media.commands,
        contains((1, 'pause', null)),
        reason: 'starting the second pauses the first',
      );
      expect(media.commands.last, (2, 'play', null));

      await tester.tap(find.byKey(const ValueKey('canvas-video-mute')).last);
      await tester.pump();
      expect(media.commands.last, (2, 'volume', 0));

      await tester.tap(find.byKey(const ValueKey('canvas-save')).last);
      await tester.pump();
      expect(media.saved.single.kind, 'video');
      expect(media.saved.single.url, 'https://v/b.mp4');
      expect(find.text('saved to Pictures/Terminal Launcher'), findsOneWidget);

      await _end(tester);
      expect(media.closed..sort(), [1, 2]);
    },
  );

  testWidgets('without a media platform a video is a placeholder', (
    tester,
  ) async {
    final doc = CanvasDoc();
    doc.apply(_update([_video('https://v/a.mp4', title: 'clip')]), open: false);
    await _pump(tester, doc);
    expect(find.byType(Texture), findsNothing);
    expect(find.text('clip'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('save and share act on the picture shown, or the whole PDF', (
    tester,
  ) async {
    final media = _Media();
    final doc = CanvasDoc();
    doc.apply(_update([_gallery(3), _pdf()]), open: false);
    await _pump(tester, doc, media: media);
    await tester.drag(
      find.byKey(const ValueKey('canvas-gallery-pages')).first,
      const Offset(-300, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('canvas-save')).first);
    await tester.pump();
    expect(media.saved.single.kind, 'image');
    expect(media.saved.single.path, '/nonexistent/show-1.png');
    await tester.tap(find.byKey(const ValueKey('canvas-share')).first);
    await tester.pump();
    expect(media.shared.single.path, '/nonexistent/show-1.png');

    final pdfShare = find.byKey(const ValueKey('canvas-share')).last;
    await tester.scrollUntilVisible(
      pdfShare,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(pdfShare);
    await tester.pump();
    expect(media.shared.last.kind, 'pdf');
    expect(media.shared.last.path, '/nonexistent/show-9.pdf');
    await tester.pump(const Duration(seconds: 3));
    await _end(tester);
  });

  testWidgets(
    'tapping a picture opens it full screen; close comes back to the same picture',
    (tester) async {
      final doc = CanvasDoc();
      doc.apply(_update([_gallery(3)]), open: false);
      await _pump(tester, doc);
      await tester.tap(find.byKey(const ValueKey('canvas-gallery-item-0')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('canvas-fullscreen-gallery')),
        findsOneWidget,
      );
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.drag(
        find.byKey(const ValueKey('canvas-fullscreen-gallery')),
        const Offset(-300, 0),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('canvas-fullscreen-close')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('canvas-fullscreen-gallery')),
        findsNothing,
      );
      expect(_counterText(tester), '2/3');
      await _end(tester);
    },
  );
}
