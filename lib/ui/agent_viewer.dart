import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/contracts.dart';

/// How one line in a full message should be presented (round 9, item 5).
enum MessageLineKind { tool, reply, error }

const _viewerErrorColour = Color(0xffff8e8e);

/// A line of a message and how it is presented.
typedef MessageLine = ({String text, MessageLineKind kind});

/// Splits a message into styled lines so command/tool parts (`$ cmd`,
/// `› bash: ...`, tool lines and indented tool output) are dimmed monospace
/// while the agent's text reply is clear, larger, and easy to read.
List<MessageLine> classifyMessageLines(
  String text, {
  List<LogLine>? lines,
}) {
  final source = lines != null && lines.isNotEmpty
      ? lines
      : [for (final l in text.split('\n')) LogLine(l)];
  final out = <MessageLine>[];
  var inToolBlock = false;
  for (final l in source) {
    final trimmed = l.text.trimLeft();
    if (l.kind == LineKind.error) {
      inToolBlock = false;
      out.add((text: l.text, kind: MessageLineKind.error));
    } else if (l.kind == LineKind.command ||
        trimmed.startsWith('› ') ||
        trimmed.startsWith('\$ ')) {
      inToolBlock = true;
      out.add((text: l.text, kind: MessageLineKind.tool));
    } else if (inToolBlock && l.text.startsWith('  ') && trimmed.isNotEmpty) {
      out.add((text: l.text, kind: MessageLineKind.tool));
    } else {
      if (trimmed.isNotEmpty) inToolBlock = false;
      out.add((text: l.text, kind: MessageLineKind.reply));
    }
  }
  return out;
}

/// What `phone show` sent: text, or a picture the bridge stored in the app's cache.
class AgentViewerContent {
  const AgentViewerContent.text(
    String this.text, {
    this.title = '',
    this.truncated = false,
    this.lines,
  }) : image = null;
  const AgentViewerContent.image(ImageProvider this.image, {this.title = ''})
    : text = null,
      truncated = false,
      lines = null;

  final String? text;
  final ImageProvider? image;
  final String title;
  final bool truncated;

  /// Optional structured log lines (preserves [LineKind] for dimmed tool lines
  /// vs clear agent replies).
  final List<LogLine>? lines;
}

/// The viewer inside the rail blob: a picture that pinches and pans, or text
/// that scrolls and can be selected and copied. Up to 70% of the screen tall.
class AgentViewer extends StatefulWidget {
  const AgentViewer({
    super.key,
    required this.content,
    this.leading,
    this.onBack,
    this.onStop,
    this.follow = false,
    this.heightFraction = maxHeightFraction,
    this.selectionEnabled = true,
  });
  final AgentViewerContent content;

  /// Drawn before the title (an agent state's glyph).
  final Widget? leading;

  /// Shows a back arrow before the title (a history entry: back to the list).
  final VoidCallback? onBack;

  /// Shown while a command or agent turn is running: stops it.
  final VoidCallback? onStop;

  /// The text still grows (an agent answering): new text keeps it scrolled to
  /// the end unless the owner scrolled up to read; it never jumps to the top.
  final bool follow;

  /// The tallest the body gets, as a share of the screen's height.
  static const maxHeightFraction = 0.7;

  /// The title row, tall enough for a finger on its buttons.
  static const headerHeight = 44.0;

  /// This viewer's share (less when a question sits under it).
  final double heightFraction;
  final bool selectionEnabled;

  @override
  State<AgentViewer> createState() => _AgentViewerState();
}

class _AgentViewerState extends State<AgentViewer> {
  final _zoom = TransformationController();
  final _scroll = ScrollController();
  Timer? _copiedTimer;
  bool _copied = false;
  Offset _doubleTapAt = Offset.zero;

  static const _maxScale = 5.0;
  static const _doubleTapScale = 2.5;

  @override
  void didUpdateWidget(AgentViewer old) {
    super.didUpdateWidget(old);
    if (widget.follow) {
      if (old.content.text != widget.content.text) _followEnd();
      return;
    }
    // Rebuilt with the same content (the screen around it redrew), or a
    // stream that just ended: the reader keeps their place.
    if (old.follow || _same(old.content, widget.content)) return;
    _zoom.value = Matrix4.identity();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  static bool _same(AgentViewerContent a, AgentViewerContent b) =>
      identical(a, b) ||
      (a.title == b.title && a.text == b.text && a.image == b.image);

  @override
  void initState() {
    super.initState();
    if (widget.follow) _followEnd(force: true);
  }

  /// After the next layout, to the end of the text: when [force]d, or when it
  /// was at (or near) the end before the text grew.
  void _followEnd({bool force = false}) {
    final atEnd =
        !_scroll.hasClients ||
        _scroll.position.pixels >= _scroll.position.maxScrollExtent - 24;
    if (!force && !atEnd) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _scroll.hasClients &&
          _scroll.position.hasContentDimensions)
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    _zoom.dispose();
    _scroll.dispose();
    _joinLines.dispose();
    super.dispose();
  }

