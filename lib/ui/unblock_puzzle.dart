import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../engine/puzzles.dart';

/// Puzzles to solve in a row before reels blocking turns off. A wrong answer
/// starts the count again with a new puzzle.
const unblockSolvesNeeded = 3;

/// Shows the unblock puzzle for [what] (the apps being unblocked). True only
/// when [solves] puzzles were answered in a row; closing it keeps the block.
Future<bool> showUnblockPuzzle(
  BuildContext context,
  String what, {
  PuzzleGenerator? generator,
  int solves = unblockSolvesNeeded,
}) async {
  final ok = await showUiModal<bool>(
    context: context,
    title: 'Unblock reels',
    size: UiModalSize.sm,
    closeOnBackdrop: false,
    builder: (_) => UnblockPuzzle(
      what: what,
      generator: generator ?? PuzzleGenerator(),
      solves: solves,
    ),
  );
  return ok == true;
}

class UnblockPuzzle extends StatefulWidget {
  const UnblockPuzzle({
    super.key,
    required this.what,
    required this.generator,
    this.solves = unblockSolvesNeeded,
  });

  final String what;
  final PuzzleGenerator generator;
  final int solves;

  @override
  State<UnblockPuzzle> createState() => _UnblockPuzzleState();
}

class _UnblockPuzzleState extends State<UnblockPuzzle> {
  late Puzzle _puzzle = widget.generator.next();
  final _answer = TextEditingController();
  final _focus = FocusNode();
  int _solved = 0;
  bool _wrong = false;

  @override
  void dispose() {
    _answer.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _check() {
    if (_answer.text.trim().isEmpty) return;
    if (_puzzle.check(_answer.text)) {
      if (_solved + 1 >= widget.solves) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _solved++;
        _wrong = false;
        _puzzle = widget.generator.next();
      });
    } else {
      setState(() {
        _solved = 0;
        _wrong = true;
        _puzzle = widget.generator.next();
      });
    }
    _answer.clear();
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(height: context.ui.space3);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiText(
          'Turning off the block for ${widget.what}. Solve ${widget.solves} in a row.',
          tone: UiTextTone.muted,
        ),
        gap,
        UiText(
          _puzzle.question,
          key: const ValueKey('puzzle-question'),
          variant: UiTextVariant.h3,
          textAlign: TextAlign.center,
        ),
        gap,
        UiInput(
          key: const ValueKey('puzzle-answer'),
          controller: _answer,
          focusNode: _focus,
          autofocus: true,
          semanticLabel: 'Answer',
          placeholder: 'answer',
          invalid: _wrong,
          keyboardType: _puzzle.numeric
              ? const TextInputType.numberWithOptions(signed: true)
              : TextInputType.visiblePassword,
          inputFormatters: [LengthLimitingTextInputFormatter(16)],
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _check(),
        ),
        gap,
        UiText(
          _wrong
              ? 'Wrong: back to 0 of ${widget.solves}, new puzzle.'
              : '$_solved of ${widget.solves} solved',
          key: const ValueKey('puzzle-progress'),
          variant: UiTextVariant.caption,
          tone: _wrong ? UiTextTone.standard : UiTextTone.muted,
        ),
        SizedBox(height: context.ui.space2),
        UiProgressBar(value: _solved * 100 / widget.solves, label: 'Puzzles solved'),
        gap,
        Row(
          children: [
            Expanded(
              child: UiButton(
                key: const ValueKey('puzzle-keep'),
                label: 'Keep blocked',
                variant: UiButtonVariant.ghost,
                block: true,
                onPressed: () => Navigator.of(context).pop(false),
              ),
            ),
            SizedBox(width: context.ui.space2),
            Expanded(
              child: UiButton(
                key: const ValueKey('puzzle-check'),
                label: 'Check',
                block: true,
                onPressed: _check,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
