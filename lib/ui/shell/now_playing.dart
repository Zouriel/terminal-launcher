part of '../terminal_shell.dart';

/// Extrapolates an event's position without asking Android for another state.
/// The caller controls when this is evaluated, so the pane can stop entirely
/// while paused or while the launcher is not visible.
int musicPositionAt(MusicState state, DateTime now) {
  final elapsed = now.millisecondsSinceEpoch - state.positionUpdateTime;
  final position = state.positionMs + (elapsed * state.speed).round();
  if (state.durationMs <= 0) return position.clamp(0, 1 << 31);
  return position.clamp(0, state.durationMs);
}

String musicTimeText(int milliseconds) {
  final seconds = (milliseconds / 1000).floor().clamp(0, 359999);
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes >= 60) {
    final hours = minutes ~/ 60;
    return '$hours:${(minutes % 60).toString().padLeft(2, '0')}:${rest.toString().padLeft(2, '0')}';
  }
  return '$minutes:${rest.toString().padLeft(2, '0')}';
}

String musicProgressText(MusicState state, DateTime now, double width) {
  final position = musicPositionAt(state, now);
  final fraction = state.durationMs <= 0
      ? 0.0
      : (position / state.durationMs).clamp(0.0, 1.0);
  // Eight pixels is the conservative width of one block in the code font.
  // Keep the timestamp in the same terminal line and spend the rest on blocks.
  final timestamp =
      '${musicTimeText(position)}/${musicTimeText(state.durationMs)}';
  final slots = math.max(4, (width / 8).floor() - timestamp.length - 1);
  final filled = (slots * fraction).round().clamp(0, slots);
  return '${'█' * filled}${'░' * (slots - filled)} $timestamp';
}

class NowPlayingPane extends StatefulWidget {
  const NowPlayingPane({
    super.key,
    required this.state,
    required this.resumed,
    required this.clock,
    required this.onControl,
    required this.onSeek,
  });

  final MusicState state;
  final bool resumed;
  final DateTime Function() clock;
  final ValueChanged<String> onControl;
  final ValueChanged<int> onSeek;

  @override
  State<NowPlayingPane> createState() => _NowPlayingPaneState();
}

