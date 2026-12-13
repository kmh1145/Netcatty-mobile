import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/terminal_autocomplete_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/command_history_store.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/command_spec_loader.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/completion_engine.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/prompt_detector.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/remote_path_completer.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/shell_tokenizer.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/snippet_completer.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/terminal_prompt_security.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/terminal_input_filter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

HostProfile _testHost({String id = 'host-1', String group = 'prod'}) =>
    HostProfile({
      'id': id,
      'label': 'prod-box',
      'hostname': '10.0.0.1',
      'username': 'ubuntu',
      'port': 22,
      'group': group,
      'os': 'linux',
    });

Future<bool> _nopVerify(HostProfile _, String __, String ___) async => true;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('shell tokenizer & escaping', () {
    test('preserves quotes, backslash escapes, and trailing space token', () {
      expect(tokenizeShellLike('git commit -m "hello world" '), [
        'git',
        'commit',
        '-m',
        '"hello world"',
        '',
      ]);
      expect(tokenizeShellLike(r'cat my\ file.txt'), [
        'cat',
        r'my\ file.txt',
      ]);
      expect(shellEscape('plain.txt'), 'plain.txt');
      expect(shellEscape('my file.txt'), "'my file.txt'");
      expect(rebuildCommand(['git', 'st'], 1, 'status'), 'git status');
    });
  });

  group('prompt detector & security', () {
    test('detects standard shell prompts and user input', () {
      final res = detectPromptFromLine('ubuntu@server:~/app\$ git st');
      expect(res.isAtPrompt, isTrue);
      expect(res.promptText, 'ubuntu@server:~/app\$ ');
      expect(res.userInput, 'git st');

      final rootRes = detectPromptFromLine('root@db:/var/log# tail -f ');
      expect(rootRes.isAtPrompt, isTrue);
      expect(rootRes.userInput, 'tail -f ');
    });

    test('detects themed and wrapped prompts', () {
      final term = Terminal(maxLines: 50);
      term.resize(20, 10);
      term.write('ubuntu@srv:~\$ git status --short');
      final detected = detectPrompt(term);
      expect(detected.isAtPrompt, isTrue);
      expect(detected.userInput, 'git status --short');

      final themed = detectPromptFromLine('\u279C  ~/proj ls');
      expect(themed.isAtPrompt, isTrue);
    });

    test('rejects REPLs, pagers, alternate buffer, and sensitive prompts', () {
      expect(detectPromptFromLine('>>> import os').isAtPrompt, isFalse);
      expect(detectPromptFromLine('mysql> SELECT 1').isAtPrompt, isFalse);
      expect(detectPromptFromLine('~').isAtPrompt, isFalse);
      expect(
        isSensitiveTerminalChallenge('[sudo] password for ubuntu: '),
        isTrue,
      );
      expect(
        isSensitiveTerminalChallenge('\u8bf7\u8f93\u5165\u5bc6\u7801\uff1a'),
        isTrue,
      );
      expect(
        detectPromptFromLine('[sudo] password for ubuntu: ').isAtPrompt,
        isFalse,
      );

      final altTerm = Terminal(maxLines: 50);
      altTerm.write('\x1b[?1049hubuntu@srv:~\$ ls');
      expect(detectPrompt(altTerm).isAtPrompt, isFalse);
    });

    test('rejects mid-line cursor when trailing text exists', () {
      final term = Terminal(maxLines: 50);
      term.write('ubuntu@srv:~\$ git status');
      term.write('\x1b[6D');
      expect(hasTextAfterCursor(term), isTrue);
    });

    test('echo-lag gate fails closed before echo arrives', () {
      final term = Terminal(maxLines: 50);
      term.write('ubuntu@srv:~\$ ');
      final unaligned = getAlignedPrompt(term, 'secret', true);
      expect(unaligned.allowExternalProviders, isFalse);
      expect(unaligned.alignedTyped, isNull);
    });

    test('live preview write uses POSIX Ctrl-U vs Windows backspaces', () {
      expect(
        computeLivePreviewWrite(
          currentLine: 'git st',
          candidate: 'git status',
          os: 'linux',
        ),
        'atus',
      );
      expect(
        computeLivePreviewWrite(
          currentLine: 'git st',
          candidate: 'docker ps',
          os: 'linux',
        ),
        '\x15docker ps',
      );
      expect(
        computeLivePreviewWrite(
          currentLine: 'git st',
          candidate: 'docker ps',
          os: 'windows',
        ),
        '${'\b' * 6}docker ps',
      );
    });

    test('snippet clear sequence deletes matched label suffix or full line',
        () {
      expect(
        computeSnippetAcceptClearSequence(
          line: 'echo dep',
          os: 'linux',
          promptText: 'user@h:~\$ ',
          snippetLabel: 'deploy',
        ),
        '\x7f' * 3,
      );
      expect(
        computeSnippetAcceptClearSequence(
          line: 'dep',
          os: 'linux',
          promptText: 'user@h:~\$ ',
          snippetLabel: 'deploy',
        ),
        '\x15',
      );
    });
  });

  group('CommandHistoryStore', () {
    test('records, ranks, isolates host vs global scope, and clears', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var now = 1700000000000;
      final store = CommandHistoryStore(
        preferences: prefs,
        nowMillis: () => now,
      );
      addTearDown(store.dispose);

      store.recordCommand('git status', hostId: 'h1');
      store.recordCommand('git status', hostId: 'h1');
      store.recordCommand('git stash', hostId: 'h1');
      store.recordCommand('git switch main', hostId: 'h2');

      final h1Only = store.queryHistory('git ', hostId: 'h1');
      expect(h1Only.map((e) => e.command), ['git status', 'git stash']);

      final global = store.queryHistory('git ', hostId: null);
      expect(
        global.map((e) => e.command),
        containsAll(['git status', 'git stash', 'git switch main']),
      );

      final fuzzy = store.fuzzyQueryHistory('gst', hostId: 'h1');
      expect(fuzzy.map((e) => e.command), contains('git status'));

      var clearedEvents = 0;
      final sub = store.onCleared.listen((_) => clearedEvents++);
      addTearDown(sub.cancel);
      await store.clearAll();
      await Future<void>.delayed(Duration.zero);
      expect(clearedEvents, 1);
      expect(store.queryHistory('git ', hostId: null), isEmpty);
    });
  });

  group('CommandSpecLoader & CompletionEngine', () {
    test('loads command_specs.json, filters OS, resolves subcommands & i18n',
        () async {
      final loader = CommandSpecLoader.instance;
      await loader.preload();

      final linuxBrew = await loader.loadSpec('brew', 'linux');
      final macBrew = await loader.loadSpec('brew', 'macos');
      expect(linuxBrew, isNull);
      expect(macBrew, isNotNull);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = CommandHistoryStore(preferences: prefs);
      addTearDown(store.dispose);
      final engine = CompletionEngine(historyStore: store, specLoader: loader);

      final gitSubs = await engine.getCompletions(
        'git ',
        os: 'linux',
        locale: 'zh-CN',
      );
      expect(
        gitSubs.any((s) =>
            s.displayText == 'status' &&
            s.source == SuggestionSource.subcommand &&
            (s.description?.isNotEmpty ?? false)),
        isTrue,
      );

      final commitOpts = await engine.getCompletions(
        'git commit --',
        os: 'linux',
        locale: 'en',
      );
      expect(
        commitOpts.any((s) =>
            s.displayText == '--amend' && s.source == SuggestionSource.option),
        isTrue,
      );
    });

    test('snippets outrank history and respect targeting', () {
      final snippets = [
        CommandSnippet({
          'id': 's1',
          'label': 'git deploy prod',
          'command': 'git push origin main',
          'targets': ['host-1'],
        }),
        CommandSnippet({
          'id': 's2',
          'label': 'git deploy staging',
          'command': 'git push origin staging',
          'targets': ['host-2'],
        }),
      ];

      final matched = getSnippetSuggestions(
        'git dep',
        snippets,
        hostId: 'host-1',
      );
      expect(matched.length, 1);
      expect(matched.first.text, 'git deploy prod');
      expect(matched.first.score, greaterThan(1500));
    });

    test('remote path completer handles soft budget & late merge', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = CommandHistoryStore(preferences: prefs);
      addTearDown(store.dispose);
      final completer = RemotePathCompleter();
      final engine = CompletionEngine(
        historyStore: store,
        specLoader: CommandSpecLoader.instance,
        pathCompleter: completer,
      );

      final parsedLs = parseLsDirectoryOutput(
        'src/\nREADME.md\nlink@\n',
        foldersOnly: false,
      );
      expect(parsedLs.map((e) => (e.name, e.type)), [
        ('src', DirEntryType.directory),
        ('README.md', DirEntryType.file),
        ('link', DirEntryType.symlink),
      ]);

      final lateCompleter = Completer<List<CompletionSuggestion>>();
      final immediate = await engine.getCompletions(
        'cd /var/',
        sessionId: 'sess-1',
        pathBudgetMs: 10,
        directoryLister: (
          dirPath, {
          required foldersOnly,
          filterPrefix,
          limit = 100,
        }) async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return const [
            DirEntry(name: 'log', type: DirEntryType.directory),
            DirEntry(name: 'www', type: DirEntryType.directory),
          ];
        },
        onLatePathSuggestions: (late) {
          if (!lateCompleter.isCompleted) lateCompleter.complete(late);
        },
      );
      expect(immediate, isEmpty);
      final lateResults = await lateCompleter.future;
      expect(lateResults.map((s) => s.text), ['cd /var/log/', 'cd /var/www/']);
    });
  });

  group('TerminalAutocompleteController state machine', () {
    test(
        'popup navigation, live preview, Escape revert, Tab pass-through, and Ghost accept',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var now = 1700000000000;
      final store = CommandHistoryStore(
        preferences: prefs,
        nowMillis: () => now,
      );
      addTearDown(store.dispose);
      store.recordCommand('git stash', hostId: 'host-1');
      now += 1000;
      store.recordCommand('git status', hostId: 'host-1');

      final sent = <String>[];
      final term = Terminal(maxLines: 100);
      final input = TerminalInputController();
      final sink = bindTerminalOutput(input, sent.add);
      term.onOutput = sink.write;
      term.write('ubuntu@srv:~\$ ');

      final session = ActiveTerminalSession(
        id: 's1',
        host: _testHost(),
        terminal: term,
        verifyHostKey: _nopVerify,
        keyboardInteractive: null,
        input: input,
        outputSink: sink,
      );

      final controller = TerminalAutocompleteController(
        session: session,
        historyStore: store,
        settings: const AutocompleteSettingsData(
          enabled: true,
          showPopupMenu: true,
          showGhostText: false,
          debounceMs: 5,
        ),
      );
      addTearDown(controller.dispose);

      // Type "gi"
      for (final ch in ['g', 'i']) {
        term.write(ch);
        term.textInput(ch);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.state.popupVisible, isTrue);
      expect(controller.state.selectedIndex, -1);
      expect(
        controller.state.suggestions.first.text,
        'git status',
      );

      // Arrow down selects first item and writes live preview tail
      sent.clear();
      expect(
          controller.handleKeyAction(AutocompleteKeyAction.arrowDown), isTrue);
      expect(controller.state.selectedIndex, 0);
      expect(sent.join(), 't status');

      // Escape reverts live preview and dismisses popup
      sent.clear();
      expect(controller.handleKeyAction(AutocompleteKeyAction.escape), isTrue);
      expect(controller.state.popupVisible, isFalse);
      expect(sent.join(), '\x15gi');

      // Re-open and verify Tab dismisses and returns false (pass through)
      for (final ch in ['t', ' ']) {
        term.write(ch);
        term.textInput(ch);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.state.popupVisible, isTrue);
      expect(controller.handleKeyAction(AutocompleteKeyAction.tab), isFalse);
      expect(controller.state.popupVisible, isFalse);

      // Switch to Ghost Text mode
      controller.updateSettings(const AutocompleteSettingsData(
        enabled: true,
        showPopupMenu: false,
        showGhostText: true,
        debounceMs: 5,
      ));
      term.textInput('\x03');
      term.write('\r\nubuntu@srv:~\$ gi');
      controller.handleUserInput('g');
      controller.handleUserInput('i');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.state.hasGhostText, isTrue);
      expect(controller.state.ghostText, 't status');

      // Ctrl+Right accepts next word ("t")
      sent.clear();
      expect(
        controller.handleKeyAction(AutocompleteKeyAction.ctrlOrAltArrowRight),
        isTrue,
      );
      expect(sent.join(), 't');
      expect(controller.state.ghostText, ' status');

      // Right arrow accepts remaining ghost text
      sent.clear();
      expect(
        controller.handleKeyAction(AutocompleteKeyAction.arrowRight),
        isTrue,
      );
      expect(sent.join(), ' status');
      expect(controller.state.hasGhostText, isFalse);
    });
  });
}
