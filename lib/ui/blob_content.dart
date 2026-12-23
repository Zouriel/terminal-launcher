import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../agent/agent_activity.dart';
import '../core/contracts.dart';
import '../core/canvas_history.dart';
import '../core/home_history.dart'
    show HomeHistoryStore, historyTimeLabel, logLineTime;
import 'agent_viewer.dart';
import 'home_feed.dart';
import 'switcher_layout.dart';

const _thinkingColour = Color(0xffb69cff);
const _readingColour = Color(0xff7cc0ff);
const _editingColour = Color(0xffffc861);
const _historyDoneColour = Color(0xff8acb98);
const _failedColour = Color(0xffff8e8e);

TextStyle _title(BuildContext c) => c.uiText.code.copyWith(
  fontSize: 12,
  height: 16 / 12,
  fontWeight: FontWeight.w700,
  color: c.ui.text,
);
TextStyle _sub(BuildContext c) => c.uiText.code.copyWith(
  fontSize: 10,
  height: 13 / 10,
  color: c.ui.textMuted,
);

/// The colour of a state's icon per Figma Section 4.2.
Color activityTone(BuildContext c, ActivityState s) =>
    activityColour(s, c.ui.primary);

/// [activityTone] without a context ([primary] is the theme's accent), for
/// the pill over other apps.
Color activityColour(ActivityState s, Color primary) => switch (s) {
  ActivityState.thinking || ActivityState.subAgent => _thinkingColour,
  ActivityState.reading ||
  ActivityState.copying ||
  ActivityState.web => _readingColour,
  ActivityState.editing || ActivityState.needsYou => _editingColour,
  ActivityState.done => primary,
  ActivityState.failed => _failedColour,
  ActivityState.running || ActivityState.idle => primary,
};

UiIconData? _iconFor(ActivityState s) => switch (s) {
  ActivityState.reading => HugeIcons.strokeRoundedFile01,
  ActivityState.editing => HugeIcons.strokeRoundedPencilEdit01,
  ActivityState.copying => HugeIcons.strokeRoundedCopy01,
  ActivityState.web => HugeIcons.strokeRoundedGlobe02,
  ActivityState.subAgent => HugeIcons.strokeRoundedGitBranch,
  ActivityState.needsYou => HugeIcons.strokeRoundedHelpCircle,
  ActivityState.done => HugeIcons.strokeRoundedTick02,
  ActivityState.failed => HugeIcons.strokeRoundedCancel01,
  _ => null,
};

/// A state's glyph (spinner, thinking dots or icon) for other widgets: the
/// full-message viewer's title.
class ActivityGlyph extends StatelessWidget {
  const ActivityGlyph(this.state, {super.key, this.size = 16});
  final ActivityState state;
  final double size;
  @override
  Widget build(BuildContext context) => _StateGlyph(state, size: size);
}

/// An entry's full text for the viewer: what it printed, line by line (agent
/// tool lines included, as they were logged).
String entryText(FeedEntry e) => e.output.map((l) => l.text).join('\n');

/// The state's glyph: spinner while running, pulsing dots while thinking, an
/// icon otherwise; crossfades as the state changes.
class _StateGlyph extends StatelessWidget {
  const _StateGlyph(
    this.state, {
    super.key,
    this.size = 20,
    this.colorOverride,
  });
  final ActivityState state;
  final double size;
  final Color? colorOverride;

  @override
  Widget build(BuildContext context) {
    final tone = colorOverride ?? activityTone(context, state);
    final icon = _iconFor(state);
    final Widget glyph = switch (state) {
      ActivityState.running || ActivityState.idle => UiSpinner(
        size: size - 2,
        strokeWidth: 2,
        color: tone,
        decorative: true,
      ),
      ActivityState.thinking => _ThinkingDots(color: tone),
      _ => UiIcon(icon!, size: size, color: tone),
    };
    return SizedBox.square(
      dimension: size,
      child: AnimatedSwitcher(
        duration: context.uiAnimate
            ? const Duration(milliseconds: 220)
            : Duration.zero,
        layoutBuilder: uniqueKeySwitcherLayout(),
        child: KeyedSubtree(
          key: ValueKey(state),
          child: Center(child: glyph),
        ),
      ),
    );
  }
}

