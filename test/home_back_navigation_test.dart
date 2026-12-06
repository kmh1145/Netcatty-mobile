import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/home_navigation.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/settings_screen.dart';
import 'package:netcatty_mobile/presentation/screens/terminal_screen.dart';
import 'package:netcatty_mobile/presentation/widgets/apple_controls.dart';
import 'package:netcatty_mobile/presentation/widgets/home_back_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('homeBackAction', () {
    test('a page the tab shows in its own Navigator is closed first', () {
      for (final tab in [0, 1, 2, 3, 4]) {
        expect(
          homeBackAction(
            tabIndex: tab,
            nestedPageOpen: true,
            hideNavigation: tab == terminalTabIndex,
            hasOpenSessions: false,
          ),
          HomeBackAction.nestedPage,
        );
      }
    });

    test('leaving fullscreen wins over tab navigation', () {
      expect(
        homeBackAction(
          tabIndex: terminalTabIndex,
          nestedPageOpen: false,
          hideNavigation: true,
          hasOpenSessions: false,
        ),
        HomeBackAction.immersive,
      );
    });

    test('other tabs return to the previous tab', () {
      for (final tab in [1, 2, 3, 4]) {
        expect(
          homeBackAction(
            tabIndex: tab,
            nestedPageOpen: false,
            hideNavigation: false,
            hasOpenSessions: true,
          ),
          HomeBackAction.previousTab,
        );
      }
    });

    test('the Vault tab leaves the app, or moves it back with sessions', () {
      expect(
        homeBackAction(
          tabIndex: homeTabIndex,
          nestedPageOpen: false,
          hideNavigation: false,
          hasOpenSessions: true,
        ),
        HomeBackAction.background,
      );
      expect(
        homeBackAction(
          tabIndex: homeTabIndex,
          nestedPageOpen: false,
          hideNavigation: false,
          hasOpenSessions: false,
        ),
        HomeBackAction.exit,
      );
    });
  });

  group('TabHistory', () {
    ProviderContainer createContainer() => ProviderContainer();

    // What HomeBackScope does when the tab changes.
    void select(ProviderContainer container, int tab) {
      final previous = container.read(homeTabProvider);
      container.read(homeTabProvider.notifier).state = tab;
      container.read(tabHistoryProvider.notifier).record(previous, tab);
    }

    test('returns the tabs the user left, most recent first', () {
      final container = createContainer();
      addTearDown(container.dispose);
      select(container, 1);
      select(container, 2);
      expect(container.read(tabHistoryProvider), [homeTabIndex, 1]);

      final history = container.read(tabHistoryProvider.notifier);
      expect(history.pop(2), 1);
      expect(container.read(tabHistoryProvider), [homeTabIndex]);
      expect(history.pop(1), homeTabIndex);
      expect(container.read(tabHistoryProvider), isEmpty);
      expect(history.pop(homeTabIndex), homeTabIndex);
    });

    test('choosing the Vault tab starts a new history', () {
      final container = createContainer();
      addTearDown(container.dispose);
      select(container, 1);
      select(container, 2);
      select(container, homeTabIndex);
      expect(container.read(tabHistoryProvider), isEmpty);
    });

    test('ignores the tab change made by pop itself', () {
      final container = createContainer();
      addTearDown(container.dispose);
      select(container, 1);
      final history = container.read(tabHistoryProvider.notifier);

      select(container, history.pop(1));
      expect(container.read(homeTabProvider), homeTabIndex);
      expect(container.read(tabHistoryProvider), isEmpty);

      select(container, 2);
      expect(container.read(tabHistoryProvider), [homeTabIndex]);
    });

    test('stays bounded', () {
      final container = createContainer();
      addTearDown(container.dispose);
      for (var round = 0; round < 20; round++) {
        select(container, 1);
        select(container, 2);
      }
      expect(container.read(tabHistoryProvider).length, 12);
      expect(container.read(tabHistoryProvider).last, 1);
    });
  });

  group('HomeBackScope', () {
    const connectionChannel = MethodChannel('app.netcatty.mobile/connection');

    Future<ProviderContainer> pumpScope(
      WidgetTester tester, {
      required bool hasOpenSessions,
      required List<MethodCall> appExitCalls,
      required List<MethodCall> connectionCalls,
      Widget child = const Scaffold(body: Text('home')),
      VaultRepository? repository,
    }) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'SystemNavigator.pop') appExitCalls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(connectionChannel, (call) async {
        connectionCalls.add(call);
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        messenger.setMockMethodCallHandler(connectionChannel, null);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hasOpenSessionsProvider.overrideWithValue(hasOpenSessions),
            if (repository != null)
              vaultRepositoryProvider.overrideWithValue(repository),
          ],
          child: MaterialApp(home: HomeBackScope(child: child)),
        ),
      );
      return ProviderScope.containerOf(
        tester.element(find.byType(HomeBackScope)),
      );
    }

    void selectTab(ProviderContainer container, int tab) {
      container.read(homeTabProvider.notifier).state = tab;
    }

    // What Android sends for the Back button and the back gesture.
    Future<void> pressBack(WidgetTester tester) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.navigation.name,
        const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
        (_) {},
      );
      await tester.pump();
    }

    testWidgets('Back on another tab returns to the previous one', (
      tester,
    ) async {
      final appExitCalls = <MethodCall>[];
      final connectionCalls = <MethodCall>[];
      final container = await pumpScope(
        tester,
        hasOpenSessions: false,
        appExitCalls: appExitCalls,
        connectionCalls: connectionCalls,
      );
      selectTab(container, 1);
      selectTab(container, 2);
      await tester.pump();

      await pressBack(tester);
      expect(container.read(homeTabProvider), 1);

      await pressBack(tester);
      expect(container.read(homeTabProvider), homeTabIndex);
      expect(appExitCalls, isEmpty);
      expect(connectionCalls, isEmpty);
    });

    testWidgets('Back on the Vault tab without sessions leaves the app', (
      tester,
    ) async {
      final appExitCalls = <MethodCall>[];
      final connectionCalls = <MethodCall>[];
      final container = await pumpScope(
        tester,
        hasOpenSessions: false,
        appExitCalls: appExitCalls,
        connectionCalls: connectionCalls,
      );
      // Coming back to the Vault tab does not make Back return to the
      // Terminal tab: the Vault tab is where the app is left.
      selectTab(container, 1);
      selectTab(container, homeTabIndex);
      await tester.pump();

      await pressBack(tester);
      expect(appExitCalls.map((call) => call.method), ['SystemNavigator.pop']);
      expect(connectionCalls, isEmpty);
    });

    testWidgets('Back on the Vault tab with sessions moves the app back', (
      tester,
    ) async {
      final appExitCalls = <MethodCall>[];
      final connectionCalls = <MethodCall>[];
      await pumpScope(
        tester,
        hasOpenSessions: true,
        appExitCalls: appExitCalls,
        connectionCalls: connectionCalls,
      );

      await pressBack(tester);
      expect(appExitCalls, isEmpty);
      expect(connectionCalls.map((call) => call.method), ['moveToBackground']);
    });

    testWidgets('Back leaves terminal fullscreen first', (tester) async {
      final appExitCalls = <MethodCall>[];
      final connectionCalls = <MethodCall>[];
      final container = await pumpScope(
        tester,
        hasOpenSessions: false,
        appExitCalls: appExitCalls,
        connectionCalls: connectionCalls,
      );
      selectTab(container, terminalTabIndex);
      container.read(terminalFullscreenProvider.notifier).state = true;
      await tester.pump();

      await pressBack(tester);
      expect(container.read(terminalFullscreenProvider), isFalse);
      expect(container.read(homeTabProvider), terminalTabIndex);
      expect(appExitCalls, isEmpty);
      expect(connectionCalls, isEmpty);
    });

    testWidgets('Back on a Settings section returns to the Settings page', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      final appExitCalls = <MethodCall>[];
      final connectionCalls = <MethodCall>[];
      final container = await pumpScope(
        tester,
        hasOpenSessions: false,
        appExitCalls: appExitCalls,
        connectionCalls: connectionCalls,
        child: const SettingsScreen(),
        repository: repository,
      );
      // Another tab was shown before, so Back has a tab to return to.
      selectTab(container, 1);
      selectTab(container, settingsTabIndex);
      // The page animates while the update check is pending, so settle the
      // page transitions by time instead of pumpAndSettle.
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('settings-appearance')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(AppleSegmentedControl<String>), findsOneWidget);

      await pressBack(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(AppleSegmentedControl<String>), findsNothing);
      expect(container.read(homeTabProvider), settingsTabIndex);

      // With the section closed, Back leaves the tab as on any other one.
      await pressBack(tester);
      expect(container.read(homeTabProvider), 1);
      expect(appExitCalls, isEmpty);
      expect(connectionCalls, isEmpty);
    });
  });
}
