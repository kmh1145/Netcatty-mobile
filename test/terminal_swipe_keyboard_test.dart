import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/xterm.dart';

void main() {
  late Terminal terminal;
  late TerminalController controller;
  late FocusNode focusNode;

  setUp(() {
    terminal = Terminal(maxLines: 1000);
    controller = TerminalController();
    focusNode = FocusNode();
    for (var i = 0; i < 200; i++) {
      terminal.write('line $i\r\n');
    }
  });

  tearDown(() {
    controller.dispose();
    focusNode.dispose();
  });

  Future<void> pumpTerminal(WidgetTester tester) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalView(
              terminal,
              controller: controller,
              focusNode: focusNode,
            ),
          ),
        ),
      );

  Finder view() => find.byType(TerminalView);

  /// Longer than the keyboard delay after a tap.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
  }

  Future<void> touchTap(WidgetTester tester) =>
      tester.tap(view(), kind: PointerDeviceKind.touch);

  testWidgets('a tap focuses the terminal after the double-tap window',
      (tester) async {
    await pumpTerminal(tester);
    await touchTap(tester);
    await tester.pump(const Duration(milliseconds: 100));
    expect(focusNode.hasFocus, isFalse);
    await settle(tester);
    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets('a swipe that starts after a pause does not focus',
      (tester) async {
    await pumpTerminal(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(view()),
      kind: PointerDeviceKind.touch,
    );
    // Longer than the tap recognizer's press timeout, shorter than a long press.
    await tester.pump(kPressTimeout + const Duration(milliseconds: 50));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await settle(tester);

    expect(focusNode.hasFocus, isFalse);
  });

  testWidgets('a press held before lifting does not focus', (tester) async {
    await pumpTerminal(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(view()),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.up();
    await settle(tester);

    expect(focusNode.hasFocus, isFalse);
  });

  testWidgets('a tap that stops a fling does not focus', (tester) async {
    await pumpTerminal(tester);
    await tester.fling(view(), const Offset(0, 300), 2000);
    await tester.pump(const Duration(milliseconds: 50));
    await touchTap(tester);
    await settle(tester);
    expect(focusNode.hasFocus, isFalse);

    // Once the scroll has been quiet for a moment a tap works again.
    await touchTap(tester);
    await settle(tester);
    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets('a double tap selects without raising the keyboard',
      (tester) async {
    await pumpTerminal(tester);
    // On the text at the start of a line, so the double tap selects a word.
    final word = tester.getTopLeft(view()) + const Offset(10, 10);
    await tester.tapAt(word, kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(word, kind: PointerDeviceKind.touch);
    await settle(tester);

    expect(controller.selection, isNotNull);
    expect(focusNode.hasFocus, isFalse);
  });

  testWidgets('a tap that clears a selection does not focus', (tester) async {
    await pumpTerminal(tester);
    controller.setSelection(
      terminal.buffer.createAnchor(0, 0),
      terminal.buffer.createAnchor(4, 0),
    );
    await touchTap(tester);
    await settle(tester);

    expect(controller.selection, isNull);
    expect(focusNode.hasFocus, isFalse);

    await touchTap(tester);
    await settle(tester);
    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets('a mouse click focuses at once', (tester) async {
    await pumpTerminal(tester);
    await tester.tap(view(), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
  });
}
