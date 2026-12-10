import 'package:xterm2/xterm.dart';

/// Prepares a terminal that is reused for a new connection after the old one
/// dropped.
///
/// A full-screen program such as zellij, tmux or vim turns on terminal modes
/// (mouse reporting, color scheme notifications, bracketed paste, focus
/// reporting, the kitty keyboard protocol, the alternate screen) and turns
/// them off again when it exits. When the connection drops, the program never
/// gets to exit cleanly, so the modes stay on. The new connection starts in a
/// plain shell, which then receives mouse and color scheme reports such as
/// `ESC[<65;47;32M` or `ESC[?997;1n` as typed text.
///
/// This leaves the alternate screen (keeping the main screen's history,
/// discarding the dead program's screen) and applies a soft reset (DECSTR),
/// which clears those modes without erasing the scrollback.
void resetTerminalForNewSession(Terminal terminal) {
  if (terminal.isUsingAltBuffer) {
    terminal.useMainBuffer();
    terminal.clearAltBuffer();
  }
  terminal.softReset();
}
