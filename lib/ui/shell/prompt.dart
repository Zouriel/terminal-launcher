part of '../terminal_shell.dart';

class _Suggestions extends StatelessWidget {
  const _Suggestions({
    required this.items,
    required this.selected,
    required this.onTap,
  });
  final List<Suggestion> items;
  final int selected;
  final ValueChanged<Suggestion> onTap;
  @override
  Widget build(BuildContext c) => Padding(
    padding: EdgeInsets.symmetric(horizontal: c.ui.space1),
    child: SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (var i = 0; i < items.length; i++)
            UiInteractive(
              key: ValueKey('suggestion-chip-${items[i].display}'),
              padTouchTarget: false,
              onTap: () => onTap(items[i]),
              builder: (_, state) => Padding(
                padding: EdgeInsets.symmetric(horizontal: c.ui.space3),
                child: Center(
                  child: Text(
                    items[i].display,
                    style: c.uiText.code.copyWith(
                      color: i == selected % items.length
                          ? c.ui.primary
                          : c.ui.textMuted,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _Prompt extends StatelessWidget {
  const _Prompt({
    super.key,
    required this.dir,
    required this.controller,
    required this.focus,
    required this.onChanged,
    required this.onSubmitted,
    this.autofocus = true,
    this.voicePhase = VoicePhase.off,
    this.voiceMuted = false,
    this.voiceWorking = false,
    this.agentBusy = false,
    this.onVoice,
    this.onVoiceEnd,
    this.onVoiceCountdown,
    this.onStop,
    this.onCamera,
  });
  final VoicePhase voicePhase;
  final bool voiceMuted;
  final bool voiceWorking;
  final bool agentBusy;

  /// The mic: voice on (off), or mute / unmute (on); null hides it.
  final VoidCallback? onVoice;

  /// Holding the mic for 3 s ends voice.
  final VoidCallback? onVoiceEnd;
  final ValueChanged<int?>? onVoiceCountdown;

  /// Ends the agent's answer (shown while it works).
  final VoidCallback? onStop;

  /// The camera, next to the mic: a photo for the agent (the image task);
  /// null hides it.
  final VoidCallback? onCamera;
  final String dir;
  final TextEditingController controller;
  final FocusNode focus;
  final bool autofocus;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  @override
  // Same side margin as the key caps, so the prompt lines up with them.
  Widget build(BuildContext c) => Padding(
    padding: EdgeInsets.symmetric(horizontal: c.ui.space1 + 3, vertical: 3),
    child: UiCard(
      padding: UiSize.sm,
      glass: false,
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            Padding(
              padding: EdgeInsets.only(left: c.ui.space2, right: c.ui.space1),
              child: Text(
                '$dir \$',
                style: c.uiText.code.copyWith(color: c.ui.primary),
              ),
            ),
            Expanded(
              child: UiTextEditor(
                controller: controller,
                focusNode: focus,
                style: c.uiText.code.copyWith(color: c.ui.text),
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                semanticLabel: 'Command prompt',
                autofocus: autofocus,
                padding: EdgeInsets.symmetric(vertical: c.ui.space2),
              ),
            ),
            if (agentBusy && onStop != null)
              _promptButton(
                c,
                key: const ValueKey('agent-stop'),
                icon: HugeIcons.strokeRoundedStopCircle,
                semantic: 'Stop the agent',
                on: true,
                onTap: onStop!,
              ),
            if (onCamera != null)
              _promptButton(
                c,
                key: const ValueKey('agent-camera'),
                icon: HugeIcons.strokeRoundedCamera01,
                semantic: 'Photo for the agent: take one or choose from gallery',
                on: false,
                onTap: onCamera!,
              ),
            if (onVoice != null)
              VoiceMicButton(
                phase: voicePhase,
                muted: voiceMuted,
                working: voiceWorking,
                onTap: onVoice!,
                onEnd: onVoiceEnd ?? () {},
                onCountdown: onVoiceCountdown,
              ),
          ],
        ),
      ),
    ),
  );

  Widget _promptButton(
    BuildContext c, {
    required Key key,
    required UiIconData icon,
    required String semantic,
    required bool on,
    required VoidCallback onTap,
  }) => SizedBox(
    key: key,
    width: 40,
    height: 40,
    child: UiInteractive(
      onTap: onTap,
      semanticLabel: semantic,
      builder: (_, state) => AnimatedOpacity(
        opacity: state.pressed ? .55 : 1,
        duration: c.uiAnimate ? c.ui.motionFast : Duration.zero,
        child: Center(
          child: UiIcon(
            icon,
            size: 20,
            color: on ? c.ui.primary : c.ui.textMuted,
          ),
        ),
      ),
    ),
  );
}

class _Pane extends StatelessWidget {
  const _Pane({
    required this.spec,
    required this.selected,
    required this.controller,
    required this.onTap,
    required this.iconFor,
    required this.colourIcons,
  });
  final PaneSpec spec;
  final int selected;
  final ScrollController controller;
  final ValueChanged<int> onTap;
  final Future<List<int>?> Function(String package) iconFor;
  final bool colourIcons;

  @override
  Widget build(BuildContext c) {
    return Padding(
      padding: EdgeInsets.all(c.ui.space1),
      child: SizedBox(
        height: 190,
        child: UiCard(
          padding: UiSize.sm,
          glass: false,
          child: SizedBox(
            height: 162,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: c.ui.space2,
                    vertical: c.ui.space1,
                  ),
                  child: Text(spec.title, style: c.uiText.caption),
                ),
                Expanded(
                  child: UiScrollFade(
                    axis: Axis.vertical,
                    child: ListView.builder(
                      controller: controller,
                      itemCount: spec.rows.length,
                      itemBuilder: (_, i) {
                        final row = spec.rows[i];
                        return UiInteractive(
                          padTouchTarget: false,
                          selected: i == selected,
                          onTap: () => onTap(i),
                          builder: (_, state) => Container(
                            height: 30,
                            color: i == selected
                                ? c.ui.primary
                                : const Color(0x00000000),
                            padding: EdgeInsets.symmetric(
                              horizontal: c.ui.space2,
                            ),
                            child: Row(
                              children: [
                                if (row.leading != null)
                                  Padding(
                                    padding: EdgeInsets.only(
                                      right: c.ui.space2,
                                    ),
                                    child: row.leading!.contains('.')
                                        ? FutureBuilder<List<int>?>(
                                            future: _iconFuture(row.leading!),
                                            builder: (_, snapshot) {
                                              final bytes = snapshot.data;
                                              if (bytes == null) {
                                                return UiIcon(
                                                  HugeIcons.strokeRoundedFile01,
                                                  size: 14,
                                                  color: i == selected
                                                      ? c.ui.primaryContrast
                                                      : c.ui.text,
                                                );
                                              }
                                              final image = Image(
                                                image: _iconImage(
                                                  row.leading!,
                                                  bytes,
                                                ),
                                                width: 14,
                                                height: 14,
                                                fit: BoxFit.contain,
                                                gaplessPlayback: true,
                                              );
                                              return colourIcons
                                                  ? image
                                                  : ColorFiltered(
                                                      colorFilter:
                                                          monochromeIconFilter(
                                                            i == selected
                                                                ? c.ui.primaryContrast
                                                                : c.ui.text,
                                                          ),
                                                      child: image,
                                                    );
                                            },
                                          )
                                        : UiIcon(
                                            _icon(row.leading!),
                                            size: 14,
                                            color: i == selected
                                                ? c.ui.primaryContrast
                                                : c.ui.text,
                                          ),
                                  ),
                                Expanded(
                                  child: Text(
                                    row.title,
                                    style: c.uiText.code.copyWith(
                                      fontSize: 13,
                                      color: i == selected
                                          ? c.ui.primaryContrast
                                          : c.ui.text,
                                    ),
                                  ),
                                ),
                                if (row.detail.isNotEmpty)
                                  Text(row.detail, style: c.uiText.caption),
                                if (row.trailing.isNotEmpty)
                                  Padding(
                                    padding: EdgeInsets.only(left: c.ui.space2),
                                    child: Text(
                                      row.trailing,
                                      style: c.uiText.caption,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static final Map<String, Future<List<int>?>> _iconFutures = {};

  /// One image provider per app, so a rebuild (each keystroke, each minute)
  /// reuses the decoded icon instead of decoding it again and blinking.
  static final Map<String, MemoryImage> _iconImages = {};
  static MemoryImage _iconImage(String package, List<int> bytes) => _iconImages
      .putIfAbsent(package, () => MemoryImage(Uint8List.fromList(bytes)));

  /// A missing icon is not remembered, so it is asked for again next time
  /// (it can be missing only while the app list is still loading).
  Future<List<int>?> _iconFuture(String package) => _iconFutures.putIfAbsent(
    package,
    () => iconFor(package).then((bytes) {
      if (bytes == null) _iconFutures.remove(package);
      return bytes;
    }),
  );

  static UiIconData _icon(String name) => switch (name) {
    'folder' => HugeIcons.strokeRoundedFolder01,
    'file' => HugeIcons.strokeRoundedFile01,
    'up' => HugeIcons.strokeRoundedArrowUp01,
    'out' => HugeIcons.strokeRoundedArrowUpRight01,
    'in' => HugeIcons.strokeRoundedArrowDownLeft01,
    _ => HugeIcons.strokeRoundedCancel01,
  };
}
