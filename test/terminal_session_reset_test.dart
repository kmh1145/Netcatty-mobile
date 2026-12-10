import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/ssh/terminal_session_reset.dart';
import 'package:xterm2/xterm.dart';

void main() {
  late Terminal terminal;
  late List<String> output;

  setUp(() {
    output = <String>[];
    terminal = Terminal()
      ..onOutput = output.add
      ..onColorSchemeQuery = () => TerminalColorScheme.dark;
    terminal.write('user@host:~\$ zellij a code\r\n');
    // What zellij turns on: alternate screen, button + any-event mouse
    // tracking in SGR encoding, focus and color scheme reports, bracketed
    // paste and the kitty keyboard protocol.
    terminal.write(
      '\x1b[?1049h\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h'
      '\x1b[?1004h\x1b[?2031h\x1b[?2004h\x1b[>1u',
    );
    terminal.write('zellij screen');
  });

  test('a dropped zellij leaves its modes on (precondition)', () {
    expect(terminal.isUsingAltBuffer, isTrue);
    expect(terminal.mouseMode, isNot(MouseMode.none));
    expect(terminal.reportColorSchemeMode, isTrue);
    expect(terminal.bracketedPasteMode, isTrue);
    expect(terminal.reportFocusMode, isTrue);
    expect(terminal.kittyKeyboardMode, isNot(0));
  });

  test('the reset clears every mode the program left on', () {
    resetTerminalForNewSession(terminal);
    expect(terminal.isUsingAltBuffer, isFalse);
    expect(terminal.mouseMode, MouseMode.none);
    expect(terminal.reportColorSchemeMode, isFalse);
    expect(terminal.bracketedPasteMode, isFalse);
    expect(terminal.reportFocusMode, isFalse);
    expect(terminal.kittyKeyboardMode, 0);
  });

  test('after the reset the new shell receives no reports as text', () {
    resetTerminalForNewSession(terminal);
    output.clear();
    terminal.mouseInput(
      TerminalMouseButton.wheelUp,
      TerminalMouseButtonState.down,
      const CellOffset(46, 31),
    );
    terminal.reportColorSchemeChange();
    terminal.focusInput(false);
    expect(output, isEmpty);
  });

  test('the main screen history is kept, the dead screen is not', () {
    resetTerminalForNewSession(terminal);
    final text = terminal.buffer.getText();
    expect(text, contains('zellij a code'));
    expect(text, isNot(contains('zellij screen')));
  });
}
