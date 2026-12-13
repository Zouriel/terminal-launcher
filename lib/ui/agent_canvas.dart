import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/contracts.dart';
import 'agent_viewer.dart';

// `phone show`'s canvas in the launcher's agent blob: one scrolling document
// the agent writes into. Text (Markdown, parsed on the Android side), galleries
// of pictures, videos and PDFs stack top to bottom; each show appends. The
// card over other apps (PillViewer.kt) draws the same blocks.

/// A piece of inline text in one style.
class CanvasRun {
  const CanvasRun(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.code = false,
    this.strike = false,
    this.link,
  });
  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final bool strike;
  final String? link;

  static List<CanvasRun> listFrom(Object? raw) => [
    if (raw is List)
      for (final r in raw)
        if (r is Map && r['text'] is String)
          CanvasRun(
            r['text'] as String,
            bold: r['bold'] == true,
            italic: r['italic'] == true,
            code: r['code'] == true,
            strike: r['strike'] == true,
            link: r['link'] is String ? r['link'] as String : null,
          ),
  ];

  String get plain => text;
}

/// One Markdown block of a text block: `t` is h, p, li, quote, code, hr or table.
class CanvasNode {
  const CanvasNode(
    this.t, {
    this.level = 0,
    this.marker = '',
    this.depth = 0,
    this.runs = const [],
    this.lang = '',
    this.text = '',
    this.align = const [],
    this.rows = const [],
  });
  final String t;
  final int level;
  final String marker;
  final int depth;
  final List<CanvasRun> runs;
  final String lang;
  final String text;
  final List<String> align;
  final List<List<List<CanvasRun>>> rows;

  static CanvasNode? from(Object? raw) {
    if (raw is! Map || raw['t'] is! String) return null;
    int i(String k) => raw[k] is num ? (raw[k] as num).toInt() : 0;
    String s(String k) => raw[k] is String ? raw[k] as String : '';
    return CanvasNode(
      raw['t'] as String,
      level: i('level'),
      marker: s('marker'),
      depth: i('depth'),
      runs: CanvasRun.listFrom(raw['runs']),
      lang: s('lang'),
      text: s('text'),
      align: [
        if (raw['align'] is List)
          for (final a in raw['align'] as List) '$a',
      ],
      rows: [
        if (raw['rows'] is List)
          for (final row in raw['rows'] as List)
            if (row is List) [for (final cell in row) CanvasRun.listFrom(cell)],
      ],
    );
  }
}

/// A picture in a gallery: a stored file or a link.
class CanvasImage {
  const CanvasImage({this.path, this.url, this.caption = ''});
  final String? path;
  final String? url;
  final String caption;
}

sealed class CanvasBlock {
  const CanvasBlock(this.id);
  final String id;

  static CanvasBlock? from(Object? raw) {
    if (raw is! Map || raw['type'] is! String) return null;
    final id = raw['id'] is String ? raw['id'] as String : '';
    String s(String k) => raw[k] is String ? raw[k] as String : '';
    List<String> strings(String k) => [
      if (raw[k] is List)
        for (final v in raw[k] as List)
          if (v is String) v,
    ];
    switch (raw['type']) {
      case 'text':
        final nodes = [
          if (raw['nodes'] is List)
            for (final n in raw['nodes'] as List) ?CanvasNode.from(n),
        ];
        return CanvasTextBlock(id, nodes, truncated: raw['truncated'] == true);
      case 'mono':
        return CanvasMonoBlock(
          id,
          s('text'),
          truncated: raw['truncated'] == true,
        );
      case 'gallery':
        final images = [
          if (raw['images'] is List)
            for (final im in raw['images'] as List)
              if (im is Map && (im['path'] is String || im['url'] is String))
                CanvasImage(
                  path: im['path'] is String ? im['path'] as String : null,
                  url: im['url'] is String ? im['url'] as String : null,
                  caption: im['caption'] is String
                      ? im['caption'] as String
                      : '',
                ),
        ];
        return images.isEmpty ? null : CanvasGalleryBlock(id, images);
      case 'video':
        final headers = <String, String>{
          if (raw['headers'] is Map)
            for (final e in (raw['headers'] as Map).entries)
              if (e.key is String && e.value is String)
                e.key as String: e.value as String,
        };
        final path = raw['path'] is String ? raw['path'] as String : null;
        final urls = strings('urls');
        if (path == null && urls.isEmpty) return null;
        return CanvasVideoBlock(
          id,
          path: path,
          urls: urls,
          headers: headers,
          title: s('title'),
          caption: s('caption'),
          page: raw['page'] is String ? raw['page'] as String : null,
        );
      case 'pdf':
        final pages = strings('pages');
        if (pages.isEmpty) return null;
        final count = raw['pageCount'] is num
            ? (raw['pageCount'] as num).toInt()
            : pages.length;
        return CanvasPdfBlock(
          id,
          path: s('path'),
          name: s('name'),
          pages: pages,
          pageCount: math.max(count, pages.length),
          caption: s('caption'),
        );
      case 'notice':
        return CanvasNoticeBlock(id, s('text'));
    }
    return null;
  }
}

class CanvasTextBlock extends CanvasBlock {
  const CanvasTextBlock(super.id, this.nodes, {this.truncated = false});
  final List<CanvasNode> nodes;
  final bool truncated;
}

class CanvasMonoBlock extends CanvasBlock {
  const CanvasMonoBlock(super.id, this.text, {this.truncated = false});
  final String text;
  final bool truncated;
}

class CanvasGalleryBlock extends CanvasBlock {
  const CanvasGalleryBlock(super.id, this.images);
  final List<CanvasImage> images;
}

class CanvasVideoBlock extends CanvasBlock {
  const CanvasVideoBlock(
    super.id, {
    this.path,
    this.urls = const [],
    this.headers = const {},
    this.title = '',
    this.caption = '',
    this.page,
  });
  final String? path;
  final List<String> urls;
  final Map<String, String> headers;
  final String title;
  final String caption;
  final String? page;

  CanvasVideoSource get source =>
      CanvasVideoSource(path: path, urls: urls, headers: headers);

  /// One file or one stream can be saved; a video and audio pair can't.
  bool get savable => path != null || urls.length == 1;

