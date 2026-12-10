import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/xterm.dart';

void main() {
  late Terminal terminal;
  late List<String> output;

  Future<void> pump(WidgetTester tester, {required bool touchClicks}) async {
    output = <String>[];
    terminal = Terminal()..onOutput = output.add;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalView(
            terminal,
            // As in the app: finger input reports only scrolling.
            controller: TerminalController(
              pointerInputs: const PointerInputs({PointerInput.scroll}),
            ),
            touchTapsAsClicks: touchClicks,
            hardwareKeyboardOnly: true,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, PointerDeviceKind kind) async {
    final center = tester.getCenter(find.byType(TerminalView));
    final gesture = await tester.startGesture(center, kind: kind);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));
  }

  // zellij enables button tracking with SGR encoding.
  const enableMouse = '\x1b[?1000h\x1b[?1006h';

  testWidgets('a finger tap is reported as a click when mouse mode is on',
      (tester) async {
    await pump(tester, touchClicks: true);
    terminal.write(enableMouse);
    await tap(tester, PointerDeviceKind.touch);
    final clicks = output.where((e) => e.startsWith('\x1b[<0;')).toList();
    expect(clicks, hasLength(2));
    expect(clicks.first, endsWith('M')); // press
    expect(clicks.last, endsWith('m')); // release
  });

  testWidgets('no click without mouse mode', (tester) async {
    await pump(tester, touchClicks: true);
    await tap(tester, PointerDeviceKind.touch);
    expect(output.where((e) => e.startsWith('\x1b[<')), isEmpty);
  });

  testWidgets('no click when the option is off', (tester) async {
    await pump(tester, touchClicks: false);
    terminal.write(enableMouse);
    await tap(tester, PointerDeviceKind.touch);
    expect(output.where((e) => e.startsWith('\x1b[<')), isEmpty);
  });

  testWidgets('a finger drag sends no click', (tester) async {
    await pump(tester, touchClicks: true);
    terminal.write(enableMouse);
    final center = tester.getCenter(find.byType(TerminalView));
    final gesture =
        await tester.startGesture(center, kind: PointerDeviceKind.touch);
    await gesture.moveBy(const Offset(0, 80));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(output.where((e) => e.startsWith('\x1b[<0;')), isEmpty);
  });
}
