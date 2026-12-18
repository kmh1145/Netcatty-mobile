# Vendored xterm2

Source: xterm2 5.2.0 (https://github.com/SoFluffyOS/xterm2, tag `5.2.0`), MIT licensed (see LICENSE).

Local change: `TerminalView` reports a color scheme change (`CSI ? 997 ; n`,
mode 2031) only when the theme switches between dark and light. It compared
`TerminalTheme` objects, which have no value equality and are rebuilt with the
widget, so every rebuild sent a report.

Local change: Private Use Area glyphs wider than their cell (Nerd Font icons,
about one em against a cell of about 0.6 em) are no longer clipped in half by
the painter. Following WezTerm, such an icon spills into the next cell when
that cell is blank and is scaled down to fit otherwise; see
`lib/src/ui/glyph_fit.dart` and its use in `lib/src/ui/painter.dart`.

Local change: an opt-in `keepImeContext` flag on `TerminalView` / `CustomTextEdit`
(off by default, which keeps the upstream behaviour unchanged).

With the flag on, the hidden platform text field keeps the word being typed
instead of being reset after every key, so keyboards show stable suggestions.
Each committed update is diffed against the previous committed text and sent
as deletes plus inserted text. The field is reset only when deleting runs past
the start or after a line is submitted; resetting it elsewhere desynchronises
keyboards that keep their own copy of the text.

Local change: iOS return-key pairing in `CustomTextEdit` (iOS only). One tap
on the iOS return key is reported as `performAction(newline)` and then as an
editing update inserting `\n`. The update that follows the action has that
`\n` dropped, matched by order rather than by time, and with `keepImeContext`
the field is no longer reset in `performAction`, so the late `word\n` update
does not resend the word.

Local change: an opt-in `touchTapsAsClicks` flag on `TerminalView` (off by
default). When the running program has enabled mouse reporting, a completed
finger tap is sent as a left-button press and release at the tapped cell, so
zellij tabs and panes can be tapped. The press is not sent on touch-down, which
would leave the button held when the touch turns into a scroll or long press.

Local change: a touch on `TerminalView` raises the keyboard only for a
deliberate tap, as Termius does. Focus moved from tap down to tap up: the tap
recognizer reports tap down once a finger has rested for its press timeout
(100 ms), before a following swipe wins the gesture, so scrolling often opened
the keyboard. A touch tap is also ignored when the press lasted 300 ms or more,
when it lands during a scroll or within 300 ms of one ending (stopping a
fling), and when it leaves a selection (a double or triple tap); otherwise the
keyboard opens after the double-tap window, and any new touch in that window
cancels it. A tap that clears a selection still only clears it. Mouse clicks
focus at once.

Local change: visible-line highlight decorator and `BufferLine.version`
(`lib/src/core/buffer/line.dart`, `lib/src/ui/line_decorator.dart`,
`lib/src/ui/painter.dart`, `lib/src/ui/render.dart`,
`lib/src/terminal_view.dart`). Adds an opt-in `TerminalLineDecorator`
evaluated only for visible rows during paint (supporting both background spans
and `ParagraphCache`-compatible foreground/bold overrides) and a per-line
mutation counter so keyword highlighting caches unchanged lines without scanning
scrollback.

Local change: rendering & IME performance optimizations across tmux and normal
SSH sessions (`lib/src/ui/terminal_theme.dart`, `lib/src/ui/custom_text_edit.dart`,
`lib/src/ui/render.dart`, `lib/src/ui/painter.dart`):
- `TerminalTheme` implements value equality (`==` / `hashCode`) so parent
  widget rebuilds do not clear `_paragraphCache` or rebuild the palette.
- `RenderTerminal` coalesces IME editable rect updates to once per frame via
  `SchedulerBinding.addPostFrameCallback` when focused, and marks paint instead
  of layout on scroll; `CustomTextEditState.setEditableRect` deduplicates
  unchanged sizes and caret rects to avoid redundant platform-channel IPC.
- `TerminalPainter` bumps `ParagraphCache` to 4096 entries, fast-skips default
  background cells without copying `CellData`, batches strictly monospace ASCII
  and strict double-width CJK text runs into single `Paragraph` layouts, and
  caches unchanged unhighlighted foreground rows as bounded LRU `ui.Picture`s
  keyed by `BufferLine.version`; `RenderTerminal` reuses a scratch `CellData`
  for cursor metrics/colors and clips Pass 1 around selected segments so colored
  or keyword-highlighted selected text renders in a single aligned pass with
  matching `highlightSpans` instead of ghosting over Pass 1.

To upgrade: copy the new release's `lib/`, `LICENSE` and `pubspec.yaml` here and
re-apply the changes in `lib/src/core/buffer/line.dart`,
`lib/src/ui/custom_text_edit.dart`, `lib/src/ui/line_decorator.dart`,
`lib/src/terminal_view.dart`, `lib/src/ui/terminal_theme.dart`,
`lib/src/ui/glyph_fit.dart`, `lib/src/ui/render.dart`, and
`lib/src/ui/painter.dart`.
