# xterm.dart 4.0.0, patched for Terminal Launcher

A copy of xterm 4.0.0 from pub.dev (MIT, see LICENSE) with these changes:

1. `lib/src/terminal_view.dart`: the phone keyboard opens when a tap ends
   (`_onTapUp`), not when a finger touches the terminal (`_onTapDown`).
   Opening it on touch-down shrank the terminal while a long press was still
   held, so the selection landed on text lower down and jumped while
   dragging. Test: test/ui/terminal_bootstrap_test.dart, "a long press
   selects the word under the finger, and doesn't pop the keyboard".

2. `lib/src/ui/gesture/gesture_detector.dart`: `onTapUp` was accepted but
   never called, so `TerminalView(onTapUp:)` and patch 1 never ran. It now
   runs on every single tap (not the second tap of a double tap).

Keep this list current when changing anything here.

## onTapCell (Terminal Launcher 1.10)
`TerminalView.onTapCell(CellOffset) -> bool`: called on a tap that did not
just clear a selection. Returning true (a link was opened) keeps the keyboard
from opening for that tap.

## Escape sequences and the screen model (checked against xterm.js 5)
Claude Code's full-screen view came out garbled. The cause was `CSI row H`;
the rest are gaps found while comparing recordings with xterm.js.
Tests: test/xterm/ (one per sequence, plus replays of recorded sessions).

Parser (`core/escape/parser.dart`):
- **`CSI row H` / `f` with the column left out went to the top-left corner.**
  Omitted parameters now count as 0 and keep their place (`CSI ; 5 H`).
- A sequence with a prefix or an intermediate is no longer taken for the one
  without (`CSI > 4 ; 2 m` set underline and faint).
- SGR: subparameters with colons, 22 also ends bold, 21 is an underline, the
  underline color (58) is skipped, cut-off colors don't throw.
- New: DECRQM (answers "not supported" for modes we don't have, such as
  2026), `CSI ? 6 n`, `CSI s`/`u`, HPR, VPR, HPA, CHT, CBT.
- The text of DCS, APC, PM and SOS strings is not printed.

Terminal and buffer:
- The cursor position report counts from 1 (it counted from 0; Claude Code
  measures character widths with it).
- Zero-width characters join the character before them instead of taking a
  cell. `CellContent.combine`/`text`/`base`: a cell value above U+10FFFF is
  the number of such a combination.
- Last column: the pending wrap ends when the cursor moves, wide characters
  that don't fit wrap, DECAWM off and insert mode (IRM) work.
- Scroll regions: DECSTBM moves the cursor home, a line feed below the region
  doesn't scroll, cursor up/down stop at the margins.
- Erased cells keep only the background; EL 1 and ED 1 include the cursor.
- The alternate screen takes over the cursor position; HTS sets a tab stop.
- Shrinking the main screen keeps rows with text below the cursor (they were
  dropped when the keyboard opened).
- Copied text has blanks for cells the program skipped with cursor moves.

`utils/circular_buffer.dart`: lines moved by assignment stay attached,
`trimStart` keeps the indexes right, and `replaceWith` works after the start
of the list has moved (a new width after `CSI 3 J` lost the text).
