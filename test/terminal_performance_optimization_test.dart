import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/terminal/terminal_output_batcher.dart';
import 'package:netcatty_mobile/infrastructure/terminal/terminal_search_and_highlight.dart';
import 'package:xterm2/src/ui/painter.dart';
import 'package:xterm2/xterm.dart';

TerminalTheme _themeWith({Color? foreground, Color? background}) =>
    TerminalTheme(
      cursor: TerminalThemes.defaultTheme.cursor,
      selection: TerminalThemes.defaultTheme.selection,
      foreground: foreground ?? TerminalThemes.defaultTheme.foreground,
      background: background ?? TerminalThemes.defaultTheme.background,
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
  group('TerminalOutputBatcher', () {
    test('delivers leading-edge interactive output immediately', () {
      var now = DateTime(2026, 1, 1, 0, 0, 0);
      final writes = <String>[];
      final batcher = TerminalOutputBatcher(
        writes.add,
        frameInterval: const Duration(milliseconds: 12),
        now: () => now,
      );
      addTearDown(batcher.dispose);

      batcher.add('a');
      expect(writes, ['a']);
      expect(batcher.hasPending, isFalse);

      now = now.add(const Duration(milliseconds: 12));
      batcher.add('b');
      expect(writes, ['a', 'b']);
    });

    test('coalesces burst chunks within frameInterval', () async {
      var now = DateTime(2026, 1, 1, 0, 0, 0);
      final writes = <String>[];
      final batcher = TerminalOutputBatcher(
        writes.add,
        frameInterval: const Duration(milliseconds: 16),
        now: () => now,
      );
      addTearDown(batcher.dispose);

      batcher.add('prompt> ');
      expect(writes, ['prompt> ']);

      now = now.add(const Duration(milliseconds: 2));
      batcher.add('line 1\r\n');
      batcher.add('line 2\r\n');
      batcher.add('line 3\r\n');
      expect(writes, ['prompt> ']);
      expect(batcher.pendingChars, 24);

      now = now.add(const Duration(milliseconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(writes, ['prompt> ', 'line 1\r\nline 2\r\nline 3\r\n']);
      expect(batcher.hasPending, isFalse);
    });

    test('time-slices floods without splitting UTF-16 surrogate pairs',
        () async {
      var now = DateTime(2026, 1, 1, 0, 0, 0);
      final writes = <String>[];
      final batcher = TerminalOutputBatcher(
        writes.add,
        frameInterval: const Duration(milliseconds: 5),
        maxCharsPerFlush: 4,
        immediateThreshold: 2,
        now: () => now,
      );
      addTearDown(batcher.dispose);

      // 'aaa' (3) + '🚀' (2 code units) + 'bbb' (3): budget=4 lands inside '🚀'.
      batcher.add('aaa🚀bbb');
      expect(writes, isEmpty);

      await Future<void>.delayed(const Duration(milliseconds: 35));
      expect(writes.join(), 'aaa🚀bbb');
      expect(writes.first, 'aaa🚀');
    });

    test('flushAll drains remaining chunks and dispose cancels pending work',
        () async {
      var now = DateTime(2026, 1, 1, 0, 0, 0);
      final writes = <String>[];
      final batcher = TerminalOutputBatcher(
        writes.add,
        frameInterval: const Duration(milliseconds: 50),
        now: () => now,
      );

      batcher.add('first');
      now = now.add(const Duration(milliseconds: 1));
      batcher.add('second');
      batcher.add('third');
      batcher.flushAll();
      expect(writes, ['first', 'secondthird']);
      expect(batcher.hasPending, isFalse);

      now = now.add(const Duration(milliseconds: 1));
      batcher.add('queued');
      batcher.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(writes, ['first', 'secondthird']);
    });
  });

  group('TerminalTheme equality', () {
    test('compares all color fields by value', () {
      final a = _themeWith();
      final b = _themeWith();
      final c = _themeWith(foreground: const Color(0xFFABCDEF));

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });
  });

  group('TerminalPainter optimizations', () {
    test('preserves caches on equal theme and invalidates on line mutation',
        () {
      final terminal = Terminal(maxLines: 100);
      terminal.write('Hello tmux status line \x1b[32mok\x1b[0m\r\n');
      terminal.write('Wide CJK 中文字符 and emoji 🚀\r\n');

      final painter = TerminalPainter(
        theme: _themeWith(),
        textStyle: const TerminalStyle(fontSize: 13),
        textScaler: TextScaler.noScaling,
      );
      addTearDown(painter.dispose);

      void paintVisible() {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        for (var i = 0; i < 4; i++) {
          final line = terminal.buffer.lines[i];
          painter.paintLineBackgrounds(canvas, Offset(0, i * 16.0), line);
          painter.paintLineForegrounds(canvas, Offset(0, i * 16.0), line);
        }
        recorder.endRecording().dispose();
      }

      paintVisible();
      final initialPictures = painter.linePictureCacheLength;
      final initialParagraphs = painter.paragraphCacheLength;
      expect(initialPictures, greaterThan(0));

      // Re-assigning an equal TerminalTheme keeps caches intact.
      painter.theme = _themeWith();
      expect(painter.linePictureCacheLength, initialPictures);
      expect(painter.paragraphCacheLength, initialParagraphs);

      // Mutating a line changes its version and refreshes safely.
      terminal.write('Updated row!\r\n');
      paintVisible();
      expect(painter.linePictureCacheLength,
          greaterThanOrEqualTo(initialPictures));

      // Distinct theme invalidates caches cleanly.
      painter.theme = _themeWith(background: const Color(0xFF223344));
      expect(painter.linePictureCacheLength, 0);
      expect(painter.paragraphCacheLength, 0);
    });
  });

  group('TerminalView IME throttling & scroll smoothness', () {
    testWidgets(
        'coalesces IME editable rect updates and scrolls long buffer cleanly',
        (tester) async {
      final imeMethods = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.textInput, (call) async {
        imeMethods.add(call.method);
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.textInput, null);
      });

      final terminal = Terminal(maxLines: 2000);
      final focusNode = FocusNode();
      final scrollController = ScrollController();
      addTearDown(focusNode.dispose);
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 480,
              child: TerminalView(
                terminal,
                focusNode: focusNode,
                scrollController: scrollController,
                autofocus: true,
                theme: _themeWith(),
              ),
            ),
          ),
        ),
      );

      // Open keyboard connection on focus.
      focusNode.requestFocus();
      await tester.pump();
      await tester.tap(find.byType(TerminalView));
      await tester.pump(const Duration(milliseconds: 300));
      imeMethods.clear();

      // Simulate rapid tmux/SSH burst writes between frames while focused.
      for (var i = 0; i < 40; i++) {
        terminal.write('burst line $i\r\n');
      }
      await tester.pump();

      final caretUpdates =
          imeMethods.where((m) => m == 'TextInput.setCaretRect').length;
      final sizeUpdates = imeMethods
          .where((m) => m == 'TextInput.setEditableSizeAndTransform')
          .length;
      expect(caretUpdates, lessThanOrEqualTo(1));
      expect(sizeUpdates, lessThanOrEqualTo(1));

      // Populate long non-tmux scrollback and scroll smoothly.
      for (var i = 0; i < 400; i++) {
        terminal.write('scrollback row $i\r\n');
      }
      await tester.pump();
      final maxExtent = scrollController.position.maxScrollExtent;
      expect(maxExtent, greaterThan(0));
      scrollController.jumpTo(maxExtent * 0.5);
      await tester.pump();
      expect(scrollController.offset, closeTo(maxExtent * 0.5, 1.0));
    });
  });

  group('TerminalKeywordDecorator fast path', () {
    test('produces exact spans for both ASCII and CJK lines', () {
      final terminal = Terminal(maxLines: 50);
      terminal.write('ERROR failed to connect 10.0.0.1\r\n');
      terminal.write('中文 ERROR 告警\r\n');

      final decorator = TerminalKeywordDecorator(
        enabled: true,
        rules: const [
          TerminalHighlightRule(
            id: 'err',
            name: 'ERR',
            pattern: 'ERROR',
            foregroundColorValue: 0xFFFF5555,
          ),
        ],
      );
      addTearDown(decorator.dispose);

      final asciiLine = terminal.buffer.lines[0];
      final asciiSpans = decorator.decorateLine(terminal.buffer, 0, asciiLine);
      expect(asciiSpans, isNotNull);
      expect(asciiSpans!.single.start, 0);
      expect(asciiSpans.single.end, 5);

      final cjkLine = terminal.buffer.lines[1];
      final cjkSpans = decorator.decorateLine(terminal.buffer, 1, cjkLine);
      expect(cjkSpans, isNotNull);
      expect(cjkSpans!.single.start, 5);
      expect(cjkSpans.single.end, 10);
    });
  });
}