  CanvasMediaRef get ref => CanvasMediaRef(
    kind: 'video',
    path: path,
    url: path == null && urls.isNotEmpty ? urls.first : null,
    page: page,
    headers: headers,
  );
}

class CanvasPdfBlock extends CanvasBlock {
  const CanvasPdfBlock(
    super.id, {
    required this.path,
    required this.name,
    required this.pages,
    required this.pageCount,
    this.caption = '',
  });
  final String path;
  final String name;
  final List<String> pages;
  final int pageCount;
  final String caption;
}

class CanvasNoticeBlock extends CanvasBlock {
  const CanvasNoticeBlock(super.id, this.text);
  final String text;
}

/// What one `phone show` adds.
class CanvasUpdate {
  const CanvasUpdate(this.blocks, {this.title = '', this.fresh = false});
  final List<CanvasBlock> blocks;
  final String title;
  final bool fresh;

  static const eventPrefix = 'agentShow:';

  /// An `agentShow:{json}` platform event; null when [event] isn't one (or is broken).
  static CanvasUpdate? fromEvent(String event) {
    if (!event.startsWith(eventPrefix)) return null;
    try {
      final map = jsonDecode(event.substring(eventPrefix.length));
      if (map is! Map || map['blocks'] is! List) return null;
      final blocks = [
        for (final b in map['blocks'] as List) ?CanvasBlock.from(b),
      ];
      if (blocks.isEmpty) return null;
      return CanvasUpdate(
        blocks,
        title: map['title'] is String ? map['title'] as String : '',
        fresh: map['new'] == true,
      );
    } on FormatException {
      return null;
    }
  }
}

/// The open canvas: a title and its blocks in order.
class CanvasDoc {
  CanvasDoc({this.title = '', List<CanvasBlock>? blocks})
    : blocks = blocks ?? [];
  String title;
  final List<CanvasBlock> blocks;

  /// A long session can't grow without bound: past this the oldest go.
  static const maxBlocks = 200;

  /// Applies [update]: a fresh one (or one while the canvas isn't [open])
  /// replaces everything, any other appends. Returns the index of the
  /// update's first block (where the viewer scrolls to).
  int apply(CanvasUpdate update, {required bool open}) {
    if (update.fresh || !open) {
      blocks.clear();
      title = '';
    }
    if (update.title.isNotEmpty) title = update.title;
    blocks.addAll(update.blocks);
    final drop = math.max(0, blocks.length - maxBlocks);
    if (drop > 0) blocks.removeRange(0, drop);
    return math.max(0, blocks.length - update.blocks.length);
  }
}

/// The canvas in the rail blob. [revision] changes on every update; the
/// block at [focus] is scrolled into view after it.
class AgentCanvas extends StatefulWidget {
  const AgentCanvas({
    super.key,
    required this.doc,
    this.revision = 0,
    this.focus,
    this.media,
    this.snapshotPlatform,
    this.onOpenLink,
    this.onClose,
    this.selectionEnabled = true,
  });
  final CanvasDoc doc;
  final int revision;
  final int? focus;
  final CanvasMediaPlatform? media;
  final CanvasSnapshotPlatform? snapshotPlatform;

  /// Opens a link tapped in the text; false (or none) copies it instead.
  final Future<bool> Function(String url)? onOpenLink;
  final VoidCallback? onClose;

  /// The rail anchor is replaced while changing tabs. Selection overlays use
  /// global geometry, so they are deliberately absent during that flight.
  final bool selectionEnabled;

  @override
  State<AgentCanvas> createState() => _AgentCanvasState();
}