  void _copy() {
    final text = widget.content.text;
    if (text == null) return;
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  /// In to 2.5x about the tap, or back out to the whole picture.
  void _toggleZoom() {
    if (_zoom.value.getMaxScaleOnAxis() > 1.01) {
      _zoom.value = Matrix4.identity();
    } else {
      final p = _doubleTapAt;
      _zoom.value = Matrix4.identity()
        ..translateByDouble(
          -p.dx * (_doubleTapScale - 1),
          -p.dy * (_doubleTapScale - 1),
          0,
          1,
        )
        ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1, 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final c = widget.content;
    final maxBody =
        MediaQuery.sizeOf(context).height * widget.heightFraction - 52;
    final label = c.title.isNotEmpty
        ? c.title
        : (c.text != null ? 'text' : 'image');
    final style = context.uiText.code;
    return Padding(
      key: const ValueKey('agent-viewer'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: AgentViewer.headerHeight,
            child: Row(
              children: [
                if (widget.onBack != null)
                  GestureDetector(
                    key: const ValueKey('agent-viewer-back'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onBack,
                    child: Semantics(
                      button: true,
                      label: 'back to the list',
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 14, 16, 14),
                        child: UiIcon(
                          HugeIcons.strokeRoundedArrowLeft01,
                          size: 16,
                          color: t.primary,
                        ),
                      ),
                    ),
                  ),
                if (widget.leading != null) ...[
                  widget.leading!,
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: t.textMuted,
                    ),
                  ),
                ),
                if (widget.onStop != null)
                  GestureDetector(
                    key: const ValueKey('blob-stop-button'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onStop,
                    child: Semantics(
                      button: true,
                      label: 'stop running task',
                      child: Container(
                        margin: const EdgeInsets.fromLTRB(4, 9, 4, 9),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: _viewerErrorColour.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _viewerErrorColour.withValues(alpha: 0.65),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const UiIcon(
                              HugeIcons.strokeRoundedStopCircle,
                              size: 13,
                              color: _viewerErrorColour,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'stop',
                              style: style.copyWith(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: _viewerErrorColour,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (c.text != null)
                  GestureDetector(
                    key: const ValueKey('agent-viewer-copy'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _copy,
                    child: Semantics(
                      button: true,
                      label: 'copy text',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 14,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            UiIcon(
                              _copied
                                  ? HugeIcons.strokeRoundedTick02
                                  : HugeIcons.strokeRoundedCopy01,
                              size: 14,
                              color: t.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _copied ? 'copied' : 'copy',
                              style: style.copyWith(
                                fontSize: 10,
                                color: t.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          if (c.text != null)
            _text(context, c.text!, c.lines, math.max(80, maxBody))
          else
            _image(c.image!, math.max(120, maxBody)),
        ],
      ),
    );
  }

  Widget _text(
    BuildContext context,
    String text,
    List<LogLine>? lines,
    double maxHeight,
  ) {
    final t = context.ui;
    final dimmed = Color.lerp(t.textMuted, t.surfaceRaised, 0.16)!;
    final toolStyle = context.uiText.code.copyWith(
      fontSize: 11,
      height: 15.5 / 11,
      color: dimmed,
    );
    final errorStyle = context.uiText.code.copyWith(
      fontSize: 12,
      height: 17 / 12,
      color: _viewerErrorColour,
    );
    final replyStyle = context.uiText.body.copyWith(
      fontSize: 14,
      height: 21 / 14,
      color: t.text,
    );
    final body = _chunkedText(
      classifyMessageLines(text, lines: lines),
      tool: toolStyle,
      error: errorStyle,
      reply: replyStyle,
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        key: const ValueKey('agent-viewer-text'),
        controller: _scroll,
        // As with the canvas, short text must consume a vertical drag rather
        // than handing it to the blob's dismiss recognizer.
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        padding: const EdgeInsets.only(right: 4),
        child: widget.selectionEnabled
            ? SelectableRegion(
                selectionControls: ViewerDotHandles(t.primary),
                contextMenuBuilder: (context, state) => ViewerCopyMenu(
                  state: state,
                  colour: t.primary,
                  fill: t.surfaceRaised,
                ),
                child: SelectionContainer(delegate: _joinLines, child: body),
              )
            : body,
      ),
    );
  }

  /// Lines per paragraph of a long message.
  static const _chunkLines = 40;

  final _joinLines = _JoinLinesDelegate();
  List<({List<MessageLine> lines, Widget text})> _chunks = const [];
  (TextStyle, TextStyle, TextStyle)? _chunkStyles;

  /// The message as paragraphs of [_chunkLines] lines. A paragraph whose
  /// lines didn't change is the same widget again, so a streamed line lays
  /// out the last paragraph only, not the whole message.
  Widget _chunkedText(
    List<MessageLine> lines, {
    required TextStyle tool,
    required TextStyle error,
    required TextStyle reply,
  }) {
    final styles = (tool, error, reply);
    final old = styles == _chunkStyles ? _chunks : const [];
    _chunkStyles = styles;
    _chunks = [
      for (var at = 0, i = 0; at < lines.length; at += _chunkLines, i++)
        () {
          final part = lines.sublist(
            at,
            math.min(at + _chunkLines, lines.length),
          );
          if (i < old.length && listEquals(old[i].lines, part)) return old[i];
          return (
            lines: part,
            text: RepaintBoundary(
              child: Text.rich(
                TextSpan(
                  children: [
                    for (final (n, l) in part.indexed)
                      TextSpan(
                        text: n == part.length - 1 ? l.text : '${l.text}\n',
                        style: switch (l.kind) {
                          MessageLineKind.tool => tool,
                          MessageLineKind.error => error,
                          MessageLineKind.reply => reply,
                        },
                      ),
                  ],
                ),
              ),
            ),
          );
        }(),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final c in _chunks) c.text],
    );
  }

  Widget _image(ImageProvider image, double height) {
    return SizedBox(
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: GestureDetector(
          onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
          onDoubleTap: _toggleZoom,
          child: InteractiveViewer(
            key: const ValueKey('agent-viewer-image'),
            transformationController: _zoom,
            minScale: 1,
            maxScale: _maxScale,
            child: SizedBox.expand(
              child: Image(
                image: image,
                fit: BoxFit.contain,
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
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A selection across a message's paragraphs copies with the line breaks
/// between them (by default they run together).
class _JoinLinesDelegate extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final parts = [
      for (final s in selectables)
        if (s.getSelectedContent() case final c?) c.plainText,
    ];
    // A selection ending exactly at a paragraph's edge touches the next one.
    while (parts.isNotEmpty && parts.last.isEmpty) {
      parts.removeLast();
    }
    while (parts.isNotEmpty && parts.first.isEmpty) {
      parts.removeAt(0);
    }
    return parts.isEmpty ? null : SelectedContent(plainText: parts.join('\n'));
  }
}

/// Selection handles without Material: a small dot under each end (also used by the canvas).
class ViewerDotHandles extends EmptyTextSelectionControls
    with TextSelectionHandleControls {
  ViewerDotHandles(this.colour);
  final Color colour;
  static const _size = 14.0;

  @override
  Size getHandleSize(double textLineHeight) => const Size(_size, _size);

  @override
  Offset getHandleAnchor(TextSelectionHandleType type, double textLineHeight) =>
      const Offset(_size / 2, 0);

  @override
  Widget buildHandle(
    BuildContext context,
    TextSelectionHandleType type,
    double textLineHeight, [
    VoidCallback? onTap,
  ]) {
    if (type == TextSelectionHandleType.collapsed)
      return const SizedBox.shrink();
    return SizedBox.square(
      dimension: _size,
      child: DecoratedBox(
        decoration: BoxDecoration(color: colour, shape: BoxShape.circle),
      ),
    );
  }
}

/// The selection's menu: one "copy" chip above it.
class ViewerCopyMenu extends StatelessWidget {
  const ViewerCopyMenu({
    super.key,
    required this.state,
    required this.colour,
    required this.fill,
  });
  final SelectableRegionState state;
  final Color colour;
  final Color fill;

  @override
  Widget build(BuildContext context) {
    final anchor = state.contextMenuAnchors.primaryAnchor;
    return Stack(
      children: [
        Positioned(
          left: math.max(8, anchor.dx - 32),
          top: math.max(8, anchor.dy - 44),
          child: GestureDetector(
            key: const ValueKey('agent-viewer-copy-selection'),
            onTap: () {
              for (final item in state.contextMenuButtonItems) {
                if (item.type == ContextMenuButtonType.copy)
                  item.onPressed?.call();
              }
              state.hideToolbar();
            },
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colour.withValues(alpha: .5)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Text(
                  'copy',
                  style: context.uiText.code.copyWith(
                    fontSize: 11,
                    color: colour,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
