import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/app_update_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/command_history_store.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/completion_engine.dart';
import 'package:netcatty_mobile/infrastructure/autocomplete/remote_path_completer.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/infrastructure/update_check_service.dart';
import 'package:netcatty_mobile/presentation/screens/settings_screen.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
import 'package:netcatty_mobile/presentation/widgets/terminal_autocomplete_popup.dart';
import 'package:netcatty_mobile/presentation/widgets/terminal_ghost_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const packageInfoChannel =
      MethodChannel('dev.fluttercommunity.plus/package_info');

  void installMocks() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(packageInfoChannel, (call) async {
      if (call.method == 'getAll') {
        return <String, dynamic>{
          'appName': 'Netcatty',
          'packageName': 'app.netcatty.mobile',
          'version': '1.6.3',
          'buildNumber': '34',
        };
      }
      return null;
    });
  }

  void clearMocks() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(packageInfoChannel, null);
  }

  test(
      'AppSettings autocomplete defaults, JSON round-trip & mutual exclusivity',
      () {
    const defaults = AppSettings();
    expect(defaults.terminalAutocompleteEnabled, isFalse);
    expect(defaults.terminalAutocompleteGhostText, isFalse);
    expect(defaults.terminalAutocompletePopupMenu, isTrue);
    expect(defaults.terminalAutocompleteHistoryScope, 'host');
    expect(defaults.terminalAutocompleteShowSnippets, isTrue);

    final bothTrue = AppSettings.fromJson(const {
      'terminalAutocompleteEnabled': true,
      'terminalAutocompleteGhostText': true,
      'terminalAutocompletePopupMenu': true,
      'terminalAutocompleteHistoryScope': 'global',
      'terminalAutocompleteShowSnippets': false,
    });
    expect(bothTrue.terminalAutocompleteEnabled, isTrue);
    expect(bothTrue.terminalAutocompletePopupMenu, isTrue);
    expect(bothTrue.terminalAutocompleteGhostText, isFalse);
    expect(bothTrue.terminalAutocompleteHistoryScope, 'global');
    expect(bothTrue.terminalAutocompleteShowSnippets, isFalse);

    final ghostOnly = AppSettings.fromJson(const {
      'terminalAutocompleteEnabled': true,
      'terminalAutocompleteGhostText': true,
      'terminalAutocompletePopupMenu': false,
    });
    expect(ghostOnly.terminalAutocompleteGhostText, isTrue);
    expect(ghostOnly.terminalAutocompletePopupMenu, isFalse);
    expect(ghostOnly.toJson()['terminalAutocompleteGhostText'], isTrue);
  });

  testWidgets(
      'Settings terminal section exposes autocomplete controls with mutual exclusivity and clear history',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installMocks();
    addTearDown(clearMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final updateService = UpdateCheckService(
      client: MockClient(
        (_) async => http.Response(jsonEncode({'tag_name': 'v1.6.3'}), 200),
      ),
    );
    final historyStore =
        CommandHistoryStore(preferences: repository.preferences);
    historyStore.recordCommand('docker ps', hostId: 'h1');
    await historyStore.flush();

    final container = ProviderContainer(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        commandHistoryStoreProvider.overrideWithValue(historyStore),
        updateCheckServiceProvider.overrideWithValue(updateService),
        currentAppVersionProvider.overrideWith((_) async => '1.6.3'),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: PrismAppScope(
          liquidGlassMode: 'none',
          child: MaterialApp(
            theme:
                NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId),
            home: const SettingsScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-terminal')));
    await tester.pumpAndSettle();

    final masterSwitch =
        find.byKey(const ValueKey('terminal-autocomplete-enabled'));
    await tester.scrollUntilVisible(masterSwitch, 250);
    await tester.pumpAndSettle();

    // Master toggle starts off; enabling it turns autocomplete on.
    await tester.tap(masterSwitch);
    await tester.pumpAndSettle();
    var saved = await repository.loadSettings();
    expect(saved.terminalAutocompleteEnabled, isTrue);
    expect(saved.terminalAutocompletePopupMenu, isTrue);
    expect(saved.terminalAutocompleteGhostText, isFalse);

    // Enabling Ghost Text turns Popup Menu off (mutually exclusive).
    final ghostToggle =
        find.byKey(const ValueKey('terminal-autocomplete-ghost-text'));
    await tester.scrollUntilVisible(ghostToggle, 200);
    await tester.tap(ghostToggle);
    await tester.pumpAndSettle();
    saved = await repository.loadSettings();
    expect(saved.terminalAutocompleteGhostText, isTrue);
    expect(saved.terminalAutocompletePopupMenu, isFalse);

    // History scope toggle (global)
    final scopeSegment =
        find.byKey(const ValueKey('terminal-autocomplete-history-scope'));
    await tester.scrollUntilVisible(scopeSegment, 200);
    await tester.tap(find.text('全部主机'));
    await tester.pumpAndSettle();
    saved = await repository.loadSettings();
    expect(saved.terminalAutocompleteHistoryScope, 'global');

    // Clear autocomplete history
    final clearTile =
        find.byKey(const ValueKey('terminal-autocomplete-clear-history'));
    await tester.scrollUntilVisible(clearTile, 200);
    await tester.tap(clearTile);
    await tester.pumpAndSettle();
    expect(find.text('清空命令补全历史？'), findsOneWidget);
    await tester.tap(find.text('全部清空'));
    await tester.pumpAndSettle();
    expect(historyStore.queryHistory('docker'), isEmpty);
  });

  testWidgets(
      'TerminalAutocompletePopup renders desktop badges, detail panel, upward flip, and tap selection',
      (tester) async {
    CompletionSuggestion? selected;
    final suggestions = [
      const CompletionSuggestion(
        text: 'git status',
        displayText: 'git status',
        source: SuggestionSource.history,
        score: 1003,
        frequency: 3,
      ),
      const CompletionSuggestion(
        text: 'git commit',
        displayText: 'commit',
        description: 'Record changes to the repository',
        source: SuggestionSource.subcommand,
        score: 800,
      ),
      const CompletionSuggestion(
        text: 'cd src/',
        displayText: 'src/',
        source: SuggestionSource.path,
        score: 750,
        fileType: DirEntryType.directory,
      ),
      CompletionSuggestion(
        text: 'Deploy prod',
        displayText: 'Deploy prod',
        description: 'docker compose pull && docker compose up -d',
        source: SuggestionSource.snippet,
        score: 2100,
        snippet: CommandSnippet({
          'id': 's1',
          'label': 'Deploy prod',
          'command': 'docker compose pull && docker compose up -d',
        }),
      ),
    ];

    // Wide layout near bottom (triggers upward flip + side-by-side detail panel)
    await tester.pumpWidget(
      MaterialApp(
        theme: NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: Stack(
              children: [
                TerminalAutocompletePopup(
                  suggestions: suggestions,
                  selectedIndex: 1,
                  anchorRect: const Rect.fromLTWH(24, 650, 10, 18),
                  containerSize: const Size(900, 700),
                  onSelect: (s) => selected = s,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('h'), findsOneWidget);
    expect(find.text('s'), findsOneWidget);
    expect(find.text('{}'), findsOneWidget);
    expect(find.text('×3'), findsOneWidget);
    expect(find.text('⏎'), findsOneWidget);
    expect(find.byKey(const ValueKey('autocomplete-detail-panel')),
        findsOneWidget);
    expect(find.text('Subcommand'), findsOneWidget);

    // Upward placement: popup top is above cursor top (650)
    final popupBox = tester.renderObject<RenderBox>(
      find.byKey(const ValueKey('autocomplete-popup-list')),
    );
    final popupTop = popupBox.localToGlobal(Offset.zero).dy;
    expect(popupTop, lessThan(650));

    // Tap first row
    await tester.tap(find.text('git status'));
    await tester.pump();
    expect(selected?.text, 'git status');

    // Narrow mobile layout (360x640) does not overflow
    await tester.pumpWidget(
      MaterialApp(
        theme: NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId),
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 640,
            child: Stack(
              children: [
                TerminalAutocompletePopup(
                  suggestions: suggestions,
                  selectedIndex: 3,
                  anchorRect: const Rect.fromLTWH(16, 120, 10, 18),
                  containerSize: const Size(360, 640),
                  onSelect: (s) => selected = s,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Snippet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TerminalGhostText renders dimmed text and triggers onAccept',
      (tester) async {
    var accepted = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId),
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 300,
            child: Stack(
              children: [
                TerminalGhostText(
                  ghostText: ' status --short',
                  cursorAnchor: const Offset(48, 40),
                  containerSize: const Size(360, 300),
                  fontSize: 14,
                  onAccept: () => accepted = true,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.text(' status --short'), findsOneWidget);
    await tester.tap(find.text(' status --short'));
    expect(accepted, isTrue);
  });
}
