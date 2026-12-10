// ignore_for_file: implementation_imports
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/src/ui/custom_text_edit.dart';

/// One tap on the iOS return key is reported twice by the engine: first
/// `performAction(newline)`, then an `updateEditingValue` inserting `\n`. The
/// second report can arrive long after the first when the UI thread is busy, so
/// pairing must not depend on timing.
void main() {
  late List<String> events;
  late GlobalKey<CustomTextEditState> key;

  Future<CustomTextEditState> pump(
    WidgetTester tester, {
    bool keepImeContext = false,
  }) async {
    events = <String>[];
    key = GlobalKey<CustomTextEditState>();
    await tester.pumpWidget(
      MaterialApp(
        home: CustomTextEdit(
          key: key,
          focusNode: FocusNode(),
          autofocus: true,
          keepImeContext: keepImeContext,
          onInsert: (text) => events.add('insert:$text'),
          onDelete: () => events.add('delete'),
          onComposing: (_) {},
          onAction: (action) => events.add('action:${action.name}'),
          onKeyEvent: (_, __) => KeyEventResult.ignored,
          child: const SizedBox(),
        ),
      ),
    );
    await tester.pump();
    final state = key.currentState!;
    state.requestKeyboard();
    expect(state.hasInputConnection, isTrue);
    return state;
  }

  TextEditingValue value(String text) => TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );

  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  group('iOS', () {
    testWidgets('return key yields one Enter even when the insert is late',
        (tester) async {
      final state = await pump(tester);
      state.performAction(TextInputAction.newline);
      await tester.pump(const Duration(seconds: 1));
      state.updateEditingValue(value('\n'));
      expect(events, ['action:newline']);
    }, variant: ios);

    testWidgets('text typed after the paired newline is still sent',
        (tester) async {
      final state = await pump(tester);
      state.performAction(TextInputAction.newline);
      state.updateEditingValue(value('\n'));
      state.updateEditingValue(value('l'));
      state.updateEditingValue(value('s'));
      expect(events, ['action:newline', 'insert:l', 'insert:s']);
    }, variant: ios);

    testWidgets('a later newline insert without an action is kept',
        (tester) async {
      final state = await pump(tester);
      state.performAction(TextInputAction.newline);
      state.updateEditingValue(value('\n'));
      state.updateEditingValue(value('\n'));
      expect(events, ['action:newline', 'insert:\n']);
    }, variant: ios);

    testWidgets('keepImeContext: the typed word is not resent with the newline',
        (tester) async {
      final state = await pump(tester, keepImeContext: true);
      state.updateEditingValue(value('h'));
      state.updateEditingValue(value('hi'));
      state.performAction(TextInputAction.newline);
      await tester.pump(const Duration(seconds: 1));
      state.updateEditingValue(value('hi\n'));
      state.updateEditingValue(value('x'));
      expect(events, ['insert:h', 'insert:i', 'action:newline', 'insert:x']);
    }, variant: ios);
  });

  testWidgets('Android: a newline committed as text is still delivered',
      (tester) async {
    final state = await pump(tester);
    state.performAction(TextInputAction.newline);
    state.updateEditingValue(value('\n'));
    expect(events, ['action:newline', 'insert:\n']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