/// Three 4x4 dots pulsing in turn (100% / 60% / 30% staggered wave). One
/// painter, repainted by its own controller; stops when off-screen (`TickerMode`)
/// or disposed.
class _ThinkingDots extends StatefulWidget {
  const _ThinkingDots({required this.color});
  final Color color;
  @override
  State<_ThinkingDots> createState() => _ThinkingDotsState();
}

class _ThinkingDotsState extends State<_ThinkingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  void _sync() {
    final active = context.uiAnimate && TickerMode.valuesOf(context).enabled;
    if (active) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: const Size(18, 6),
      painter: _DotsPainter(_c, widget.color),
    ),
  );
}

class _DotsPainter extends CustomPainter {
  _DotsPainter(this.t, this.color) : super(repaint: t);
  final Animation<double> t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    final cy = size.height / 2;
    for (var i = 0; i < 3; i++) {
      final phase = t.value - i * 0.27;
      final wave = 0.5 * (1 + math.cos(2 * math.pi * phase));
      final a = 0.30 + 0.70 * wave;
      paint.color = color.withValues(alpha: a);
      canvas.drawCircle(Offset(2.5 + i * 6.5, cy), 2.0, paint);
    }
  }

  @override
  bool shouldRepaint(_DotsPainter old) => old.color != color;
}

/// The agent's status: icon, title, detail, and the step bar when known. A
/// done answer longer than its line shows below.
class AgentBlobContent extends StatelessWidget {
  const AgentBlobContent({
    super.key,
    required this.activity,
    this.answer = const [],
  });
  final AgentActivity activity;

  /// What the agent said this turn (shown under "done").
  final List<LogLine> answer;

  @override
  Widget build(BuildContext context) {
    final a = activity;
    // Tapped open before the agent ever ran: one quiet line.
    if (a.state == ActivityState.idle) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
        child: Text(
          'no agent activity yet',
          key: const ValueKey('blob-agent-empty'),
          style: _sub(context),
        ),
      );
    }
    final steps = a.steps;
    return ColoredBox(
      key: const ValueKey('blob-agent'),
      color: const Color(0x00000000),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                AnimatedSwitcher(
                  duration: context.uiAnimate
                      ? const Duration(milliseconds: 220)
                      : Duration.zero,
                  layoutBuilder: uniqueKeySwitcherLayout(),
                  child: _StateGlyph(a.state, key: ValueKey(a.state), size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        a.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _title(context),
                      ),
                      if (a.detail.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          a.detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _sub(context),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (steps != null && steps.total > 0) ...[
              const SizedBox(height: 8),
              _StepBar(fraction: steps.done / steps.total),
            ],
          ],
        ),
      ),
    );
  }
}

/// The agent's status as one line at the rail while a terminal tab is in
/// front (round 5): the state's glyph in its colour, the title and the
/// detail, cut to one line. Needs you / failed get the state's outline.
class AgentStatusBar extends StatelessWidget {
  const AgentStatusBar({super.key, required this.activity});
  final AgentActivity activity;

  static const height = 18.0;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final a = activity;
    final tone = activityTone(context, a.state);
    return Container(
      key: const ValueKey('agent-status-bar-box'),
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: t.surfaceRaised,
        border: Border.all(
          color: a.state.sticky ? tone.withValues(alpha: .60) : t.border,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          _StateGlyph(a.state, key: ValueKey(a.state), size: 14),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: a.title,
                    style: _title(context)
                        .copyWith(fontSize: 11, height: 14 / 11),
                  ),
                  if (a.detail.isNotEmpty)
                    TextSpan(
                      text: '  ${a.detail}',
                      style: _sub(context).copyWith(height: 14 / 10),
                    ),
                ],
              ),
              key: const ValueKey('agent-status-bar-text'),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _StepBar extends StatelessWidget {
  const _StepBar({required this.fraction});
  final double fraction;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 3,
    child: Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0x14ffffff),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: fraction.clamp(0, 1),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.ui.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Output lines, scrolling once taller than [maxHeight].
