import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../core/contracts.dart';

/// How a `phone ask` is answered (`--options`, `--text`, `--auth`).
enum InlineAskKind { options, text, auth }

/// A `phone ask` shown in the agent conversation while home is in front
/// (the `phoneAsk:` event); `phoneAskEnd:<token>` ends it, however it was
/// answered (here, in the pill, by voice, a notification or a timeout).
class InlineAsk {
  const InlineAsk({
    required this.token,
    required this.question,
    this.kind = InlineAskKind.text,
    this.options = const [],
    this.images = 0,
    this.confirm = false,
    this.dismissAuth = false,
  });

  static const showPrefix = 'phoneAsk:';
  static const endPrefix = 'phoneAskEnd:';

  final String token;
  final String question;
  final InlineAskKind kind;
  final List<String> options;

  /// How many pictures it asks about (none: no pictures).
  final int images;

  /// One picture: "is it this one?" (yes / no). Otherwise pick one of [images].
  final bool confirm;

  /// An auth question whose × may dismiss it (otherwise × means done).
  final bool dismissAuth;

  bool get pictures => images > 0 && kind != InlineAskKind.auth;

  /// The prompt's next line answers it (the text field is the home prompt).
  bool get wantsTyping => kind == InlineAskKind.text || pictures;

  /// The question a `phoneAsk:` event carries; null for anything else.
  static InlineAsk? parse(String event) {
    if (!event.startsWith(showPrefix)) return null;
    try {
      final json = jsonDecode(event.substring(showPrefix.length));
      if (json is! Map) return null;
      final token = json['token']?.toString() ?? '';
      final question = json['question']?.toString() ?? '';
      if (token.isEmpty || question.isEmpty) return null;
      return InlineAsk(
        token: token,
        question: question,
        kind: switch (json['kind']) {
          'options' => InlineAskKind.options,
          'auth' => InlineAskKind.auth,
          _ => InlineAskKind.text,
        },
        options: [
          for (final o in (json['options'] as List?) ?? const []) o.toString(),
        ],
        images: (json['images'] as num?)?.toInt() ?? 0,
        confirm: json['confirm'] == true,
        dismissAuth: json['dismissAuth'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// The token a `phoneAskEnd:` event ends; null for anything else.
  static String? endToken(String event) =>
      event.startsWith(endPrefix) ? event.substring(endPrefix.length) : null;

  /// What [line], typed in the home prompt, answers (the same values the
  /// pill gives); null when it doesn't answer this question.
  String? typedAnswer(String line) {
    final text = line.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();
    if (pictures) {
      if (confirm && RegExp(r'^(yes|yeah|yep|y|this one|that one)[.!]?$').hasMatch(lower)) return 'yes';
      final no = RegExp(r'^(?:none of these|not this|none|nope|nah|no)\b[,.:! ]*(.*)$', caseSensitive: false).firstMatch(text);
      if (no != null) {
        final description = no.group(1)!.trim();
        return description.isEmpty ? 'no' : 'no: $description';
      }
      // Anything else describes what was meant instead (the pill's "Describe it").
      return 'no: $text';
    }
    switch (kind) {
      case InlineAskKind.text:
        return text;
      case InlineAskKind.options:
        final n = int.tryParse(text);
        if (n != null && n >= 1 && n <= options.length) return options[n - 1];
        for (final o in options) {
          if (o.toLowerCase() == lower) return o;
        }
        return null;
      case InlineAskKind.auth:
        return RegExp(r'^(done|ok|okay|yes|finished)[.!]?$').hasMatch(lower) ? 'done' : null;
    }
  }
}

/// The question under the agent's latest message, with its answer UI in the
/// launcher's theme: option chips, Done, pictures to pick or confirm, and a
/// pointer to the prompt for a typed answer.
class AgentQuestionCard extends StatefulWidget {
  const AgentQuestionCard({
    super.key,
    required this.ask,
    required this.platform,
    this.onAnswered,
    this.description,
    this.onType,
  });

  final InlineAsk ask;
  final InlineAskPlatform platform;

  /// Called once an answer (or ×) went to the CLI.
  final VoidCallback? onAnswered;

  /// What is typed in the prompt now: "Not this" / "None of these" send it
  /// as the description (`no: …`). Null or empty: plain `no`.
  final String Function()? description;

  /// Brings the prompt up for a typed answer (null: it already is).
  final VoidCallback? onType;

  @override
  State<AgentQuestionCard> createState() => _AgentQuestionCardState();
}

class _AgentQuestionCardState extends State<AgentQuestionCard> {
  int _selected = 0;
  bool _touched = false;
  bool _sent = false;
  final Map<int, Future<Uint8List?>> _thumbs = {};

  InlineAsk get ask => widget.ask;

  @override
  void didUpdateWidget(AgentQuestionCard old) {
    super.didUpdateWidget(old);
    if (old.ask.token != ask.token) {
      _selected = 0;
      _touched = false;
      _sent = false;
      _thumbs.clear();
    }
  }

  Future<Uint8List?> _thumb(int i) => _thumbs.putIfAbsent(i, () => widget.platform.inlineAskImage(ask.token, i));

  void _touch() {
    if (_touched) return;
    _touched = true;
    widget.platform.touchInlineAsk(ask.token);
  }

  void _send(Future<void> Function() call) {
    if (_sent) return;
    _sent = true;
    call();
    widget.onAnswered?.call();
  }

  void _answer(String answer) => _send(() => widget.platform.answerInlineAsk(ask.token, answer));

  void _no() {
    final d = widget.description?.call().trim() ?? '';
    _answer(d.isEmpty ? 'no' : 'no: $d');
  }

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final gap = SizedBox(height: t.space2);
    return Listener(
      onPointerDown: (_) => _touch(),
      child: Container(
        key: const ValueKey('ask-card'),
        margin: const EdgeInsets.fromLTRB(10, 2, 10, 10),
        padding: const EdgeInsets.fromLTRB(12, 10, 6, 12),
        decoration: BoxDecoration(
          color: t.surfaceRaised,
          border: Border.all(color: t.primary.withValues(alpha: .55)),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1, right: 8),
                  child: UiIcon(HugeIcons.strokeRoundedHelpCircle, size: 16, color: t.primary),
                ),
                Expanded(
                  child: Text(
                    ask.question,
                    key: const ValueKey('ask-question'),
                    style: context.uiText.code.copyWith(fontSize: 13, height: 18 / 13, color: t.text),
                  ),
                ),
                Semantics(
                  button: true,
                  label: 'Dismiss the question',
                  child: GestureDetector(
                    key: const ValueKey('ask-dismiss'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _send(() => widget.platform.dismissInlineAsk(ask.token)),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 8, 6),
                      child: Text('×', style: context.uiText.code.copyWith(fontSize: 20, height: 1, color: t.textMuted)),
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [gap, ..._answerUi(context)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _answerUi(BuildContext context) {
    final t = context.ui;
    final hint = context.uiText.code.copyWith(fontSize: 11, height: 15 / 11, color: t.textMuted);
    Widget typeHint(String text) => GestureDetector(
          key: const ValueKey('ask-type-hint'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.onType,
          child: Text(widget.onType == null ? '$text below' : '$text: tap here', style: hint),
        );
    Widget button(String key, String label, VoidCallback onPressed, {bool primary = false}) => UiButton(
          key: ValueKey(key),
          label: label,
          size: UiSize.sm,
          variant: primary ? UiButtonVariant.primary : UiButtonVariant.outline,
          onPressed: onPressed,
        );
    final row = SizedBox(width: t.space2);
    if (ask.pictures) {
      final many = !ask.confirm;
      return [
        if (many)
          SizedBox(
            height: 96,
            child: ListView.separated(
              key: const ValueKey('ask-thumbs'),
              scrollDirection: Axis.horizontal,
              itemCount: ask.images,
              separatorBuilder: (_, _) => row,
              itemBuilder: (_, i) => _Thumb(
                key: ValueKey('ask-thumb-$i'),
                bytes: _thumb(i),
                size: 96,
                selected: i == _selected,
                onTap: () => setState(() => _selected = i),
              ),
            ),
          )
        else
          _Thumb(key: const ValueKey('ask-thumb-0'), bytes: _thumb(0), size: 150, wide: true),
        SizedBox(height: t.space2),
        Wrap(
          spacing: t.space2,
          runSpacing: t.space2,
          children: many
              ? [
                  button('ask-use', 'Use this', () => _send(() => widget.platform.pickInlineAskImage(ask.token, _selected)), primary: true),
                  button('ask-browse', 'Browse all photos', () => widget.platform.browseInlineAskPhotos(ask.token)),
                  button('ask-none', 'None of these', _no),
                ]
              : [
                  button('ask-yes', 'Use this', () => _answer('yes'), primary: true),
                  button('ask-no', 'Not this', _no),
                  button('ask-browse', 'Browse all photos', () => widget.platform.browseInlineAskPhotos(ask.token)),
                ],
        ),
        SizedBox(height: t.space1),
        typeHint('Or describe it'),
      ];
    }
    return switch (ask.kind) {
      InlineAskKind.options => [
          Wrap(
            spacing: t.space2,
            runSpacing: t.space2,
            children: [
              for (final (i, o) in ask.options.indexed)
                UiButton(
                  key: ValueKey('ask-option-$i'),
                  label: o,
                  size: UiSize.sm,
                  variant: UiButtonVariant.secondary,
                  onPressed: () => _answer(o),
                ),
            ],
          ),
        ],
      InlineAskKind.auth => [
          Align(
            alignment: Alignment.centerLeft,
            child: button('ask-done', 'Done', () => _answer('done'), primary: true),
          ),
        ],
      InlineAskKind.text => [typeHint('Type your answer')],
    };
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({super.key, required this.bytes, required this.size, this.selected = false, this.wide = false, this.onTap});
  final Future<Uint8List?> bytes;
  final double size;
  final bool selected;
  final bool wide;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final radius = BorderRadius.circular(12);
    final image = FutureBuilder<Uint8List?>(
      future: bytes,
      builder: (context, snap) {
        final data = snap.data;
        if (data == null || data.isEmpty) return ColoredBox(color: t.surface);
        return Image.memory(data, fit: BoxFit.cover, gaplessPlayback: true);
      },
    );
    return GestureDetector(
      onTap: onTap,
      child: AnimatedOpacity(
        duration: context.uiAnimate ? context.ui.motionFast : Duration.zero,
        opacity: wide || selected ? 1 : .62,
        child: Container(
          width: wide ? double.infinity : size,
          height: size,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: selected ? Border.all(color: t.primary, width: 3) : null,
          ),
          child: ClipRRect(borderRadius: radius, child: image),
        ),
      ),
    );
  }
}
