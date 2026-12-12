import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/blob_content.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/home_feed.dart';
import 'package:terminal_launcher/ui/launcher_palette.dart';
import 'package:terminal_launcher/ui/rail.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:terminal_launcher/ui/voice_ui.dart';

const _canvasSize = Size(412, 892);
const _pixelRatio = 2.0;
const _channelTolerance = 28;

class _DiffRecord {
  const _DiffRecord({
    required this.name,
    required this.figmaSource,
    required this.region,
    required this.meanAbsRgb,
    required this.pctWithinTol,
    required this.maxChannelDiff,
  });

  final String name;
  final String figmaSource;
  final String region;
  final double meanAbsRgb;
  final double pctWithinTol;
  final int maxChannelDiff;

  String toMarkdownRow() =>
      '| $name | `$figmaSource` | `$region` | ${meanAbsRgb.toStringAsFixed(2)} / 255 (${(meanAbsRgb / 255 * 100).toStringAsFixed(2)}%) | ${pctWithinTol.toStringAsFixed(1)}% | $maxChannelDiff |';
}

Directory? _findFigmaPngDir() {
  final env = Platform.environment['TL_FIGMA_PNG_DIR'];
  if (env != null && env.isNotEmpty) {
    final d = Directory(env);
    return d.existsSync() ? d : null;
  }
  var cur = Directory.current;
  for (var i = 0; i < 4; i++) {
    final candidate = Directory('${cur.path}/tl-figma-export/pngs');
    if (candidate.existsSync()) return candidate;
    final parent = cur.parent;
    if (parent.path == cur.path) break;
    cur = parent;
  }
  return null;
}

Future<ui.Image> _decodePng(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec.dispose();
  }
}