class _Lines extends StatelessWidget {
  const _Lines({required this.lines, required this.maxHeight});
  final List<LogLine> lines;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final dimmed = Color.lerp(t.textMuted, t.surfaceRaised, 0.16)!;
    final toolStyle = context.uiText.code.copyWith(
      fontSize: 11,
      height: 15 / 11,
      color: dimmed,
    );
    final errorStyle = context.uiText.code.copyWith(
      fontSize: 11.5,
      height: 16 / 11.5,
      color: _failedColour,
    );
    final replyStyle = context.uiText.body.copyWith(
      fontSize: 13,
      height: 19 / 13,
      color: t.text,
    );
    final classified = classifyMessageLines('', lines: lines);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        reverse: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final l in classified)
              Text(
                l.text,
                style: switch (l.kind) {
                  MessageLineKind.error => errorStyle,
                  MessageLineKind.tool => toolStyle,
                  MessageLineKind.reply => replyStyle,
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// A command typed on home and what it printed ("$ call Sam / calling Sam…").
class CommandBlobContent extends StatelessWidget {
  const CommandBlobContent({
    super.key,
    required this.entry,
    this.running = false,
  });
  final FeedEntry entry;

  /// Still going (the agent took it): a spinner instead of ✓ / ✗.
  final bool running;

  @override
  Widget build(BuildContext context) {
    final state = running
        ? ActivityState.running
        : entry.failed
        ? ActivityState.failed
        : ActivityState.done;
    final cmd = entry.command?.text ?? '';
    final single = entry.output.length <= 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
      child: Column(
        key: const ValueKey('blob-command'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _StateGlyph(state, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (cmd.isNotEmpty) _CommandTitle(cmd),
                    if (single && entry.output.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        entry.output.first.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: _sub(
                          context,
                        ).copyWith(color: entry.failed ? _failedColour : null),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (!single) ...[
            const SizedBox(height: 8),
            _Lines(lines: entry.output, maxHeight: 110),
          ],
        ],
      ),
    );
  }
}

/// A history row's title for a typed line's entry.
String historyEntryTitle(FeedEntry e) => inboxLine(e.command!.text) == null
    ? '\$ ${e.command!.text}'
    : commandTitle(e.command!.text);

/// A typed line as a row's title. Another agent's message (`phone inbox`) has
/// a small "inbox · name" tag instead of the prompt: the owner didn't type it.
class _CommandTitle extends StatelessWidget {
  const _CommandTitle(this.command);
  final String command;

  @override
  Widget build(BuildContext context) {
    final inbox = inboxLine(command);
    if (inbox == null) {
      return Text(
        commandTitle(command),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _title(context),
      );
    }
    final accent = context.ui.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          key: const ValueKey('inbox-label'),
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            'inbox · ${inbox.from}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _sub(context).copyWith(fontSize: 10, color: accent),
          ),
        ),
        Text(
          inbox.summary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _title(context),
        ),
      ],
    );
  }
}

/// What a canvas row is (its second line in the home history).
String canvasHistoryKind(CanvasHistoryEntry c) =>
    c.overApp ? 'canvas over an app' : 'canvas';

/// A canvas row's second line where there is no room for the time on its
/// own (the over-app list): what it is and when it showed.
String canvasHistorySubtitle(CanvasHistoryEntry c, [DateTime? now]) =>
    '${canvasHistoryKind(c)} · ${historyTimeLabel(c.time, now ?? DateTime.now())}';

/// When an entry was typed, as its row shows it; null for one logged before
/// entries had times.
String? historyEntryTime(FeedEntry e, [DateTime? now]) {
  final time = logLineTime(e.command);
  return time == null ? null : historyTimeLabel(time, now ?? DateTime.now());
}

/// A row's time: small and muted, at the end of its first line.
class _RowTime extends StatelessWidget {
  const _RowTime(this.label);
  final String? label;

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    if (label == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 8, top: 2),
      child: Text(
        label,
        key: const ValueKey('history-row-time'),
        maxLines: 1,
        style: _sub(context).copyWith(
          fontSize: 9.5,
          height: 12 / 9.5,
        ),
      ),
    );
  }
}

/// One row of the history: a typed line's entry, or a canvas.
sealed class HistoryItem {
  const HistoryItem();
}

class HistoryEntryItem extends HistoryItem {
  const HistoryEntryItem(this.entry, this.index);
  final FeedEntry entry;

  /// Its place among the entries listed (oldest 0).
  final int index;
}

class HistoryCanvasItem extends HistoryItem {
  const HistoryCanvasItem(this.canvas, this.index);
  final CanvasHistoryEntry canvas;

  /// Its place in the canvas history (newest 0).
  final int index;
}

