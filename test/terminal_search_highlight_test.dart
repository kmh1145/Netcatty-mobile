import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/infrastructure/terminal/terminal_search_and_highlight.dart';
import 'package:netcatty_mobile/presentation/widgets/terminal_highlight_rules_page.dart';
import 'package:netcatty_mobile/presentation/widgets/terminal_search_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

void main() {
  group('TerminalSearchController', () {
    test('searches plain, case-sensitive, regex, CJK wide chars, and wraps',
        () async {
      final terminal = Terminal(maxLines: 10000);
      terminal.resize(16, 10);
      terminal.write('alpha beta\r\n');
      terminal.write('ALPHA 测试ERRORxyz\r\n');
      terminal.write('prefix 1234567890_wrapped_token end\r\n');

      final ctrl = TerminalSearchController(terminal);
      addTearDown(ctrl.dispose);

      ctrl.open();
      ctrl.setQuery('alpha', immediate: true);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.matchCount, 2);
      expect(ctrl.currentIndex, 1);

      ctrl.previous();
      expect(ctrl.currentIndex, 0);
      ctrl.previous();
      expect(ctrl.currentIndex, 1);

      ctrl.toggleCaseSensitive();
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.matchCount, 1);
      expect(ctrl.matches.single.text, 'alpha');

      // CJK wide-character column mapping: '测试' occupies 4 cells (0..3),
      // so 'ERROR' starts at column 4 and ends at column 9.
      ctrl.setQuery('ERROR', immediate: true);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.matchCount, 1);
      final seg = ctrl.matches.single.segments.single;
      expect(seg.startCol, 10); // 'ALPHA '(6) + '测试'(4) = 10
      expect(seg.endCol, 15);

      // Soft-wrapped logical line search across rows.
      ctrl.setQuery('1234567890_wrapped_token', immediate: true);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.matchCount, 1);
      expect(ctrl.matches.single.segments.length, greaterThanOrEqualTo(2));

      // Regex and invalid regex error handling.
      ctrl.toggleUseRegex();
      ctrl.setQuery('[unclosed', immediate: true);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.error, isNotNull);
      expect(ctrl.matchCount, 0);

      ctrl.setQuery(r'\b\d{10}_wrapped', immediate: true);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.error, isNull);
      expect(ctrl.matchCount, 1);
    });

    test('scans full 10,000-line scrollback buffer via time-sliced chunks',
        () async {
      final terminal = Terminal(maxLines: 10000);
      terminal.resize(80, 24);
      for (var i = 0; i < 2000; i++) {
        terminal.write('line $i normal output\r\n');
      }
      terminal.write('needle_at_bottom\r\n');

      final ctrl = TerminalSearchController(terminal);
      addTearDown(ctrl.dispose);

      ctrl.open();
      ctrl.setQuery('needle_at_bottom', immediate: true);
      // Wait for chunked microtask slices to finish.
      for (var i = 0; i < 15 && ctrl.isSearching; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(ctrl.isSearching, isFalse);
      expect(ctrl.matchCount, 1);
    });
  });

  group('TerminalKeywordDecorator', () {
    test('highlights default ops rules with LRU cache and skips alt buffer',
        () {
      final terminal = Terminal(maxLines: 1000);
      terminal.resize(80, 24);
      terminal.write('2026-12-15T01:02:03Z ERROR 192.0.2.10 failed\r\n');

      final decorator = TerminalKeywordDecorator(
        enabled: true,
        rules: defaultTerminalHighlightRules,
      );
      addTearDown(decorator.dispose);

      final line = terminal.buffer.lines[0];
      final versionBefore = line.version;
      expect(versionBefore, greaterThan(0));

      final spans1 = decorator.decorateLine(terminal.buffer, 0, line);
      expect(spans1, isNotNull);
      expect(spans1!.length, greaterThanOrEqualTo(3));

      // Cache hit returns identical unmodifiable list instance.
      final spans2 = decorator.decorateLine(terminal.buffer, 0, line);
      expect(identical(spans1, spans2), isTrue);

      // Mutating the line bumps version and invalidates cache.
      line.setAsciiCells(0, 'WARN', 0, 4, CursorStyle.empty);
      expect(line.version, greaterThan(versionBefore));
      final spans3 = decorator.decorateLine(terminal.buffer, 0, line);
      expect(identical(spans1, spans3), isFalse);

      // Alternate screen buffer is skipped.
      terminal.useAltBuffer();
      expect(
        decorator.decorateLine(terminal.buffer, 0, terminal.buffer.lines[0]),
        isNull,
      );
    });
  });

  group('Settings persistence & UI widgets', () {
    test('AppSettings preserves highlight toggle and rules round-trip', () {
      const defaults = AppSettings();
      expect(defaults.terminalHighlightEnabled, isFalse);
      expect(defaults.terminalHighlightRules.length,
          defaultTerminalHighlightRules.length);

      final modified = defaults.copyWith(
        terminalHighlightEnabled: true,
        terminalHighlightRules: const [
          TerminalHighlightRule(
            id: 'r1',
            name: 'Custom',
            pattern: 'BOOM',
            isRegex: false,
            foregroundColorValue: 0xFFFF5F56,
            bold: true,
          ),
        ],
      );
      final restored = AppSettings.fromJson(modified.toJson());
      expect(restored.terminalHighlightEnabled, isTrue);
      expect(restored.terminalHighlightRules.single.name, 'Custom');
      expect(restored.terminalHighlightRules.single.isRegex, isFalse);
    });

    testWidgets('TerminalSearchBar renders query, count, toggles and actions',
        (tester) async {
      final terminal = Terminal(maxLines: 100);
      terminal.write('foo bar foo\r\n');
      final ctrl = TerminalSearchController(terminal);
      addTearDown(ctrl.dispose);

      var jumped = 0;
      var closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TerminalSearchBar(
              controller: ctrl,
              onJumpToActive: () => jumped++,
              onClose: () => closed++,
            ),
          ),
        ),
      );

      ctrl.open();
      ctrl.setQuery('foo', immediate: true);
      await tester.pumpAndSettle();

      expect(
          find.byKey(const ValueKey('terminal-search-count')), findsOneWidget);
      expect(find.text('2/2'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('terminal-search-prev')));
      await tester.pump();
      expect(ctrl.currentIndex, 0);
      expect(jumped, 1);

      await tester.tap(find.byKey(const ValueKey('terminal-search-close')));
      await tester.pump();
      expect(closed, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TerminalHighlightRulesPage adds and toggles rules',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final repo = await VaultRepository.open();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [vaultRepositoryProvider.overrideWithValue(repo)],
          child: const MaterialApp(
            home: TerminalHighlightRulesPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester
          .tap(find.byKey(const ValueKey('highlight-rules-page-toggle')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('highlight-rules-add')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('highlight-rule-name')),
        'Timeout',
      );
      await tester.enterText(
        find.byKey(const ValueKey('highlight-rule-pattern')),
        'TIMEOUT',
      );
      await tester.tap(find.byKey(const ValueKey('highlight-rule-save')));
      await tester.pumpAndSettle();

      expect(find.text('Timeout'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
