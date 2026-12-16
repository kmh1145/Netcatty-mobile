import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/app_update_controller.dart';
import 'package:netcatty_mobile/application/home_navigation.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/infrastructure/update_check_service.dart';
import 'package:netcatty_mobile/presentation/home_shell.dart';
import 'package:netcatty_mobile/presentation/screens/settings_screen.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/home_back_scope.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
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
          'version': '1.6.0',
          'buildNumber': '31',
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

  UpdateCheckService createMockUpdateService() => UpdateCheckService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'tag_name': 'v1.6.0',
              'html_url':
                  'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.0',
            }),
            200,
          ),
        ),
      );

  Future<ProviderContainer> pumpSettingsHost(
    WidgetTester tester, {
    required VaultRepository repository,
    required UpdateCheckService updateService,
    required Widget child,
    TargetPlatform platform = TargetPlatform.android,
    bool transparentScaffold = false,
  }) async {
    var theme = NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId)
        .copyWith(platform: platform);
    if (transparentScaffold) {
      theme = theme.copyWith(
        scaffoldBackgroundColor: Colors.transparent,
        appBarTheme: theme.appBarTheme.copyWith(
          backgroundColor: Colors.transparent,
        ),
      );
    }
    final container = ProviderContainer(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        updateCheckServiceProvider.overrideWithValue(updateService),
        currentAppVersionProvider.overrideWith((_) async => '1.6.0'),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: PrismAppScope(
          liquidGlassMode: 'none',
          child: MaterialApp(
            theme: theme,
            home: child,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets(
      'Settings subpage pops within 260ms on Android and ignores left-edge swipe gesture',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installMocks();
    addTearDown(clearMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final updateService = createMockUpdateService();
    addTearDown(updateService.close);

    await pumpSettingsHost(
      tester,
      repository: repository,
      updateService: updateService,
      platform: TargetPlatform.android,
      child: const SettingsScreen(),
    );

    await tester.tap(find.byKey(const ValueKey('settings-appearance')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('custom-background-switch')),
      findsOneWidget,
    );

    // Dragging from the left edge on Android must not hijack or pop the route.
    await tester.dragFrom(const Offset(8, 300), const Offset(180, 0));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('custom-background-switch')),
      findsOneWidget,
    );

    // Popping via the app bar back button finishes within the 220ms reverse duration.
    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      find.byKey(const ValueKey('custom-background-switch')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('settings-appearance')), findsOneWidget);
  });

  testWidgets(
      'Rapid tap on another section during pop exit does not overlap or stack pages',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installMocks();
    addTearDown(clearMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final updateService = createMockUpdateService();
    addTearDown(updateService.close);

    await pumpSettingsHost(
      tester,
      repository: repository,
      updateService: updateService,
      child: const SettingsScreen(),
    );

    await tester.tap(find.byKey(const ValueKey('settings-appearance')));
    await tester.pumpAndSettle();

    nestedNavigators[settingsTabIndex]!.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    // Index page ignores taps while the exiting subpage is still animating out.
    await tester.tap(
      find.byKey(const ValueKey('settings-terminal')),
      warnIfMissed: false,
    );
    await tester.pump(const Duration(milliseconds: 240));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('custom-background-switch')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('terminal-split-direction')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('settings-terminal')), findsOneWidget);

    // Once the pop finishes, opening another section works normally.
    await tester.tap(find.byKey(const ValueKey('settings-terminal')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('terminal-split-direction')),
      200,
    );
    expect(
      find.byKey(const ValueKey('terminal-split-direction')),
      findsOneWidget,
    );
  });

  testWidgets(
      'Transparent scaffold uses mutually exclusive cross-fade without overlapping text',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installMocks();
    addTearDown(clearMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final updateService = createMockUpdateService();
    addTearDown(updateService.close);

    await pumpSettingsHost(
      tester,
      repository: repository,
      updateService: updateService,
      transparentScaffold: true,
      child: const SettingsScreen(),
    );

    double effectiveOpacity(Finder contentFinder) {
      final ancestors = tester.widgetList<FadeTransition>(
        find.ancestor(
          of: contentFinder,
          matching: find.byType(FadeTransition),
        ),
      );
      expect(ancestors, isNotEmpty);
      return ancestors.fold<double>(
        1.0,
        (product, widget) => product * widget.opacity.value,
      );
    }

    final indexRow = find.byKey(const ValueKey('settings-appearance'));
    final subpageControl =
        find.byKey(const ValueKey('custom-background-switch'));

    await tester.tap(indexRow);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 65));
    // Early push (t = 0.25): index fades out while subpage stays invisible.
    expect(effectiveOpacity(indexRow), greaterThan(0.0));
    expect(effectiveOpacity(subpageControl), 0.0);

    await tester.pump(const Duration(milliseconds: 65));
    // Midpoint (t = 0.50): neither page is visible, avoiding double-text overlap.
    expect(effectiveOpacity(indexRow), 0.0);
    expect(effectiveOpacity(subpageControl), 0.0);

    await tester.pump(const Duration(milliseconds: 65));
    // Late push (t = 0.75): index stays hidden while subpage fades in.
    expect(effectiveOpacity(indexRow), 0.0);
    expect(effectiveOpacity(subpageControl), greaterThan(0.0));

    await tester.pumpAndSettle();
    expect(subpageControl, findsOneWidget);

    nestedNavigators[settingsTabIndex]!.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 55));
    // Early pop (t = 0.75): subpage fades out while index stays hidden.
    expect(effectiveOpacity(indexRow), 0.0);
    expect(effectiveOpacity(subpageControl), greaterThan(0.0));

    await tester.pump(const Duration(milliseconds: 55));
    // Midpoint pop (t = 0.50): neither page is visible.
    expect(effectiveOpacity(indexRow), 0.0);
    expect(effectiveOpacity(subpageControl), 0.0);

    await tester.pump(const Duration(milliseconds: 55));
    // Late pop (t = 0.25): subpage stays hidden while index fades back in.
    expect(effectiveOpacity(indexRow), greaterThan(0.0));
    expect(effectiveOpacity(subpageControl), 0.0);

    await tester.pumpAndSettle();
    expect(subpageControl, findsNothing);
    expect(indexRow, findsOneWidget);
  });

  testWidgets(
      'Switching away from Settings tab mid-pop finalizes exiting subpage cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installMocks();
    addTearDown(clearMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final updateService = createMockUpdateService();
    addTearDown(updateService.close);

    final container = await pumpSettingsHost(
      tester,
      repository: repository,
      updateService: updateService,
      child: const HomeShell(),
    );

    container.read(homeTabProvider.notifier).state = settingsTabIndex;
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-appearance')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('custom-background-switch')),
      findsOneWidget,
    );

    // Pop the section, switch tabs mid-pop, and come back to Settings.
    nestedNavigators[settingsTabIndex]!.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    container.read(homeTabProvider.notifier).state = 0;
    await tester.pump(const Duration(milliseconds: 100));
    container.read(homeTabProvider.notifier).state = settingsTabIndex;
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('custom-background-switch')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('settings-appearance')), findsOneWidget);
  });

  testWidgets(
      'Terminal Highlight Rules subpage pushes and pops cleanly under Settings without dropping previous section',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installMocks();
    addTearDown(clearMocks);
    for (final transparent in [false, true]) {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      final updateService = createMockUpdateService();
      addTearDown(updateService.close);

      await pumpSettingsHost(
        tester,
        repository: repository,
        updateService: updateService,
        platform: TargetPlatform.android,
        transparentScaffold: transparent,
        child: SettingsScreen(key: ValueKey('settings-host-$transparent')),
      );

      await tester.tap(find.byKey(const ValueKey('settings-terminal')));
      await tester.pumpAndSettle();
      final rulesTile = find.byKey(const ValueKey('terminal-highlight-rules'));
      await tester.scrollUntilVisible(rulesTile, 250);
      await tester.pumpAndSettle();

      await tester.tap(rulesTile);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('highlight-rules-page-toggle')),
        findsOneWidget,
      );

      // Pop back from Highlight Rules -> must return smoothly to Terminal section.
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      // Mid-pop: Terminal section widget stays mounted in the tree.
      expect(
        find.byKey(const ValueKey('terminal-highlight-rules')),
        findsOneWidget,
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('highlight-rules-page-toggle')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('terminal-highlight-rules')),
        findsOneWidget,
      );
    }
  });
}