/// How many typed lines the history lists.
const historyEntryLimit = HomeHistoryStore.maxEntries;

/// The history rows, oldest first (the list shows the newest at the bottom):
/// the last [historyEntryLimit] typed lines' entries, each canvas right after
/// the entry that was the latest when it showed, and canvases from before
/// those (an earlier run) first. Home's list and the over-app card both use
/// it, so a row's index means the same in each.
List<HistoryItem> historyItems(
  List<FeedEntry> entries,
  List<CanvasHistoryEntry> canvases,
) {
  final shown = entries.where((e) => e.command != null).toList();
  final last = shown.length > historyEntryLimit
      ? shown.sublist(shown.length - historyEntryLimit)
      : shown;
  bool anchored(CanvasHistoryEntry c) =>
      last.any((e) => c.follows(e.command));
  final oldestFirst = [
    for (var i = canvases.length - 1; i >= 0; i--)
      HistoryCanvasItem(canvases[i], i),
  ];
  return [
    for (final c in oldestFirst)
      if (!anchored(c.canvas)) c,
    for (var i = 0; i < last.length; i++) ...[
      HistoryEntryItem(last[i], i),
      for (final c in oldestFirst)
        if (c.canvas.follows(last[i].command)) c,
    ],
  ];
}

/// The last commands and canvases, newest at the bottom, older ones fainter.
class HistoryBlobContent extends StatelessWidget {
  const HistoryBlobContent({
    super.key,
    required this.entries,
    this.canvases = const [],
    this.runningLast = false,
    this.onOpen,
    this.onOpenCanvas,
    this.controller,
    this.now,
  });
  final List<FeedEntry> entries;
  final List<CanvasHistoryEntry> canvases;
  final bool runningLast;

  /// Today, for the rows' times (now unless a test sets it).
  final DateTime? now;

  /// A tapped row: that entry's full message.
  final ValueChanged<FeedEntry>? onOpen;
  final ValueChanged<CanvasHistoryEntry>? onOpenCanvas;