Future<Uint8List> _cropAndScaleRgba(
  ui.Image src,
  Rect srcRect,
  int dstWidth,
  int dstHeight,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawImageRect(
    src,
    srcRect,
    Rect.fromLTWH(0, 0, dstWidth.toDouble(), dstHeight.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    final out = await picture.toImage(dstWidth, dstHeight);
    try {
      final bd = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
      return bd!.buffer.asUint8List();
    } finally {
      out.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Uint8List _cropRawRgba(
  Uint8List rgba,
  int srcWidth,
  int x,
  int y,
  int cropWidth,
  int cropHeight,
) {
  final out = Uint8List(cropWidth * cropHeight * 4);
  for (var row = 0; row < cropHeight; row++) {
    final srcOffset = ((y + row) * srcWidth + x) * 4;
    final dstOffset = row * cropWidth * 4;
    out.setRange(dstOffset, dstOffset + cropWidth * 4, rgba, srcOffset);
  }
  return out;
}

({double meanAbsRgb, double pctWithinTol, int maxChannelDiff}) _compareRgba(
  Uint8List a,
  Uint8List b, {
  int channelTolerance = _channelTolerance,
}) {
  assert(a.length == b.length);
  final pixelCount = a.length ~/ 4;
  var sumAbs = 0;
  var withinTol = 0;
  var maxDiff = 0;
  for (var i = 0; i < a.length; i += 4) {
    final dr = (a[i] - b[i]).abs();
    final dg = (a[i + 1] - b[i + 1]).abs();
    final db = (a[i + 2] - b[i + 2]).abs();
    sumAbs += dr + dg + db;
    final pxMax = math.max(dr, math.max(dg, db));
    if (pxMax > maxDiff) maxDiff = pxMax;
    if (pxMax <= channelTolerance) withinTol++;
  }
  return (
    meanAbsRgb: sumAbs / (pixelCount * 3),
    pctWithinTol: (withinTol * 100.0) / pixelCount,
    maxChannelDiff: maxDiff,
  );
}

Future<({Uint8List png, Uint8List rgba, int width, int height})> _capture(
  WidgetTester tester,
  GlobalKey boundaryKey, {
  double pixelRatio = _pixelRatio,
}) async {
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  late Uint8List png;
  late Uint8List rgba;
  late int width;
  late int height;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    try {
      width = image.width;
      height = image.height;
      final pngData = await image.toByteData(format: ui.ImageByteFormat.png);
      final rgbaData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      png = pngData!.buffer.asUint8List();
      rgba = rgbaData!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  });
  expect(png.length, greaterThan(8));
  expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  return (png: png, rgba: rgba, width: width, height: height);
}

/// Measures the vertical span [minY, maxY] of pixels differing from [bgRgb].
({int minY, int maxY, int minX, int maxX}) _inkBounds(
  Uint8List rgba,
  int width,
  int height,
  List<int> bgRgb, {
  int threshold = 6,
}) {
  var minY = height;
  var maxY = -1;
  var minX = width;
  var maxX = -1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final dr = (rgba[i] - bgRgb[0]).abs();
      final dg = (rgba[i + 1] - bgRgb[1]).abs();
      final db = (rgba[i + 2] - bgRgb[2]).abs();
      if (dr > threshold || dg > threshold || db > threshold) {
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
      }
    }
  }
  return (minY: minY, maxY: maxY, minX: minX, maxX: maxX);
}

bool _hasColourNear(
  Uint8List rgba,
  Color target, {
  int tolerance = 18,
}) {
  final tr = (target.r * 255).round();
  final tg = (target.g * 255).round();
  final tb = (target.b * 255).round();
  for (var i = 0; i < rgba.length; i += 4) {
    if ((rgba[i] - tr).abs() <= tolerance &&
        (rgba[i + 1] - tg).abs() <= tolerance &&
        (rgba[i + 2] - tb).abs() <= tolerance) {
      return true;
    }
  }
  return false;
}

Widget _wrapTheme(Widget child) => UiApp(
      theme: UiThemeName.cocoaDark,
      home: UiTheme(
        data: launcherTheme(const Settings(), solid: true),
        child: child,
      ),
    );

Widget _railBlobSurface({
  required GlobalKey boundaryKey,
  required LayerLink link,
  required bool open,
  required double width,
  required Widget child,
  required Color backdrop,
  bool showStats = true,
  Color? tone,
}) =>
    _wrapTheme(
      Center(
        child: RepaintBoundary(
          key: boundaryKey,
          child: SizedBox(
            width: _canvasSize.width,
            height: _canvasSize.height,
            child: ColoredBox(
              color: backdrop,
              child: Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 770,
                    height: railHeight,
                    child: DotRail(
                      usage: ValueNotifier<SystemUsage?>(
                        showStats
                            ? const SystemUsage(
                                ramUsed: 70,
                                ramTotal: 100,
                                storageUsed: 76,
                                storageTotal: 100,
                                cpu: 23,
                              )
                            : null,
                      ),
                      dots: 4,
                      tab: CompositedTransformTarget(
                        link: link,
                        child: const RailTab(tabs: 3, active: null),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: RailBlob(
                      link: link,
                      open: open,
                      width: width,
                      pillWidth: railStemWidth(4),
                      pill: const RailTab(tabs: 3, active: null, merged: true),
                      tone: tone,
                      child: child,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  final pngDir = _findFigmaPngDir();
  final figmaCache = <String, ui.Image>{};
  final diffs = <_DiffRecord>[];

  Future<ui.Image?> loadFigma(WidgetTester tester, String fileName) async {
    if (pngDir == null) return null;
    final cached = figmaCache[fileName];
    if (cached != null) return cached;
    final file = File('${pngDir.path}/$fileName');
    if (!file.existsSync()) return null;
    late ui.Image img;
    await tester.runAsync(() async {
      img = await _decodePng(file.readAsBytesSync());
    });
    figmaCache[fileName] = img;
    return img;
  }

  Future<void> compareWithFigma(
    WidgetTester tester, {
    required String name,
    required String fileName,
    required Rect srcRect2x,
    required Uint8List renderedRgba,
    required int width,
    required int height,
    required double maxMeanAbsRgb,
    required double minPctWithinTol,
  }) async {
    final figmaImg = await loadFigma(tester, fileName);
    if (figmaImg == null) return;
    late Uint8List figmaRgba;
    await tester.runAsync(() async {
      figmaRgba = await _cropAndScaleRgba(figmaImg, srcRect2x, width, height);
    });
    final stats = _compareRgba(renderedRgba, figmaRgba);
    diffs.add(
      _DiffRecord(
        name: name,
        figmaSource: fileName,
        region:
            '${srcRect2x.left.toInt()},${srcRect2x.top.toInt()} ${srcRect2x.width.toInt()}x${srcRect2x.height.toInt()}',
        meanAbsRgb: stats.meanAbsRgb,
        pctWithinTol: stats.pctWithinTol,
        maxChannelDiff: stats.maxChannelDiff,
      ),
    );
    expect(
      stats.meanAbsRgb,
      lessThanOrEqualTo(maxMeanAbsRgb),
      reason: '$name mean RGB diff ${stats.meanAbsRgb.toStringAsFixed(2)} exceeded $maxMeanAbsRgb',
    );
    expect(
      stats.pctWithinTol,
      greaterThanOrEqualTo(minPctWithinTol),
      reason: '$name within-tolerance ${stats.pctWithinTol.toStringAsFixed(1)}% below $minPctWithinTol%',
    );
  }

  tearDownAll(() {
    for (final img in figmaCache.values) {
      img.dispose();
    }
    figmaCache.clear();
    if (diffs.isNotEmpty) {
      debugPrint('--- FIGMA GOLDEN DIFF SUMMARY (${diffs.length} checks) ---');
      debugPrint('| Case | Figma Export | Crop (2x px) | Mean Abs RGB Diff | Pixels <= $_channelTolerance | Max Channel Diff |');
      debugPrint('|---|---|---|---|---|---|');
      for (final d in diffs) {
        debugPrint(d.toMarkdownRow());
      }
      debugPrint('--- END SUMMARY ---');
    } else {
      debugPrint('External Figma PNG directory not found; ran geometry/colour/timestamp checks only.');
    }
  });

  group('RailBlob + AgentBlobContent all 10 states vs 004_Blob_states_agent_status', () {
    final specs = <({
      ActivityState state,
      String title,
      String detail,
      ({int done, int total})? steps,
      bool stickyTone,
      double y1x,
      Color expectedAccent,
    })>[
      (
        state: ActivityState.thinking,
        title: 'thinking',
        detail: '~1.2k tokens · 8s',
        steps: null,
        stickyTone: false,
        y1x: 82,
        expectedAccent: const Color(0xffb69cff),
      ),
      (
        state: ActivityState.running,
        title: r'$ flutter test',
        detail: 'project · 3 of 12',
        steps: (done: 3, total: 12),
        stickyTone: false,
        y1x: 184,
        expectedAccent: const Color(0xffff7d93),
      ),
      (
        state: ActivityState.reading,
        title: 'reading',
        detail: 'lib/home/rail.dart',
        steps: null,
        stickyTone: false,
        y1x: 286,
        expectedAccent: const Color(0xff7cc0ff),
      ),
      (
        state: ActivityState.editing,
        title: 'editing 2 files',
        detail: 'rail.dart, blob_shape.dart',
        steps: null,
        stickyTone: false,
        y1x: 388,
        expectedAccent: const Color(0xffffc861),
      ),
      (
        state: ActivityState.copying,
        title: 'copying',
        detail: 'photo.jpg → ~/wallpapers',
        steps: null,
        stickyTone: false,
        y1x: 490,
        expectedAccent: const Color(0xff7cc0ff),
      ),
      (
        state: ActivityState.web,
        title: 'searching web',
        detail: 'flutter spring animation',
        steps: null,
        stickyTone: false,
        y1x: 592,
        expectedAccent: const Color(0xff7cc0ff),
      ),
      (
        state: ActivityState.subAgent,
        title: '2 helpers working',
        detail: 'codex · agy',
        steps: null,
        stickyTone: false,
        y1x: 694,
        expectedAccent: const Color(0xffb69cff),
      ),
      (
        state: ActivityState.needsYou,
        title: 'needs you',
        detail: 'approve git push? tap to answer',
        steps: null,
        stickyTone: true,
        y1x: 796,
        expectedAccent: const Color(0xffffc861),
      ),
      (
        state: ActivityState.done,
        title: 'done',
        detail: '12 of 12 passed · 2m 14s',
        steps: null,
        stickyTone: false,
        y1x: 898,
        expectedAccent: const Color(0xffff7d93),
      ),
      (
        state: ActivityState.failed,
        title: 'failed',
        detail: 'flutter test · 2 failing',
        steps: null,
        stickyTone: true,
        y1x: 1000,
        expectedAccent: const Color(0xffff8e8e),
      ),
    ];

    for (final spec in specs) {
      testWidgets('blob state: ${spec.state.name}', (tester) async {
        await tester.binding.setSurfaceSize(_canvasSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final key = GlobalKey();
        final link = LayerLink();
        final activity = AgentActivity(
          spec.state,
          title: spec.title,
          detail: spec.detail,
          steps: spec.steps,
        );

        await tester.pumpWidget(
          _railBlobSurface(
            boundaryKey: key,
            link: link,
            open: true,
            width: 300,
            backdrop: const Color(0xff000000),
            showStats: false,
            tone: spec.stickyTone ? spec.expectedAccent : null,
            child: AgentBlobContent(activity: activity),
          ),
        );
        // First pump anchors the SpringSimulation ticker at t = 0.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));

        expect(find.byKey(const ValueKey('rail-blob')), findsOneWidget);
        expect(find.text(spec.title), findsOneWidget);
        expect(find.text(spec.detail), findsOneWidget);
        final blobRect = tester.getRect(find.byKey(const ValueKey('rail-blob')));
        expect(blobRect.width, 300.0);
        expect(blobRect.bottom, 790.0);
        expect(blobRect.height, inInclusiveRange(60.0, 90.0));

        final cap = await _capture(tester, key);
        // Crop 300x76 board cell aligned at bottom y=792 (stem at y=774..788, +2px margin like 004).
        const cropX = 56 * 2;
        const cropY = (792 - 76) * 2;
        const cropW = 300 * 2;
        const cropH = 76 * 2;
        final crop = _cropRawRgba(cap.rgba, cap.width, cropX, cropY, cropW, cropH);

        expect(_hasColourNear(crop, LauncherPalette.cocoa.raised, tolerance: 6), isTrue);
        expect(_hasColourNear(crop, spec.expectedAccent, tolerance: 24), isTrue);

        await compareWithFigma(
          tester,
          name: 'AgentBlob (${spec.state.name})',
          fileName: '004_Blob_states_agent_status.png',
          srcRect2x: Rect.fromLTWH(360, spec.y1x * 2, 600, 152),
          renderedRgba: crop,
          width: cropW,
          height: cropH,
          maxMeanAbsRgb: 50.0,
          minPctWithinTol: 55.0,
        );
      });
    }
  });

  group('CommandBlobContent & HistoryBlobContent', () {
    testWidgets('CommandBlobContent vs 018_Proto_Command_output', (tester) async {
      await tester.binding.setSurfaceSize(_canvasSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final key = GlobalKey();
      final link = LayerLink();
      final entry = FeedEntry(
        const LogLine('run task', LineKind.command),
        const [LogLine('running command...')],
      );

      await tester.pumpWidget(
        _railBlobSurface(
          boundaryKey: key,
          link: link,
          open: true,
          width: 300,
          backdrop: const Color(0xff161311),
          child: CommandBlobContent(entry: entry, running: true),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));

      final blobRect = tester.getRect(find.byKey(const ValueKey('rail-blob')));
      expect(blobRect.width, 300.0);
      expect(blobRect.bottom, 790.0);
      expect(find.text(r'$ run task'), findsOneWidget);
      expect(find.text('running command...'), findsOneWidget);

      final cap = await _capture(tester, key);
      const cropX = 56 * 2;
      const cropY = 707 * 2;
      const cropW = 300 * 2;
      const cropH = 83 * 2;
      final crop = _cropRawRgba(cap.rgba, cap.width, cropX, cropY, cropW, cropH);

      expect(_hasColourNear(crop, LauncherPalette.cocoa.raised, tolerance: 6), isTrue);
      expect(_hasColourNear(crop, const Color(0xffff7d93), tolerance: 24), isTrue);

      await compareWithFigma(
        tester,
        name: 'CommandBlobContent',
        fileName: '018_Proto_Command_output.png',
        srcRect2x: const Rect.fromLTWH(112, 1414, 600, 166),
        renderedRgba: crop,
        width: cropW,
        height: cropH,
        maxMeanAbsRgb: 40.0,
        minPctWithinTol: 65.0,
      );
    });

    testWidgets('HistoryBlobContent vs 019_Proto_History', (tester) async {
      await tester.binding.setSurfaceSize(_canvasSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final key = GlobalKey();
      final link = LayerLink();
      final entries = [
        FeedEntry(
          const LogLine('run browser', LineKind.command),
          const [LogLine('launched Browser')],
        ),
        FeedEntry(
          const LogLine('run mail', LineKind.command),
          const [LogLine('launched Mail')],
        ),
        FeedEntry(
          const LogLine('run build', LineKind.command),
          const [LogLine('built release · 2m 14s')],
        ),
        FeedEntry(
          const LogLine('run task', LineKind.command),
          const [LogLine('running command...')],
        ),
      ];

      await tester.pumpWidget(
        _railBlobSurface(
          boundaryKey: key,
          link: link,
          open: true,
          width: 340,
          backdrop: const Color(0xff161311),
          child: HistoryBlobContent(entries: entries, runningLast: true),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));

      final blobRect = tester.getRect(find.byKey(const ValueKey('rail-blob')));
      expect(blobRect.width, 340.0);
      expect(blobRect.bottom, 790.0);
      expect(blobRect.height, inInclusiveRange(210.0, 280.0));
      expect(find.text('history'), findsOneWidget);
      expect(find.text('swipe down to close'), findsOneWidget);

      final cap = await _capture(tester, key);
      const cropX = 36 * 2;
      const cropY = 528 * 2;
      const cropW = 340 * 2;
      const cropH = 262 * 2;
      final crop = _cropRawRgba(cap.rgba, cap.width, cropX, cropY, cropW, cropH);

      expect(_hasColourNear(crop, LauncherPalette.cocoa.raised, tolerance: 6), isTrue);
      expect(
        _hasColourNear(
          crop,
          Color.lerp(LauncherPalette.cocoa.raised, StatusColours.done, 0.80)!,
          tolerance: 24,
        ),
        isTrue,
      );
      expect(_hasColourNear(crop, const Color(0xffff7d93), tolerance: 24), isTrue);

      await compareWithFigma(
        tester,
        name: 'HistoryBlobContent',
        fileName: '019_Proto_History.png',
        srcRect2x: const Rect.fromLTWH(72, 1056, 680, 524),
        renderedRgba: crop,
        width: cropW,
        height: cropH,
        maxMeanAbsRgb: 40.0,
        minPctWithinTol: 65.0,
      );
    });
  });

  group('Seq — agent open animation timestamps', () {
    testWidgets('mid (~133ms), peak overshoot (~300ms), settled (~650ms)', (tester) async {
      await tester.binding.setSurfaceSize(_canvasSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final key = GlobalKey();
      final link = LayerLink();
      const activity = AgentActivity(
        ActivityState.running,
        title: 'agent · running tests',
        detail: 'project-core · step 3 of 12',
        steps: (done: 3, total: 12),
      );

      await tester.pumpWidget(
        _railBlobSurface(
          boundaryKey: key,
          link: link,
          open: true,
          width: 300,
          backdrop: const Color(0xff161311),
          child: const AgentBlobContent(activity: activity),
        ),
      );
      // Anchor the SpringSimulation ticker at t = 0 before advancing.
      await tester.pump();

      const cropX = 56 * 2;
      const cropY = 707 * 2;
      const cropW = 300 * 2;
      const cropH = 83 * 2;
      // Measure blob body above the DotRail row (y = 707..768 -> 122px at 2x).
      const bodyH = 61 * 2;
      const bg = [0x16, 0x13, 0x11];

      // 133ms: mid expansion (Seq — agent open 4).
      await tester.pump(const Duration(milliseconds: 133));
      final capMid = await _capture(tester, key);
      final cropMid = _cropRawRgba(capMid.rgba, capMid.width, cropX, cropY, cropW, cropH);
      final boundsMid = _inkBounds(cropMid, cropW, bodyH, bg);
      final midWidth = boundsMid.maxX - boundsMid.minX;
      final midHeight = boundsMid.maxY - boundsMid.minY;
      expect(midWidth, inInclusiveRange(360, 580), reason: 'mid width should be partially expanded');
      expect(midHeight, inInclusiveRange(60, 122), reason: 'mid height should be partially expanded');

      await compareWithFigma(
        tester,
        name: 'Seq agent open mid (~133ms)',
        fileName: '025_Seq_agent_open_4.png',
        srcRect2x: const Rect.fromLTWH(112, 1414, 600, 166),
        renderedRgba: cropMid,
        width: cropW,
        height: cropH,
        maxMeanAbsRgb: 65.0,
        minPctWithinTol: 35.0,
      );

      // 300ms: peak overshoot (Seq — agent open 9).
      await tester.pump(const Duration(milliseconds: 167));
      final capPeak = await _capture(tester, key);
      final cropPeak = _cropRawRgba(capPeak.rgba, capPeak.width, cropX, cropY, cropW, cropH);
      final boundsPeak = _inkBounds(cropPeak, cropW, bodyH, bg);
      final peakWidth = boundsPeak.maxX - boundsPeak.minX;

      await compareWithFigma(
        tester,
        name: 'Seq agent open peak (~300ms)',
        fileName: '030_Seq_agent_open_9.png',
        srcRect2x: const Rect.fromLTWH(112, 1414, 600, 166),
        renderedRgba: cropPeak,
        width: cropW,
        height: cropH,
        maxMeanAbsRgb: 45.0,
        minPctWithinTol: 60.0,
      );

      // 650ms: settled (Proto — Agent working).
      await tester.pump(const Duration(milliseconds: 350));
      final capSettled = await _capture(tester, key);
      final cropSettled = _cropRawRgba(capSettled.rgba, capSettled.width, cropX, cropY, cropW, cropH);
      final boundsSettled = _inkBounds(cropSettled, cropW, bodyH, bg);
      final settledWidth = boundsSettled.maxX - boundsSettled.minX;

      expect(peakWidth, greaterThan(midWidth));
      expect(settledWidth, greaterThanOrEqualTo(590));
      // Spring overshoots above settled top edge (smaller minY = taller).
      expect(
        boundsPeak.minY,
        lessThanOrEqualTo(boundsSettled.minY),
        reason: '300ms peak overshoot should reach at least as high as settled 650ms',
      );

      await compareWithFigma(
        tester,
        name: 'Seq agent open settled (~650ms)',
        fileName: '017_Proto_Agent_working.png',
        srcRect2x: const Rect.fromLTWH(112, 1414, 600, 166),
        renderedRgba: cropSettled,
        width: cropW,
        height: cropH,
        maxMeanAbsRgb: 45.0,
        minPctWithinTol: 60.0,
      );
    });
  });

  group('VoiceRailLine states vs 007_Rail_voice_states & 020_Proto_Voice_muted', () {
    final voiceSpecs = <({
      String label,
      VoicePhase phase,
      bool working,
      bool muted,
      String fileName,
      Rect srcRect2x,
      Color expectedWaveColour,
      Color backdrop,
    })>[
      (
        label: 'listening',
        phase: VoicePhase.listening,
        working: false,
        muted: false,
        fileName: '007_Rail_voice_states.png',
        srcRect2x: const Rect.fromLTWH(560, 316, 480, 88),
        expectedWaveColour: VoiceColours.listening,
        backdrop: const Color(0xff000000),
      ),
      (
        label: 'thinking',
        phase: VoicePhase.thinking,
        working: false,
        muted: false,
        fileName: '007_Rail_voice_states.png',
        srcRect2x: const Rect.fromLTWH(560, 468, 480, 88),
        expectedWaveColour: VoiceColours.thinking,
        backdrop: const Color(0xff000000),
      ),
      (
        label: 'speaking',
        phase: VoicePhase.speaking,
        working: false,
        muted: false,
        fileName: '007_Rail_voice_states.png',
        srcRect2x: const Rect.fromLTWH(560, 620, 480, 88),
        expectedWaveColour: VoiceColours.speaking,
        backdrop: const Color(0xff000000),
      ),
      (
        label: 'working',
        phase: VoicePhase.thinking,
        working: true,
        muted: false,
        fileName: '007_Rail_voice_states.png',
        srcRect2x: const Rect.fromLTWH(560, 772, 480, 88),
        expectedWaveColour: VoiceColours.working,
        backdrop: const Color(0xff000000),
      ),
      (
        label: 'muted',
        phase: VoicePhase.listening,
        working: false,
        muted: true,
        fileName: '020_Proto_Voice_muted.png',
        srcRect2x: const Rect.fromLTWH(316, 1536, 192, 44),
        expectedWaveColour: VoiceColours.mutedLine,
        backdrop: const Color(0xff161311),
      ),
    ];

    for (final v in voiceSpecs) {
      testWidgets('VoiceRailLine: ${v.label}', (tester) async {
        await tester.binding.setSurfaceSize(const Size(120, 40));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final key = GlobalKey();
        await tester.pumpWidget(
          _wrapTheme(
            ColoredBox(
              color: v.backdrop,
              child: Center(
                child: RepaintBoundary(
                  key: key,
                  child: ColoredBox(
                    color: v.backdrop,
                    child: RailTab(
                      tabs: 3,
                      active: null,
                      voice: VoiceRailLine(
                        phase: v.phase,
                        working: v.working,
                        muted: v.muted,
                      ),
                      voiceTone: voiceColour(
                        v.phase,
                        muted: v.muted,
                        working: v.working,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        final tabRect = tester.getRect(find.byKey(const ValueKey('rail-tab')));
        expect(tabRect.width, 96.0);
        expect(tabRect.height, 16.0);
        expect(find.byKey(const ValueKey('voice-rail-line')), findsOneWidget);
        if (v.muted) {
          // Muted does not keep ticking animations.
          expect(tester.binding.transientCallbackCount, 0);
        }

        final cap = await _capture(tester, key);
        expect(_hasColourNear(cap.rgba, LauncherPalette.cocoa.raised, tolerance: 8), isTrue);
        expect(_hasColourNear(cap.rgba, v.expectedWaveColour, tolerance: 36), isTrue);

        await compareWithFigma(
          tester,
          name: 'VoiceRailLine (${v.label})',
          fileName: v.fileName,
          srcRect2x: v.srcRect2x,
          renderedRgba: cap.rgba,
          width: cap.width,
          height: cap.height,
          maxMeanAbsRgb: 32.0,
          minPctWithinTol: 50.0,
        );
      });
    }
  });
}
