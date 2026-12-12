import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/xterm.dart';

TerminalTheme theme(Color background) => TerminalTheme(
      cursor: TerminalThemes.defaultTheme.cursor,
      selection: TerminalThemes.defaultTheme.selection,
      foreground: TerminalThemes.defaultTheme.foreground,
      background: background,
      black: TerminalThemes.defaultTheme.black,
      red: TerminalThemes.defaultTheme.red,
      green: TerminalThemes.defaultTheme.green,
      yellow: TerminalThemes.defaultTheme.yellow,
      blue: TerminalThemes.defaultTheme.blue,
      magenta: TerminalThemes.defaultTheme.magenta,
      cyan: TerminalThemes.defaultTheme.cyan,
      white: TerminalThemes.defaultTheme.white,
      brightBlack: TerminalThemes.defaultTheme.brightBlack,
      brightRed: TerminalThemes.defaultTheme.brightRed,
      brightGreen: TerminalThemes.defaultTheme.brightGreen,
      brightYellow: TerminalThemes.defaultTheme.brightYellow,
      brightBlue: TerminalThemes.defaultTheme.brightBlue,
      brightMagenta: TerminalThemes.defaultTheme.brightMagenta,
      brightCyan: TerminalThemes.defaultTheme.brightCyan,
      brightWhite: TerminalThemes.defaultTheme.brightWhite,
      searchHitBackground: TerminalThemes.defaultTheme.searchHitBackground,
      searchHitBackgroundCurrent:
          TerminalThemes.defaultTheme.searchHitBackgroundCurrent,
      searchHitForeground: TerminalThemes.defaultTheme.searchHitForeground,
    );

void main() {
  late Terminal terminal;
  late List<String> output;

  Future<void> pump(WidgetTester tester, Color background) => tester.pumpWidget(
        MaterialApp(
          home: TerminalView(
            terminal,
            // A fresh theme object on every build, as the app does.
            theme: theme(background),
            hardwareKeyboardOnly: true,
          ),
        ),
      );

  setUp(() {
    output = <String>[];
    terminal = Terminal()..onOutput = output.add;
  });

  testWidgets('a rebuild with an equal theme sends no report', (tester) async {
    await pump(tester, const Color(0xff101418));
    terminal.write('\x1b[?2031h'); // zellij asks for scheme notifications
    output.clear();
    await pump(tester, const Color(0xff101418));
    await pump(tester, const Color(0xff1a1f24)); // still dark
    expect(output, isEmpty);
  });

  testWidgets('switching dark to light sends one report', (tester) async {
    await pump(tester, const Color(0xff101418));
    terminal.write('\x1b[?2031h');
    output.clear();
    await pump(tester, const Color(0xfffafafa));
    expect(output, ['\x1b[?997;2n']);
  });
}