class _NowPlayingPaneState extends State<NowPlayingPane>
    with WidgetsBindingObserver {
  Timer? _timer;
  late bool _isResumed = widget.resumed;
  late final ValueNotifier<int> _position = ValueNotifier(
    musicPositionAt(widget.state, widget.clock()),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant NowPlayingPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _position.value = musicPositionAt(widget.state, widget.clock());
    if (oldWidget.resumed != widget.resumed) {
      _isResumed = widget.resumed;
    }
    if (oldWidget.resumed != widget.resumed ||
        oldWidget.state.playing != widget.state.playing) {
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (!_isResumed || !widget.state.playing) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_isResumed || !widget.state.playing) return;
      _position.value = musicPositionAt(widget.state, widget.clock());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isResumed = state == AppLifecycleState.resumed;
    _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _position.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The same side margin as the prompt below it, so both are one width.
  @override
  Widget build(BuildContext c) => Padding(
    key: const ValueKey('now-playing'),
    padding: EdgeInsets.only(
      left: c.ui.space1 + 3,
      right: c.ui.space1 + 3,
      top: 3,
    ),
    child: _card(c),
  );

  Widget _card(BuildContext c) => UiCard(
    padding: UiSize.sm,
    glass: false,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: c.ui.surfaceRaised.withValues(alpha: .62),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.ui.primary.withValues(alpha: .34)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 9, 10, 8),
        child: Column(
          children: [
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.ui.primary.withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: c.ui.primary.withValues(alpha: .38),
                      ),
                    ),
                    child: widget.state.artwork?.isNotEmpty != true
                        ? UiIcon(
                            HugeIcons.strokeRoundedMusicNote01,
                            size: 20,
                            color: c.ui.primary,
                          )
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.memory(
                              widget.state.artwork!,
                              width: 38,
                              height: 38,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                            ),
                          ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'NOW PLAYING',
                          style: c.uiText.caption.copyWith(
                            fontSize: 9,
                            letterSpacing: 1.1,
                            color: c.ui.primary,
                          ),
                        ),
                        Text(
                          widget.state.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: c.uiText.code.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: c.ui.text,
                          ),
                        ),
                        Text(
                          widget.state.artist.trim().isEmpty
                              ? (widget.state.appLabel.isEmpty
                                    ? widget.state.package
                                    : widget.state.appLabel)
                              : widget.state.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: c.uiText.code.copyWith(
                            fontSize: 10,
                            color: c.ui.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    widget.state.durationMs <= 0 || !widget.state.canSeek
                        ? 'LIVE'
                        : widget.state.appLabel,
                    style: c.uiText.caption.copyWith(
                      fontSize: 9,
                      letterSpacing: .8,
                      color:
                          widget.state.durationMs <= 0 || !widget.state.canSeek
                          ? c.ui.primary
                          : c.ui.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 40,
              child: Row(
                children: [
                  _MusicControl(
                    label: '[|<]',
                    semanticLabel: 'Previous track',
                    enabled: widget.state.canPrev,
                    onTap: () => widget.onControl('prev'),
                  ),
                  _MusicControl(
                    label: widget.state.playing ? '[||]' : '[> ]',
                    semanticLabel: widget.state.playing ? 'Pause' : 'Play',
                    onTap: () => widget.onControl(
                      widget.state.playing ? 'pause' : 'play',
                    ),
                  ),
                  _MusicControl(
                    label: '[>|]',
                    semanticLabel: 'Next track',
                    enabled: widget.state.canNext,
                    onTap: () => widget.onControl('next'),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (_, constraints) => _MusicSeekTarget(
                        enabled: widget.state.canSeek,
                        width: constraints.maxWidth,
                        state: widget.state,
                        position: _position,
                        onSeek: widget.onSeek,
                      ),
                    ),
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

class _MusicControl extends StatelessWidget {
  const _MusicControl({
    required this.label,
    required this.semanticLabel,
    required this.onTap,
    this.enabled = true,
  });

  final String label;
  final String semanticLabel;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext c) => SizedBox(
    width: 40,
    height: 36,
    child: UiInteractive(
      padTouchTarget: false,
      enabled: enabled,
      semanticLabel: semanticLabel,
      onTap: enabled ? onTap : null,
      builder: (_, state) => DecoratedBox(
        decoration: BoxDecoration(
          color: c.ui.surface,
          shape: BoxShape.circle,
          border: Border.all(color: state.pressed ? c.ui.primary : c.ui.border),
        ),
        child: Center(
          child: Text(
            label,
            style: c.uiText.code.copyWith(
              color: enabled ? c.ui.primary : c.ui.textMuted,
            ),
          ),
        ),
      ),
    ),
  );
}

class _MusicSeekTarget extends StatefulWidget {
  const _MusicSeekTarget({
    required this.enabled,
    required this.width,
    required this.state,
    required this.position,
    required this.onSeek,
  });

  final bool enabled;
  final double width;
  final MusicState state;
  final ValueListenable<int> position;
  final ValueChanged<int> onSeek;

  @override
  State<_MusicSeekTarget> createState() => _MusicSeekTargetState();
}

class _MusicSeekTargetState extends State<_MusicSeekTarget> {
  double _tapX = 0;

  @override
  Widget build(BuildContext c) => Listener(
    onPointerDown: widget.enabled
        ? (event) => _tapX = event.localPosition.dx
        : null,
    child: UiInteractive(
      padTouchTarget: false,
      enabled: widget.enabled,
      semanticLabel: 'Seek in track',
      onTap: widget.enabled && widget.state.durationMs > 0
          ? () => widget.onSeek(
              (widget.state.durationMs * (_tapX / widget.width).clamp(0.0, 1.0))
                  .round(),
            )
          : null,
      builder: (_, state) => Align(
        alignment: Alignment.centerLeft,
        child: ValueListenableBuilder<int>(
          valueListenable: widget.position,
          builder: (_, position, _) => Text(
            musicProgressText(
              widget.state,
              DateTime.fromMillisecondsSinceEpoch(
                widget.state.positionUpdateTime +
                    ((position - widget.state.positionMs) /
                            (widget.state.speed == 0 ? 1 : widget.state.speed))
                        .round(),
              ),
              widget.width,
            ),
            maxLines: 1,
            softWrap: false,
            style: c.uiText.code.copyWith(
              color: state.pressed ? c.ui.primary : c.ui.textMuted,
            ),
          ),
        ),
      ),
    ),
  );
}