class _AgentCanvasState extends State<AgentCanvas> {
  final _scroll = ScrollController();
  final _viewport = GlobalKey();
  final _snapshot = GlobalKey();
  final _keys = <String, GlobalKey>{};
  final _players = <_VideoController>{};
  String? _message;
  Timer? _messageTimer;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_checkVisible);
    widget.snapshotPlatform?.setCanvasSnapshotter(_writeSnapshot);
    _focusLater();
  }

  @override
  void didUpdateWidget(AgentCanvas old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision) _focusLater();
  }

  @override
  void dispose() {
    widget.snapshotPlatform?.setCanvasSnapshotter(null);
    _messageTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<bool> _writeSnapshot(String path) async {
    try {
      final pixelRatio = MediaQuery.devicePixelRatioOf(context);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return false;
      final boundary =
          _snapshot.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null || !boundary.hasSize) return false;
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (bytes == null) return false;
      final output = File(path);
      await output.parent.create(recursive: true);
      await output.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _focusLater() {
    final at = widget.focus;
    if (at == null || at <= 0 || at >= widget.doc.blocks.length) return;
    final id = widget.doc.blocks[at].id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _keys[id]?.currentContext;
      final target = ctx?.findRenderObject();
      if (!mounted ||
          !_scroll.hasClients ||
          !_scroll.position.hasContentDimensions ||
          target is! RenderBox ||
          !target.attached ||
          !target.hasSize ||
          target.size.isEmpty)
        return;
      unawaited(
        Scrollable.ensureVisible(
          ctx!,
          duration: context.uiAnimate
              ? const Duration(milliseconds: 280)
              : Duration.zero,
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  void _say(String message) {
    if (!mounted) return;
    _messageTimer?.cancel();
    setState(() => _message = message);
    _messageTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _message = null);
    });
  }

  /// Only one video plays at a time.
  void _started(_VideoController playing) {
    for (final p in _players) {
      if (!identical(p, playing) && p.state.playing) unawaited(p.pause());
    }
  }

  /// A video scrolled out of view pauses.
  void _checkVisible() {
    final view = _viewport.currentContext?.findRenderObject();
    if (view is! RenderBox || !view.hasSize) return;
    final viewRect = view.localToGlobal(Offset.zero) & view.size;
    for (final p in _players) {
      if (!p.state.playing) continue;
      final box = p.context?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      final shown = rect.intersect(viewRect);
      final visible = shown.width > 0 && shown.height > 0
          ? shown.height / math.max(1, rect.height)
          : 0.0;
      if (visible < 0.25) unawaited(p.pause());
    }
  }

  Future<void> _openLink(String url) async {
    final open = widget.onOpenLink;
    if (open != null && await open(url)) return;
    await Clipboard.setData(ClipboardData(text: url));
    _say('link copied');
  }

  Future<void> _copyCanvas() async {
    final text = widget.doc.blocks
        .map(_blockMarkdown)
        .where((s) => s.isNotEmpty)
        .join('\n\n');
    await Clipboard.setData(ClipboardData(text: text));
    _say('copied');
  }

  String _blockMarkdown(CanvasBlock block) => switch (block) {
    CanvasTextBlock(:final nodes) => nodes.map(_nodeMarkdown).join('\n'),
    CanvasMonoBlock(:final text) => text,
    CanvasNoticeBlock(:final text) => text,
    CanvasGalleryBlock(:final images) =>
      images
          .map((i) => i.caption.isNotEmpty ? i.caption : i.url ?? '')
          .join('\n'),
    CanvasVideoBlock(:final title, :final caption, :final page) => [
      title,
      caption,
      page ?? '',
    ].where((s) => s.isNotEmpty).join('\n'),
    CanvasPdfBlock(:final name) => name,
  };

  String _nodeMarkdown(CanvasNode node) {
    final runs = node.runs.map((r) {
      var text = r.text;
      if (r.code) text = '`$text`';
      if (r.bold) text = '**$text**';
      if (r.italic) text = '*$text*';
      if (r.strike) text = '~~$text~~';
      return r.link == null ? text : '[$text](${r.link})';
    }).join();
    return switch (node.t) {
      'h' => '${List.filled(node.level, '#').join()} $runs',
      'li' => '${List.filled(node.depth, '  ').join()}${node.marker} $runs',
      'quote' => '> $runs',
      'code' =>
        '```' + (node.lang.isEmpty ? '' : node.lang) + '\n${node.text}\n```',
      'hr' => '---',
      'table' =>
        node.rows
            .map(
              (row) =>
                  '| ${row.map((cell) => cell.map((r) => r.text).join()).join(' | ')} |',
            )
            .join('\n'),
      _ => runs,
    };
  }

  Future<void> _save(CanvasMediaRef ref) async {
    final media = widget.media;
    if (media == null) return _say("can't save here");
    _say('saving…');
    try {
      _say(await media.saveMedia(ref));
    } catch (e) {
      _say(e is StateError ? e.message : "couldn't save it");
    }
  }

  Future<void> _share(CanvasMediaRef ref) async {
    final media = widget.media;
    if (media == null) return _say("can't share here");
    if (!await media.shareMedia(ref)) _say("couldn't share it");
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final style = context.uiText.code;
    final doc = widget.doc;
    final mq = MediaQuery.of(context);
    // With the keyboard up the blob sits higher (above the prompt and key
    // bar): it may only take the room left under the status bar.
    final room =
        mq.size.height -
        mq.viewInsets.bottom -
        mq.viewPadding.top -
        (mq.viewInsets.bottom > 0 ? 190 : 0);
    final maxBody = math.max(
      120.0,
      math.min(mq.size.height * AgentViewer.maxHeightFraction, room) - 40,
    );
    final live = doc.blocks.map((b) => b.id).toSet();
    _keys.removeWhere((id, _) => !live.contains(id));
    return RepaintBoundary(
      key: _snapshot,
      child: _CanvasScope(
        state: this,
        child: Padding(
          key: const ValueKey('agent-canvas'),
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 32,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _message ??
                            (doc.title.isNotEmpty ? doc.title : 'canvas'),
                        key: const ValueKey('agent-canvas-title'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: _message != null ? t.primary : t.textMuted,
                        ),
                      ),
                    ),
                    _Chip(
                      key: const ValueKey('agent-canvas-copy'),
                      icon: HugeIcons.strokeRoundedCopy01,
                      label: 'copy',
                      onTap: _copyCanvas,
                    ),
                    if (widget.onClose != null)
                      GestureDetector(
                        key: const ValueKey('agent-canvas-close'),
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onClose,
                        child: Semantics(
                          button: true,
                          label: 'close',
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            child: UiIcon(
                              HugeIcons.strokeRoundedCancel01,
                              size: 16,
                              color: t.textMuted,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxBody),
                child: SingleChildScrollView(
                  key: _viewport,
                  controller: _scroll,
                  // Keep ownership of vertical drags even when this document
                  // fits in the viewport.  The rail blob behind it has a
                  // drag-to-close gesture, so an idle scroll view must still
                  // enter the gesture arena rather than letting that gesture
                  // close the canvas.
                  physics: const AlwaysScrollableScrollPhysics(
                    parent: ClampingScrollPhysics(),
                  ),
                  padding: const EdgeInsets.only(right: 4),
                  child: widget.selectionEnabled
                      ? SelectableRegion(
                          // The launcher deliberately has no Material shell. Use
                          // the same widgets-only controls as the reply viewer.
                          // One region lets a selection cross text block boundaries.
                          selectionControls: ViewerDotHandles(t.primary),
                          contextMenuBuilder: (context, state) =>
                              ViewerCopyMenu(
                                state: state,
                                colour: t.primary,
                                fill: t.surfaceRaised,
                              ),
                          child: Column(
                            key: const ValueKey('agent-canvas-blocks'),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < doc.blocks.length; i++)
                                Padding(
                                  key: _keys.putIfAbsent(
                                    doc.blocks[i].id,
                                    GlobalKey.new,
                                  ),
                                  padding: EdgeInsets.only(
                                    top: i == 0 ? 0 : 12,
                                  ),
                                  child: _block(doc.blocks[i]),
                                ),
                            ],
                          ),
                        )
                      : Column(
                          key: const ValueKey('agent-canvas-blocks'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < doc.blocks.length; i++)
                              Padding(
                                key: _keys.putIfAbsent(
                                  doc.blocks[i].id,
                                  GlobalKey.new,
                                ),
                                padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
                                child: _block(doc.blocks[i]),
                              ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _block(CanvasBlock b) => switch (b) {
    CanvasTextBlock() => _TextBlock(
      key: ValueKey('canvas-text-${b.id}'),
      block: b,
    ),
    CanvasMonoBlock() => _MonoBlock(
      key: ValueKey('canvas-mono-${b.id}'),
      block: b,
    ),
    CanvasGalleryBlock() => _GalleryBlock(
      key: ValueKey('canvas-gallery-${b.id}'),
      images: b.images,
      refFor: (i) => CanvasMediaRef(
        kind: 'image',
        path: b.images[i].path,
        url: b.images[i].path == null ? b.images[i].url : null,
      ),
    ),
    CanvasPdfBlock() => _GalleryBlock(
      key: ValueKey('canvas-pdf-${b.id}'),
      images: [for (final p in b.pages) CanvasImage(path: p)],
      pdf: b,
      refFor: (_) => CanvasMediaRef(kind: 'pdf', path: b.path),
    ),
    CanvasVideoBlock() => _VideoBlock(
      key: ValueKey('canvas-video-${b.id}'),
      block: b,
    ),
    CanvasNoticeBlock() => _NoticeBlock(
      key: ValueKey('canvas-notice-${b.id}'),
      text: b.text,
    ),
  };
}

class _CanvasScope extends InheritedWidget {
  const _CanvasScope({required this.state, required super.child});
  final _AgentCanvasState state;

  static _AgentCanvasState of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_CanvasScope>()!.state;

  @override
  bool updateShouldNotify(_CanvasScope oldWidget) => false;
}

// ---------------------------------------------------------------- text

TextStyle _bodyStyle(BuildContext context) => context.uiText.body.copyWith(
  fontSize: 14,
  height: 21 / 14,
  color: context.ui.text,
);

/// Inline runs as spans; links get [recognizers] (the caller disposes them).
TextSpan _spans(
  BuildContext context,
  List<CanvasRun> runs,
  TextStyle base,
  List<TapGestureRecognizer> recognizers,
) {
  final t = context.ui;
  final code = context.uiText.code;
  final canvas = _CanvasScope.of(context);
  return TextSpan(
    style: base,
    children: [
      for (final r in runs)
        TextSpan(
          text: r.text,
          style: TextStyle(
            fontWeight: r.bold ? FontWeight.w700 : null,
            fontStyle: r.italic ? FontStyle.italic : null,
            fontFamily: r.code ? code.fontFamily : null,
            fontFamilyFallback: r.code ? code.fontFamilyFallback : null,
            fontSize: r.code ? (base.fontSize ?? 14) * 0.9 : null,
            backgroundColor: r.code ? t.surfaceRaised : null,
            color: r.link != null ? t.primary : null,
            decoration: TextDecoration.combine([
              if (r.strike) TextDecoration.lineThrough,
              if (r.link != null) TextDecoration.underline,
            ]),
            decorationColor: r.link != null
                ? t.primary.withValues(alpha: 0.6)
                : null,
          ),
          recognizer: r.link == null
              ? null
              : (TapGestureRecognizer()
                      ..onTap = () => unawaited(canvas._openLink(r.link!)))
                    .also(recognizers.add),
        ),
    ],
  );
}

extension<T> on T {
  T also(void Function(T) f) {
    f(this);
    return this;
  }
}

class _TextBlock extends StatefulWidget {
  const _TextBlock({super.key, required this.block});
  final CanvasTextBlock block;

  @override
  State<_TextBlock> createState() => _TextBlockState();
}

class _TextBlockState extends State<_TextBlock> {
  final _recognizers = <TapGestureRecognizer>[];

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final t = context.ui;
    final body = _bodyStyle(context);
    final code = context.uiText.code;
    final children = <Widget>[];
    for (final n in widget.block.nodes) {
      final gap = children.isEmpty ? 0.0 : (n.t == 'li' ? 4.0 : 8.0);
      Widget w;
      switch (n.t) {
        case 'h':
          final size = switch (n.level) {
            1 => 20.0,
            2 => 17.0,
            3 => 15.5,
            _ => 14.5,
          };
          w = Text.rich(
            _spans(
              context,
              n.runs,
              body.copyWith(
                fontSize: size,
                height: 1.3,
                fontWeight: FontWeight.w700,
              ),
              _recognizers,
            ),
          );
        case 'li':
          w = Padding(
            padding: EdgeInsets.only(left: 14.0 * n.depth),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 18),
                  child: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      n.marker,
                      style: body.copyWith(
                        color: n.marker == '•' ? t.primary : t.textMuted,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Text.rich(_spans(context, n.runs, body, _recognizers)),
                ),
              ],
            ),
          );
        case 'quote':
          w = Container(
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: t.primary.withValues(alpha: 0.7),
                  width: 3,
                ),
              ),
            ),
            child: Text.rich(
              _spans(
                context,
                n.runs,
                body.copyWith(color: t.textMuted, fontStyle: FontStyle.italic),
                _recognizers,
              ),
            ),
          );
        case 'code':
          w = Container(
            decoration: BoxDecoration(
              color: t.surfaceRaised,
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.all(10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Text(
                n.text,
                style: code.copyWith(
                  fontSize: 12,
                  height: 17 / 12,
                  color: t.text,
                ),
              ),
            ),
          );
        case 'hr':
          w = Container(
            height: 1,
            margin: const EdgeInsets.symmetric(vertical: 4),
            color: t.border,
          );
        case 'table':
          w = _table(context, n, body);
        default:
          w = Text.rich(_spans(context, n.runs, body, _recognizers));
      }
      children.add(
        Padding(
          padding: EdgeInsets.only(top: gap),
          child: w,
        ),
      );
    }
    if (widget.block.truncated) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '(cut: too long to show whole)',
            style: code.copyWith(fontSize: 10.5, color: t.textMuted),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  Widget _table(BuildContext context, CanvasNode n, TextStyle body) {
    final t = context.ui;
    final cols = n.rows.fold<int>(0, (m, r) => math.max(m, r.length));
    if (cols == 0) return const SizedBox.shrink();
    TextAlign align(int c) => switch (c < n.align.length ? n.align[c] : 'l') {
      'c' => TextAlign.center,
      'r' => TextAlign.right,
      _ => TextAlign.left,
    };
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        key: const ValueKey('canvas-table'),
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder.all(
          color: t.border,
          borderRadius: BorderRadius.circular(6),
        ),
        children: [
          for (var r = 0; r < n.rows.length; r++)
            TableRow(
              decoration: r == 0 ? BoxDecoration(color: t.surfaceRaised) : null,
              children: [
                for (var c = 0; c < cols; c++)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: Text.rich(
                      _spans(
                        context,
                        c < n.rows[r].length ? n.rows[r][c] : const [],
                        body.copyWith(
                          fontSize: 13,
                          fontWeight: r == 0 ? FontWeight.w700 : null,
                        ),
                        _recognizers,
                      ),
                      textAlign: align(c),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _MonoBlock extends StatelessWidget {
  const _MonoBlock({super.key, required this.block});
  final CanvasMonoBlock block;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final code = context.uiText.code;
    return Text(
      block.truncated ? block.text : block.text.trimRight(),
      style: code.copyWith(fontSize: 12, height: 17 / 12, color: t.text),
    );
  }
}

class _NoticeBlock extends StatelessWidget {
  const _NoticeBlock({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1, right: 6),
          child: UiIcon(
            HugeIcons.strokeRoundedAlert02,
            size: 14,
            color: t.warning,
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: context.uiText.code.copyWith(
              fontSize: 11.5,
              height: 16 / 11.5,
              color: Color.lerp(t.textMuted, t.warning, 0.35),
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- media bits

/// A picture from a stored file (decoded about screen-wide) or a link.
ImageProvider canvasImageProvider(CanvasImage image, {int? cacheWidth}) {
  final ImageProvider p = image.path != null
      ? FileImage(File(image.path!))
      : NetworkImage(image.url!);
  return cacheWidth == null
      ? p
      : ResizeImage(p, width: cacheWidth, policy: ResizeImagePolicy.fit);
}

int _screenPixels(BuildContext context) {
  final m = MediaQuery.of(context);
  return (math.max(m.size.width, m.size.height) * m.devicePixelRatio)
      .round()
      .clamp(320, 4096);
}

Widget _picture(
  BuildContext context,
  CanvasImage image, {
  BoxFit fit = BoxFit.contain,
}) => Image(
  image: canvasImageProvider(image, cacheWidth: _screenPixels(context)),
  fit: fit,
  filterQuality: FilterQuality.medium,
  gaplessPlayback: true,
  errorBuilder: (context, _, _) => Center(
    child: Text(
      "couldn't open the image",
      style: context.uiText.code.copyWith(
        fontSize: 11,
        color: context.ui.textMuted,
      ),
    ),
  ),
);

/// A small accent chip: an icon and a word.
class _Chip extends StatelessWidget {
  const _Chip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.colour,
  });
  final List<List<dynamic>> icon;
  final String label;
  final VoidCallback onTap;
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    final c = colour ?? context.ui.primary;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Semantics(
        button: true,
        label: label,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              UiIcon(icon, size: 14, color: c),
              const SizedBox(width: 4),
              Text(
                label,
                style: context.uiText.code.copyWith(fontSize: 10.5, color: c),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _caption(BuildContext context, String text) => Text(
  text,
  style: context.uiText.body.copyWith(
    fontSize: 12,
    height: 17 / 12,
    color: context.ui.textMuted,
  ),
);

Widget _counter(BuildContext context, String text, {Key? key}) => Container(
  key: key,
  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
  decoration: BoxDecoration(
    color: const Color(0xaa000000),
    borderRadius: BorderRadius.circular(10),
  ),
  child: Text(
    text,
    style: context.uiText.code.copyWith(
      fontSize: 10.5,
      color: const Color(0xffffffff),
    ),
  ),
);

// ---------------------------------------------------------------- gallery & pdf

class _GalleryBlock extends StatefulWidget {
  const _GalleryBlock({
    super.key,
    required this.images,
    required this.refFor,
    this.pdf,
  });
  final List<CanvasImage> images;
  final CanvasMediaRef Function(int index) refFor;
  final CanvasPdfBlock? pdf;

  static const height = 240.0;

  @override
  State<_GalleryBlock> createState() => _GalleryBlockState();
}

class _GalleryBlockState extends State<_GalleryBlock> {
  final _pages = PageController();
  int _index = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  String _count(int i) {
    final pdf = widget.pdf;
    return pdf != null
        ? 'page ${i + 1}/${pdf.pageCount}'
        : '${i + 1}/${widget.images.length}';
  }

  void _fullscreen() {
    final canvas = _CanvasScope.of(context);
    // The root navigator is above the launcher's theme: carry it along.
    final theme = UiTheme.of(context);
    unawaited(
      uiNavigatorOf(context, rootNavigator: true)
          .push(
            PageRouteBuilder<int>(
              opaque: true,
              transitionDuration: context.uiAnimate
                  ? const Duration(milliseconds: 180)
                  : Duration.zero,
              reverseTransitionDuration: context.uiAnimate
                  ? const Duration(milliseconds: 140)
                  : Duration.zero,
              pageBuilder: (_, _, _) => UiTheme(
                data: theme,
                child: _FullscreenGallery(
                  images: widget.images,
                  start: _index,
                  count: _count,
                  onSave: (i) => canvas._save(widget.refFor(i)),
                  onShare: (i) => canvas._share(widget.refFor(i)),
                ),
              ),
              transitionsBuilder: (_, a, _, child) =>
                  FadeTransition(opacity: a, child: child),
            ),
          )
          .then((i) {
            if (i != null && mounted && i != _index && _pages.hasClients)
              _pages.jumpToPage(i);
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final canvas = _CanvasScope.of(context);
    final images = widget.images;
    final pdf = widget.pdf;
    final caption = pdf != null ? pdf.caption : images[_index].caption;
    final many = images.length > 1 || (pdf != null && pdf.pageCount > 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (pdf != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              pdf.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.uiText.code.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: t.text,
              ),
            ),
          ),
        SizedBox(
          height: _GalleryBlock.height,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ColoredBox(
              color: pdf != null ? const Color(0xfff4f1ec) : t.surfaceRaised,
              child: Stack(
                children: [
                  PageView.builder(
                    key: const ValueKey('canvas-gallery-pages'),
                    controller: _pages,
                    itemCount: images.length,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (context, i) => GestureDetector(
                      key: ValueKey('canvas-gallery-item-$i'),
                      onTap: _fullscreen,
                      child: SizedBox.expand(
                        child: _picture(context, images[i]),
                      ),
                    ),
                  ),
                  if (many)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: _counter(
                        context,
                        _count(_index),
                        key: const ValueKey('canvas-gallery-counter'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (caption.isNotEmpty) _caption(context, caption),
                      if (pdf != null && pdf.pageCount > images.length)
                        Text(
                          'first ${images.length} of ${pdf.pageCount} pages',
                          style: context.uiText.code.copyWith(
                            fontSize: 10,
                            color: t.textMuted,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              _Chip(
                key: const ValueKey('canvas-save'),
                icon: HugeIcons.strokeRoundedDownload01,
                label: 'save',
                onTap: () => unawaited(canvas._save(widget.refFor(_index))),
              ),
              _Chip(
                key: const ValueKey('canvas-share'),
                icon: HugeIcons.strokeRoundedShare01,
                label: 'share',
                onTap: () => unawaited(canvas._share(widget.refFor(_index))),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Pictures full screen: swipe, pinch to zoom, double tap in and out.
class _FullscreenGallery extends StatefulWidget {
  const _FullscreenGallery({
    required this.images,
    required this.start,
    required this.count,
    required this.onSave,
    required this.onShare,
  });
  final List<CanvasImage> images;
  final int start;
  final String Function(int) count;
  final void Function(int) onSave;
  final void Function(int) onShare;

  @override
  State<_FullscreenGallery> createState() => _FullscreenGalleryState();
}

class _FullscreenGalleryState extends State<_FullscreenGallery> {
  late final _pages = PageController(initialPage: widget.start);
  late int _index = widget.start;
  bool _zoomed = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const white = Color(0xffffffff);
    return PopScope<int>(
      canPop: true,
      child: ColoredBox(
        key: const ValueKey('canvas-fullscreen-gallery'),
        color: const Color(0xff000000),
        child: SafeArea(
          child: Stack(
            children: [
              PageView.builder(
                controller: _pages,
                physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
                itemCount: widget.images.length,
                onPageChanged: (i) => setState(() {
                  _index = i;
                  _zoomed = false;
                }),
                itemBuilder: (context, i) => _ZoomPicture(
                  image: widget.images[i],
                  onZoomed: (z) {
                    if (z != _zoomed) setState(() => _zoomed = z);
                  },
                ),
              ),
              Positioned(
                top: 8,
                left: 8,
                right: 8,
                child: Row(
                  children: [
                    if (widget.images.length > 1)
                      _counter(context, widget.count(_index)),
                    const Spacer(),
                    GestureDetector(
                      key: const ValueKey('canvas-fullscreen-close'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => Navigator.of(context).pop(_index),
                      child: const Padding(
                        padding: EdgeInsets.all(10),
                        child: UiIcon(
                          HugeIcons.strokeRoundedCancel01,
                          size: 22,
                          color: white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Row(
                  children: [
                    Expanded(
                      child: widget.images[_index].caption.isEmpty
                          ? const SizedBox.shrink()
                          : Text(
                              widget.images[_index].caption,
                              style: context.uiText.body.copyWith(
                                fontSize: 13,
                                color: white,
                              ),
                            ),
                    ),
                    _Chip(
                      icon: HugeIcons.strokeRoundedDownload01,
                      label: 'save',
                      colour: white,
                      onTap: () => widget.onSave(_index),
                    ),
                    _Chip(
                      icon: HugeIcons.strokeRoundedShare01,
                      label: 'share',
                      colour: white,
                      onTap: () => widget.onShare(_index),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ZoomPicture extends StatefulWidget {
  const _ZoomPicture({required this.image, required this.onZoomed});
  final CanvasImage image;
  final ValueChanged<bool> onZoomed;

  @override
  State<_ZoomPicture> createState() => _ZoomPictureState();
}

class _ZoomPictureState extends State<_ZoomPicture> {
  final _zoom = TransformationController();
  Offset _tap = Offset.zero;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(
      () => widget.onZoomed(_zoom.value.getMaxScaleOnAxis() > 1.01),
    );
  }

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _toggle() {
    if (_zoom.value.getMaxScaleOnAxis() > 1.01) {
      _zoom.value = Matrix4.identity();
    } else {
      const s = 2.5;
      _zoom.value = Matrix4.identity()
        ..translateByDouble(-_tap.dx * (s - 1), -_tap.dy * (s - 1), 0, 1)
        ..scaleByDouble(s, s, 1, 1);
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onDoubleTapDown: (d) => _tap = d.localPosition,
    onDoubleTap: _toggle,
    child: InteractiveViewer(
      transformationController: _zoom,
      minScale: 1,
      maxScale: 5,
      child: SizedBox.expand(child: _picture(context, widget.image)),
    ),
  );
}

// ---------------------------------------------------------------- video

/// One canvas video's player (on the Android side) and its polled state.
class _VideoController extends ChangeNotifier {
  _VideoController(this.media, this.source);
  final CanvasMediaPlatform media;
  final CanvasVideoSource source;
  CanvasVideoHandle? handle;
  CanvasVideoState state = const CanvasVideoState();
  bool opening = true;
  bool failed = false;
  bool muted = false;
  BuildContext? context;
  Timer? _poll;
  bool _asking = false;
  bool _disposed = false;

  Future<void> open() async {
    final h = await media.openVideo(source);
    if (_disposed) {
      if (h != null) unawaited(media.closeVideo(h.id));
      return;
    }
    handle = h;
    opening = false;
    failed = h == null;
    notifyListeners();
    if (h != null) {
      _poll = Timer.periodic(
        const Duration(milliseconds: 300),
        (_) => _refresh(),
      );
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    final h = handle;
    if (h == null || _asking || _disposed) return;
    _asking = true;
    try {
      final next = await media.videoState(h.id);
      if (_disposed || next == null) return;
      final s = state;
      final changed =
          next.position != s.position ||
          next.duration != s.duration ||
          next.buffered != s.buffered ||
          next.playing != s.playing ||
          next.buffering != s.buffering ||
          next.ended != s.ended ||
          next.width != s.width ||
          next.height != s.height ||
          next.rotation != s.rotation ||
          next.error != s.error;
      state = next;
      if (changed) notifyListeners();
    } finally {
      _asking = false;
    }
  }

  void _set(CanvasVideoState next) {
    state = next;
    notifyListeners();
  }

  CanvasVideoState _with({bool? playing, int? position}) => CanvasVideoState(
    position: position ?? state.position,
    duration: state.duration,
    buffered: state.buffered,
    playing: playing ?? state.playing,
    buffering: state.buffering,
    ended: false,
    width: state.width,
    height: state.height,
    rotation: state.rotation,
    error: state.error,
  );

  Future<void> play() async {
    final h = handle;
    if (h == null) return;
    if (state.ended) await media.videoCommand(h.id, 'seek', value: 0);
    _set(_with(playing: true, position: state.ended ? 0 : null));
    await media.videoCommand(h.id, 'play');
  }

  Future<void> pause() async {
    final h = handle;
    if (h == null) return;
    _set(_with(playing: false));
    await media.videoCommand(h.id, 'pause');
  }

  Future<void> seek(int ms) async {
    final h = handle;
    if (h == null) return;
    _set(_with(position: ms));
    await media.videoCommand(h.id, 'seek', value: ms);
  }

  Future<void> toggleMute() async {
    final h = handle;
    if (h == null) return;
    muted = !muted;
    notifyListeners();
    await media.videoCommand(h.id, 'volume', value: muted ? 0 : 1);
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    final h = handle;
    if (h != null) unawaited(media.closeVideo(h.id));
    super.dispose();
  }
}

String canvasTime(int ms) {
  final s = (ms / 1000).floor();
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
}

class _VideoBlock extends StatefulWidget {
  const _VideoBlock({super.key, required this.block});
  final CanvasVideoBlock block;

  @override
  State<_VideoBlock> createState() => _VideoBlockState();
}

class _VideoBlockState extends State<_VideoBlock> {
  _VideoController? _video;
  _AgentCanvasState? _canvas;
  Route<void>? _fullRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_canvas != null) return;
    final canvas = _CanvasScope.of(context);
    _canvas = canvas;
    final media = canvas.widget.media;
    if (media == null) return;
    final v = _VideoController(media, widget.block.source)..context = context;
    _video = v;
    canvas._players.add(v);
    unawaited(v.open());
  }

  @override
  void dispose() {
    final v = _video;
    if (v != null) {
      _canvas?._players.remove(v);
      final r = _fullRoute;
      if (r != null && r.isActive) r.navigator?.removeRoute(r);
      v.dispose();
    }
    super.dispose();
  }

  Future<void> _play(_VideoController v) async {
    _canvas?._started(v);
    await v.play();
  }

  void _fullscreen(_VideoController v) {
    // The root navigator is above the launcher's theme: carry it along.
    final theme = UiTheme.of(context);
    final route = PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (context, _, _) => UiTheme(
        data: theme,
        child: _FullscreenVideo(video: v, onPlay: () => _play(v)),
      ),
    );
    _fullRoute = route;
    unawaited(
      uiNavigatorOf(context, rootNavigator: true).push(route).then((_) {
        _fullRoute = null;
        if (mounted) setState(() {});
      }),
    );
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.block;
    final t = context.ui;
    final canvas = _CanvasScope.of(context);
    final v = _video;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: v == null
              ? AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ColoredBox(
                    color: const Color(0xff000000),
                    child: Center(
                      child: UiIcon(
                        HugeIcons.strokeRoundedPlay,
                        size: 30,
                        color: t.textMuted,
                      ),
                    ),
                  ),
                )
              : ListenableBuilder(
                  listenable: v,
                  builder: (context, _) => _fullRoute != null
                      ? AspectRatio(
                          aspectRatio: _VideoSurface.aspect(v.state),
                          child: ColoredBox(
                            color: const Color(0xff000000),
                            child: Center(
                              child: Text(
                                'playing full screen',
                                style: context.uiText.code.copyWith(
                                  fontSize: 11,
                                  color: t.textMuted,
                                ),
                              ),
                            ),
                          ),
                        )
                      : _VideoPlayerView(
                          video: v,
                          onPlay: () => _play(v),
                          onFullscreen: () => _fullscreen(v),
                        ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (b.title.isNotEmpty)
                        Text(
                          b.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.uiText.body.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: t.text,
                          ),
                        ),
                      if (b.caption.isNotEmpty) _caption(context, b.caption),
                    ],
                  ),
                ),
              ),
              if (b.savable)
                _Chip(
                  key: const ValueKey('canvas-save'),
                  icon: HugeIcons.strokeRoundedDownload01,
                  label: 'save',
                  onTap: () => unawaited(canvas._save(b.ref)),
                ),
              _Chip(
                key: const ValueKey('canvas-share'),
                icon: HugeIcons.strokeRoundedShare01,
                label: 'share',
                onTap: () => unawaited(canvas._share(b.ref)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The texture, turned and sized as the video says.
class _VideoSurface extends StatelessWidget {
  const _VideoSurface({required this.video});
  final _VideoController video;

  static double aspect(CanvasVideoState s) {
    if (s.width <= 0 || s.height <= 0) return 16 / 9;
    final turned = (s.rotation ~/ 90).isOdd;
    return turned ? s.height / s.width : s.width / s.height;
  }

  @override
  Widget build(BuildContext context) {
    final h = video.handle;
    if (h == null) return const SizedBox.expand();
    return RotatedBox(
      quarterTurns: (video.state.rotation ~/ 90) % 4,
      child: Texture(textureId: h.textureId),
    );
  }
}

/// The inline player: the picture, a big play button while paused, and a control row.
class _VideoPlayerView extends StatelessWidget {
  const _VideoPlayerView({
    required this.video,
    required this.onPlay,
    required this.onFullscreen,
    this.fullscreen = false,
  });
  final _VideoController video;
  final VoidCallback onPlay;
  final VoidCallback onFullscreen;
  final bool fullscreen;

  @override
  Widget build(BuildContext context) {
    final s = video.state;
    const white = Color(0xffffffff);
    final code = context.uiText.code.copyWith(fontSize: 10.5, color: white);
    final error = s.error ?? (video.failed ? "couldn't open the video" : null);
    final picture = AspectRatio(
      aspectRatio: _VideoSurface.aspect(s),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0xff000000)),
          _VideoSurface(video: video),
          GestureDetector(
            key: const ValueKey('canvas-video-tap'),
            behavior: HitTestBehavior.opaque,
            onTap: video.handle == null
                ? null
                : (s.playing ? () => unawaited(video.pause()) : onPlay),
            child: Center(
              child: error != null
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        error,
                        textAlign: TextAlign.center,
                        style: code.copyWith(color: const Color(0xffff8e8e)),
                      ),
                    )
                  : video.opening || s.buffering
                  ? Text(video.opening ? 'opening…' : 'buffering…', style: code)
                  : s.playing
                  ? const SizedBox.shrink()
                  : Container(
                      padding: const EdgeInsets.all(12),
                      decoration: const BoxDecoration(
                        color: Color(0x88000000),
                        shape: BoxShape.circle,
                      ),
                      child: const UiIcon(
                        HugeIcons.strokeRoundedPlay,
                        size: 26,
                        color: white,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
    final controls = Container(
      color: const Color(0xff000000),
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 2),
      child: Row(
        children: [
          _iconButton(
            const ValueKey('canvas-video-play'),
            s.playing
                ? HugeIcons.strokeRoundedPause
                : HugeIcons.strokeRoundedPlay,
            s.playing ? 'pause' : 'play',
            video.handle == null
                ? null
                : (s.playing ? () => unawaited(video.pause()) : onPlay),
          ),
          Text(
            '${canvasTime(s.position)} / ${s.duration > 0 ? canvasTime(s.duration) : '--:--'}',
            style: code,
          ),
          const SizedBox(width: 8),
          Expanded(child: _SeekBar(video: video)),
          _iconButton(
            const ValueKey('canvas-video-mute'),
            video.muted
                ? HugeIcons.strokeRoundedVolumeOff
                : HugeIcons.strokeRoundedVolumeHigh,
            video.muted ? 'sound on' : 'mute',
            video.handle == null ? null : () => unawaited(video.toggleMute()),
          ),
          _iconButton(
            const ValueKey('canvas-video-fullscreen'),
            fullscreen
                ? HugeIcons.strokeRoundedMinimizeScreen
                : HugeIcons.strokeRoundedFullScreen,
            fullscreen ? 'exit full screen' : 'full screen',
            video.handle == null ? null : onFullscreen,
          ),
        ],
      ),
    );
    if (fullscreen) {
      return Column(
        children: [
          Expanded(child: Center(child: picture)),
          controls,
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [picture, controls],
    );
  }

  Widget _iconButton(
    Key key,
    List<List<dynamic>> icon,
    String label,
    VoidCallback? onTap,
  ) => GestureDetector(
    key: key,
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: Semantics(
      button: true,
      label: label,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: UiIcon(
          icon,
          size: 18,
          color: Color(onTap == null ? 0x66ffffff : 0xffffffff),
        ),
      ),
    ),
  );
}

/// Where the video is: buffered and played parts; tap or drag to seek.
class _SeekBar extends StatefulWidget {
  const _SeekBar({required this.video});
  final _VideoController video;

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? _drag;

  double _at(Offset local, double width) =>
      (local.dx / math.max(1, width)).clamp(0.0, 1.0);

  void _seek(double f) {
    final d = widget.video.state.duration;
    if (d > 0) unawaited(widget.video.seek((f * d).round()));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.video.state;
    final accent = context.ui.primary;
    final played =
        _drag ??
        (s.duration > 0 ? (s.position / s.duration).clamp(0.0, 1.0) : 0.0);
    final buffered = s.duration > 0
        ? (s.buffered / s.duration).clamp(0.0, 1.0)
        : 0.0;
    return LayoutBuilder(
      builder: (context, box) => GestureDetector(
        key: const ValueKey('canvas-video-seek'),
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) => _seek(_at(d.localPosition, box.maxWidth)),
        onHorizontalDragUpdate: (d) =>
            setState(() => _drag = _at(d.localPosition, box.maxWidth)),
        onHorizontalDragEnd: (_) {
          final f = _drag;
          setState(() => _drag = null);
          if (f != null) _seek(f);
        },
        child: SizedBox(
          height: 32,
          child: CustomPaint(painter: _SeekPainter(played, buffered, accent)),
        ),
      ),
    );
  }
}

class _SeekPainter extends CustomPainter {
  _SeekPainter(this.played, this.buffered, this.accent);
  final double played;
  final double buffered;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final track = RRect.fromLTRBR(
      0,
      y - 2,
      size.width,
      y + 2,
      const Radius.circular(2),
    );
    canvas.drawRRect(track, Paint()..color = const Color(0x44ffffff));
    canvas.drawRRect(
      RRect.fromLTRBR(
        0,
        y - 2,
        size.width * buffered,
        y + 2,
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0x66ffffff),
    );
    canvas.drawRRect(
      RRect.fromLTRBR(
        0,
        y - 2,
        size.width * played,
        y + 2,
        const Radius.circular(2),
      ),
      Paint()..color = accent,
    );
    canvas.drawCircle(
      Offset(size.width * played, y),
      6,
      Paint()..color = accent,
    );
  }

  @override
  bool shouldRepaint(_SeekPainter old) =>
      old.played != played || old.buffered != buffered || old.accent != accent;
}

/// The same player full screen; a landscape video on a portrait screen is turned to fill it.
class _FullscreenVideo extends StatelessWidget {
  const _FullscreenVideo({required this.video, required this.onPlay});
  final _VideoController video;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return ColoredBox(
      key: const ValueKey('canvas-fullscreen-video'),
      color: const Color(0xff000000),
      child: SafeArea(
        child: ListenableBuilder(
          listenable: video,
          builder: (context, _) {
            final turn =
                _VideoSurface.aspect(video.state) > 1.05 &&
                screen.height > screen.width;
            final view = _VideoPlayerView(
              video: video,
              onPlay: onPlay,
              fullscreen: true,
              onFullscreen: () => Navigator.of(context).pop(),
            );
            return turn ? RotatedBox(quarterTurns: 1, child: view) : view;
          },
        ),
      ),
    );
  }
}
