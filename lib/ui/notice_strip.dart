import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/home_history.dart' show historyTimeLabel;
import '../core/home_notices.dart';

/// A row of the strip is this tall; the strip shows three before it scrolls.
const noticeRowHeight = 26.0;
const noticeStripMaxRows = 3;

UiIconData noticeIcon(HomeNoticeKind kind) => switch (kind) {
  HomeNoticeKind.inbox => HugeIcons.strokeRoundedInbox,
  HomeNoticeKind.scheduled => HugeIcons.strokeRoundedClock01,
  HomeNoticeKind.update => HugeIcons.strokeRoundedDownload04,
  HomeNoticeKind.other => HugeIcons.strokeRoundedNotification01,
};

/// The new notices under the calendar: a small see-through card, one row per
/// notice (its kind's icon, title and time), at most [noticeStripMaxRows]
/// rows tall, then it scrolls. Nothing at all while there are none.
///
/// A tap gives the row's place on screen to [onOpen] (it flies from there);
/// a row swiped sideways goes to [onDismiss].
class NoticeStrip extends StatelessWidget {
  const NoticeStrip({
    super.key,
    required this.notices,
    required this.now,
    this.onOpen,
    this.onDismiss,
  });

  /// The unopened notices, newest first.
  final List<HomeNotice> notices;
  final DateTime now;
  final void Function(HomeNotice notice, Rect globalRect)? onOpen;
  final ValueChanged<HomeNotice>? onDismiss;

  @override
  Widget build(BuildContext context) {
    if (notices.isEmpty) return const SizedBox.shrink(key: ValueKey('notice-strip-none'));
    final t = context.ui;
    final rows = math.min(notices.length, noticeStripMaxRows);
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(340, MediaQuery.sizeOf(context).width - 48),
        ),
        child: DecoratedBox(
          key: const ValueKey('notice-strip'),
          decoration: BoxDecoration(
            color: t.surfaceRaised.withValues(alpha: 0.55),
            border: Border.all(color: t.border.withValues(alpha: 0.5)),
            borderRadius: BorderRadius.circular(12),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: rows * noticeRowHeight + 8,
              child: ListView.builder(
                key: const ValueKey('notice-strip-list'),
                padding: const EdgeInsets.symmetric(vertical: 4),
                physics: notices.length > noticeStripMaxRows
                    ? const ClampingScrollPhysics()
                    : const NeverScrollableScrollPhysics(),
                itemCount: notices.length,
                itemExtent: noticeRowHeight,
                itemBuilder: (context, i) {
                  final n = notices[i];
                  return Dismissible(
                    key: ValueKey('notice-${n.id}'),
                    direction: DismissDirection.horizontal,
                    onDismissed: (_) => onDismiss?.call(n),
                    child: Builder(
                      builder: (rowContext) => GestureDetector(
                        key: ValueKey('notice-row-${n.id}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: onOpen == null
                            ? null
                            : () {
                                final box =
                                    rowContext.findRenderObject() as RenderBox?;
                                final rect = box == null || !box.hasSize
                                    ? Rect.zero
                                    : box.localToGlobal(Offset.zero) & box.size;
                                onOpen!(n, rect);
                              },
                        child: NoticeRow(notice: n, now: now),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One notice as the strip (and its flight) shows it.
class NoticeRow extends StatelessWidget {
  const NoticeRow({super.key, required this.notice, required this.now});
  final HomeNotice notice;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final code = context.uiText.code;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          UiIcon(noticeIcon(notice.kind), size: 12, color: t.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              notice.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: code.copyWith(fontSize: 11, height: 14 / 11, color: t.text),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            historyTimeLabel(notice.createdAt, now),
            maxLines: 1,
            style: code.copyWith(
              fontSize: 9.5,
              height: 12 / 9.5,
              color: t.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

/// A tapped notice on its way to the rail: its row shrinks into the rail tab
/// at [to] from [from] (both in this layer's coordinates) and fades, then
/// [onDone].
class NoticeFlight extends StatefulWidget {
  const NoticeFlight({
    super.key,
    required this.from,
    required this.to,
    required this.child,
    required this.onDone,
    this.duration = const Duration(milliseconds: 360),
  });

  final Rect from;
  final Rect to;
  final Widget child;
  final VoidCallback onDone;
  final Duration duration;

  @override
  State<NoticeFlight> createState() => _NoticeFlightState();
}

class _NoticeFlightState extends State<NoticeFlight>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  late final Animation<double> _t = CurvedAnimation(
    parent: _c,
    curve: Curves.easeInOutCubic,
  );

  @override
  void initState() {
    super.initState();
    _c.forward().whenComplete(() {
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _t,
        builder: (context, _) {
          final p = _t.value;
          final rect = Rect.lerp(widget.from, widget.to, p)!;
          // The text goes over the first half; the pill it becomes, at the end.
          final text = (1 - p * 2).clamp(0.0, 1.0);
          final body = p < .85 ? 1.0 : (1 - (p - .85) / .15).clamp(0.0, 1.0);
          return Stack(
            children: [
              Positioned.fromRect(
                rect: rect,
                child: Opacity(
                  key: const ValueKey('notice-flight'),
                  opacity: body,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color.lerp(
                        t.surfaceRaised.withValues(alpha: 0.85),
                        t.primary.withValues(alpha: 0.55),
                        p,
                      ),
                      border: Border.all(color: t.border),
                      borderRadius: BorderRadius.circular(
                        math.min(rect.height / 2, 12),
                      ),
                    ),
                    child: ClipRect(
                      child: Opacity(
                        opacity: text,
                        child: OverflowBox(
                          alignment: Alignment.centerLeft,
                          maxWidth: widget.from.width,
                          minWidth: widget.from.width,
                          maxHeight: widget.from.height,
                          minHeight: widget.from.height,
                          child: widget.child,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
