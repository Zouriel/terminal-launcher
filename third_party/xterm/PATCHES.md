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