  /// Optional scroll controller so a parent navigator can restore scroll offset.
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final items = historyItems(entries, canvases);
    final entryCount = items.whereType<HistoryEntryItem>().length;
    final today = now ?? DateTime.now();
    // Half of what the keyboard leaves.
    final maxHeight =
        ((MediaQuery.sizeOf(context).height -
                    MediaQuery.viewInsetsOf(context).bottom) *
                0.5)
            .clamp(220.0, 480.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      child: Column(
        key: const ValueKey('blob-history'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'history',
                style: _title(context)
                    .copyWith(fontSize: 11, color: context.ui.textMuted),
              ),
              const Spacer(),
              Text(
                'swipe down to close',
                style: _sub(context).copyWith(fontSize: 9),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (items.isEmpty) Text('nothing yet', style: _sub(context)),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            // Only the rows on screen are built, newest (index 0) at the
            // bottom: a hundred entries rebuilt for each streamed line.
            child: ListView.builder(
              controller: controller,
              physics: const ClampingScrollPhysics(),
              padding: EdgeInsets.zero,
              reverse: true,
              shrinkWrap: true,
              itemCount: items.length,
              itemBuilder: (context, fromEnd) {
                final k = items.length - 1 - fromEnd;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (k > 0)
                      Container(
                        height: 1,
                        margin: const EdgeInsets.only(
                          left: 24,
                          top: 6,
                          bottom: 6,
                        ),
                        color: const Color.fromRGBO(255, 255, 255, 0.06),
                      ),
                    switch (items[k]) {
                      HistoryCanvasItem(:final canvas, :final index) =>
                        GestureDetector(
                          key: ValueKey('canvas-history-row-$index'),
                          behavior: HitTestBehavior.opaque,
                          onTap: onOpenCanvas == null
                              ? null
                              : () => onOpenCanvas!(canvas),
                          child: Row(
                            children: [
                              const UiIcon(
                                HugeIcons.strokeRoundedImage01,
                                size: 14,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Text(
                                            canvas.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: _title(context),
                                          ),
                                        ),
                                        _RowTime(
                                          historyTimeLabel(canvas.time, today),
                                        ),
                                      ],
                                    ),
                                    Text(
                                      canvasHistoryKind(canvas),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: _sub(context),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      HistoryEntryItem(:final entry, :final index) => Builder(
                        builder: (context) {
                          // Never so faint that the small muted text drops under
                          // 4.5:1 on the blob, in any of the three themes.
                          const ageOpacities = [1.0, 0.92, 0.88, 0.85];
                          final age = entryCount - 1 - index;
                          final opacity = age < ageOpacities.length
                              ? ageOpacities[age]
                              : ageOpacities.last;
                          final rowState =
                              runningLast && index == entryCount - 1
                              ? ActivityState.running
                              : entry.failed
                              ? ActivityState.failed
                              : ActivityState.done;
                          return GestureDetector(
                            key: ValueKey('history-row-$index'),
                            behavior: HitTestBehavior.opaque,
                            onTap: onOpen == null ? null : () => onOpen!(entry),
                            child: Opacity(
                              // Fainter the older; a plain alpha on a few text lines.
                              opacity: opacity,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: _StateGlyph(
                                      rowState,
                                      size: 14,
                                      colorOverride:
                                          rowState == ActivityState.done
                                          ? _historyDoneColour
                                          : null,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: _CommandTitle(
                                                entry.command!.text,
                                              ),
                                            ),
                                            _RowTime(
                                              historyEntryTime(entry, today),
                                            ),
                                          ],
                                        ),
                                        if (entry.summary.isNotEmpty)
                                          Text(
                                            entry.summary,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: _sub(context),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    },
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// History list + entry full-message detail inside the history blob (round 9,
/// item 6): tapping a row slides its full message in from the right; swiping
/// right horizontally (interactive drag or fling), tapping the back arrow, or
/// pressing Android system back slides back to the list at the exact same
/// scroll position. Swiping down still propagates to [RailBlob] to close.
class HistoryBlobNavigator extends StatefulWidget {
  const HistoryBlobNavigator({
    super.key,
    required this.entries,
    this.canvases = const [],
    this.runningLast = false,
    this.onStop,
    this.onDetailChanged,
    this.onOpenCanvas,
  });

  final List<FeedEntry> entries;
  final List<CanvasHistoryEntry> canvases;
  final bool runningLast;
  final VoidCallback? onStop;
  final ValueChanged<CanvasHistoryEntry>? onOpenCanvas;

  /// Called when opening or closing an entry detail (so the host blob can widen).
  final ValueChanged<bool>? onDetailChanged;

  @override
  State<HistoryBlobNavigator> createState() => HistoryBlobNavigatorState();
}

class HistoryBlobNavigatorState extends State<HistoryBlobNavigator>
    with SingleTickerProviderStateMixin {
  static const _slideDuration = Duration(milliseconds: 240);

  late final AnimationController _slide = AnimationController(
    vsync: this,
    duration: _slideDuration,
  )..addStatusListener(_slideStatus);

  final ScrollController _listScroll = ScrollController();
  FeedEntry? _selected;
  double _dragDx = 0;
  double _lastWidth = 340;

  /// Sliding back to the list: the entry is let go when the slide ends, and
  /// meanwhile a touch on the list is the list's (no swipe-back armed).
  bool _closing = false;

  bool get showingDetail => _selected != null && !_closing;

  /// The slide came to rest at the list: let the entry go. Checked by value,
  /// not by status: `animateTo(0)` ends "completed", not "dismissed", and an
  /// entry kept after an animated back left the detail's swipe-back armed
  /// over the list, so any touch there (its cancel) slid that entry back in
  /// and the list never scrolled.
  void _slideStatus(AnimationStatus status) {
    if (!status.isAnimating && _slide.value <= 0.0 && _selected != null) {
      _closing = false;
      setState(() => _selected = null);
      widget.onDetailChanged?.call(false);
    }
  }

  void openEntry(FeedEntry entry) {
    _closing = false;
    setState(() => _selected = entry);
    widget.onDetailChanged?.call(true);
    if (!context.uiAnimate) {
      _slide.value = 1.0;
    } else {
      _slide.animateTo(
        1.0,
        duration: _slideDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// Slides back to the history list at the exact same scroll offset.
  void back() {
    if (_selected == null || _closing) return;
    if (!context.uiAnimate) {
      _slide.value = 0.0;
      if (_selected != null) {
        setState(() => _selected = null);
        widget.onDetailChanged?.call(false);
      }
    } else {
      // Off the swipe-back at once: the list takes the next touch.
      setState(() => _closing = true);
      _slide.animateBack(
        0.0,
        duration: _slideDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onDragStart(DragStartDetails _) {
    _dragDx = 0;
  }

  void _onDragUpdate(DragUpdateDetails d) {
    // Dragged all the way to the list: the entry is gone, the list stays put.
    if (_selected == null) return;
    final dx = d.primaryDelta ?? 0;
    _dragDx = math.max(0.0, _dragDx + dx);
    final w = math.max(120.0, _lastWidth);
    _slide.value = (1.0 - _dragDx / w).clamp(0.0, 1.0);
  }

  void _onDragEnd(DragEndDetails d) {
    if (_selected == null) {
      _slide.value = 0.0;
      _dragDx = 0;
      return;
    }
    final v = d.primaryVelocity ?? 0;
    final w = math.max(120.0, _lastWidth);
    if (v > 250 || _dragDx > w * 0.25) {
      back();
    } else if (context.uiAnimate) {
      _slide.animateTo(
        1.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    } else {
      _slide.value = 1.0;
    }
    _dragDx = 0;
  }

  /// The press never became a sideways drag (a tap, a scroll, a long
  /// press): nothing moved, so nothing to undo. (It used to slide the entry
  /// in again, which, with the entry kept after back, reopened it.)
  void _onDragCancel() {
    _dragDx = 0;
  }

  @override
  void dispose() {
    _slide.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  Widget _buildDetail(BuildContext context, FeedEntry saved) {
    final cmd = saved.command;
    final entry = cmd == null
        ? saved
        : widget.entries.lastWhere(
            (e) => identical(e.command, cmd),
            orElse: () => saved,
          );
    final live =
        widget.runningLast &&
        cmd != null &&
        identical(entry.command, widget.entries.lastOrNull?.command);
    final title = cmd == null
        ? 'output'
        : commandTitle(cmd.text);
    final lines = <LogLine>[
      if (cmd != null) LogLine(title, LineKind.command),
      ...entry.output,
    ];
    final plain = entryText(entry);
    final display = plain.trim().isEmpty ? (live ? '…' : '(no output)') : plain;
    return AgentViewer(
      key: const ValueKey('blob-full-entry'),
      content: AgentViewerContent.text(
        display,
        title: title,
        lines: plain.trim().isEmpty ? null : lines,
      ),
      leading: ActivityGlyph(
        live
            ? ActivityState.running
            : entry.failed
            ? ActivityState.failed
            : ActivityState.done,
        size: 14,
      ),
      follow: live,
      onBack: back,
      onStop: live ? widget.onStop : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Keep the list at a stable tree position (Offstage only while fully
    // covered by the detail view) so its ScrollPosition never resets.
    final list = HistoryBlobContent(
      entries: widget.entries,
      canvases: widget.canvases,
      runningLast: widget.runningLast,
      controller: _listScroll,
      onOpen: openEntry,
      onOpenCanvas: widget.onOpenCanvas,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth.isFinite && constraints.maxWidth > 0) {
          _lastWidth = constraints.maxWidth;
        }
        // Swipe-back only while an entry is open (not over the list, nor
        // while sliding back to it).
        final swipeBack = showingDetail;
        return GestureDetector(
          key: const ValueKey('history-detail-swipe'),
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: swipeBack ? _onDragStart : null,
          onHorizontalDragUpdate: swipeBack ? _onDragUpdate : null,
          onHorizontalDragEnd: swipeBack ? _onDragEnd : null,
          onHorizontalDragCancel: swipeBack ? _onDragCancel : null,
          child: AnimatedBuilder(
            animation: _slide,
            child: list,
            builder: (context, listChild) {
              final t = _slide.value;
              final entry = _selected;
              final showDetail = entry != null && t > 0.0;
              final hideList = entry != null && t >= 1.0;
              return ClipRect(
                child: Stack(
                  alignment: Alignment.bottomCenter,
                  children: [
                    Offstage(
                      offstage: hideList,
                      child: FractionalTranslation(
                        translation: Offset(-0.22 * t, 0),
                        child: Opacity(
                          opacity: (1.0 - 0.35 * t).clamp(0.0, 1.0),
                          child: listChild,
                        ),
                      ),
                    ),
                    if (showDetail)
                      FractionalTranslation(
                        translation: Offset(1.0 - t, 0),
                        child: _buildDetail(context, entry),
                      ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}
