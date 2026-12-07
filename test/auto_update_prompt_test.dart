import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/app_update_controller.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/infrastructure/update_check_service.dart';
import 'package:netcatty_mobile/presentation/home_shell.dart';
import 'package:netcatty_mobile/presentation/screens/settings_screen.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/apple_controls.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingLauncher {
  final launched = <Uri>[];

  Future<bool> call(Uri uri) async {
    launched.add(uri);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const packageInfoChannel =
      MethodChannel('dev.fluttercommunity.plus/package_info');

  void installPlatformMocks() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(packageInfoChannel, (call) async {
      if (call.method == 'getAll') {
        return <String, dynamic>{
          'appName': 'Netcatty',
          'packageName': 'app.netcatty.mobile',
          'version': '1.6.0',
          'buildNumber': '30',
        };
      }
      return null;
    });
  }

  void clearPlatformMocks() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(packageInfoChannel, null);
  }

  test('local update fields serialize cleanly and never pollute vault sync',
      () {
    const defaults = AppSettings();
    expect(defaults.autoCheckUpdates, isTrue);
    expect(defaults.includeBetaUpdates, isFalse);
    expect(defaults.skippedUpdateVersion, '');

    final parsed = AppSettings.fromJson(const {});
    expect(parsed.autoCheckUpdates, isTrue);
    expect(parsed.includeBetaUpdates, isFalse);
    expect(parsed.skippedUpdateVersion, '');

    final updated = defaults.copyWith(
      autoCheckUpdates: false,
      includeBetaUpdates: true,
      skippedUpdateVersion: '1.6.1',
    );
    final roundTripped = AppSettings.fromJson(updated.toJson());
    expect(roundTripped.autoCheckUpdates, isFalse);
    expect(roundTripped.includeBetaUpdates, isTrue);
    expect(roundTripped.skippedUpdateVersion, '1.6.1');

    final vaultJson = VaultData.empty().toJson();
    expect(vaultJson.containsKey('autoCheckUpdates'), isFalse);
    expect(vaultJson.containsKey('includeBetaUpdates'), isFalse);
    expect(vaultJson.containsKey('skippedUpdateVersion'), isFalse);
  });

  testWidgets(
      'SettingsScreen places automatic update switch below update tile and persists it locally',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installPlatformMocks();
    addTearDown(clearPlatformMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();

    var checkCount = 0;
    final requestedUrls = <Uri>[];
    final service = UpdateCheckService(
      client: MockClient((request) async {
        checkCount++;
        requestedUrls.add(request.url);
        if (request.url == UpdateCheckService.releasesListApi) {
          return http.Response(
            jsonEncode([
              {
                'tag_name': 'v1.6.0-beta.2',
                'html_url':
                    'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.0-beta.2',
                'prerelease': true,
              },
              {
                'tag_name': 'v1.5.0',
                'html_url':
                    'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.5.0',
                'prerelease': false,
              },
            ]),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.6.0',
            'html_url':
                'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.0',
          }),
          200,
        );
      }),
    );
    addTearDown(service.close);

    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
          updateCheckServiceProvider.overrideWithValue(service),
          currentAppVersionProvider.overrideWith((_) async => '1.6.0'),
        ],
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

    expect(checkCount, 1);
    expect(requestedUrls.last, UpdateCheckService.latestReleaseApi);

    final switchFinder =
        find.byKey(const ValueKey('settings-auto-check-updates'));
    final betaSwitchFinder =
        find.byKey(const ValueKey('settings-include-beta-updates'));
    await tester.scrollUntilVisible(betaSwitchFinder, 240);
    await tester.pumpAndSettle();

    final updateTile = find.text('已是最新版本');
    expect(updateTile, findsOneWidget);
    expect(switchFinder, findsOneWidget);
    expect(betaSwitchFinder, findsOneWidget);
    expect(
      tester.getCenter(switchFinder).dy,
      greaterThan(tester.getCenter(updateTile).dy),
    );
    expect(
      tester.getCenter(betaSwitchFinder).dy,
      greaterThan(tester.getCenter(switchFinder).dy),
    );

    await tester.tap(betaSwitchFinder);
    await tester.pumpAndSettle();
    expect((await repository.loadSettings()).includeBetaUpdates, isTrue);
    expect(checkCount, 2);
    expect(requestedUrls.last, UpdateCheckService.releasesListApi);

    await tester.tap(betaSwitchFinder);
    await tester.pumpAndSettle();
    expect((await repository.loadSettings()).includeBetaUpdates, isFalse);
    expect(checkCount, 3);
    expect(requestedUrls.last, UpdateCheckService.latestReleaseApi);

    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect((await repository.loadSettings()).autoCheckUpdates, isFalse);

    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
          updateCheckServiceProvider.overrideWithValue(service),
          currentAppVersionProvider.overrideWith((_) async => '1.6.0'),
        ],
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

    expect(checkCount, 3);
    final manualTile =
        find.byKey(const ValueKey('settings-manual-update-check'));
    await tester.scrollUntilVisible(manualTile, 240);
    await tester.pumpAndSettle();
    await tester.tap(manualTile);
    await tester.pumpAndSettle();
    expect(checkCount, 4);
  });

  Future<void> pumpColdLaunchHomeShell(
    WidgetTester tester, {
    required VaultRepository repository,
    required UpdateCheckService service,
    required _RecordingLauncher launcher,
    String currentVersion = '1.6.0',
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
          updateCheckServiceProvider.overrideWithValue(service),
          currentAppVersionProvider.overrideWith((_) async => currentVersion),
          updateReleaseLauncherProvider.overrideWithValue(launcher.call),
        ],
        child: PrismAppScope(
          liquidGlassMode: 'none',
          child: MaterialApp(
            theme:
                NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId),
            home: const HomeShell(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
      'HomeShell launch prompt supports Skip this version, Remind me later, and Update actions',
      (tester) async {
    tester.view.physicalSize = const Size(420, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installPlatformMocks();
    addTearDown(clearPlatformMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();

    var latestTag = 'v1.6.1';
    var requestCount = 0;
    final service = UpdateCheckService(
      client: MockClient((_) async {
        requestCount++;
        return http.Response(
          jsonEncode({
            'tag_name': latestTag,
            'html_url':
                'https://github.com/kmh1145/Netcatty-mobile/releases/tag/$latestTag',
            'body': 'Fix SSH RSA keys',
          }),
          200,
        );
      }),
    );
    addTearDown(service.close);
    final launcher = _RecordingLauncher();

    // 1. Cold launch shows Apple-style dialog with ordered actions.
    await pumpColdLaunchHomeShell(
      tester,
      repository: repository,
      service: service,
      launcher: launcher,
    );
    expect(requestCount, 1);
    expect(find.byType(AppleAlertDialog), findsOneWidget);
    expect(find.text('发现新版本 v1.6.1'), findsOneWidget);

    final updateBtn = find.byKey(const ValueKey('update-dialog-update'));
    final skipBtn = find.byKey(const ValueKey('update-dialog-skip'));
    final laterBtn = find.byKey(const ValueKey('update-dialog-later'));
    expect(
      tester.getCenter(updateBtn).dy,
      lessThan(tester.getCenter(skipBtn).dy),
    );
    expect(
      tester.getCenter(skipBtn).dy,
      lessThan(tester.getCenter(laterBtn).dy),
    );

    // 2. Tap "下次再说" -> dialog closes, does not persist skip, resume does not re-open.
    await tester.tap(laterBtn);
    await tester.pumpAndSettle();
    expect(find.byType(AppleAlertDialog), findsNothing);
    expect((await repository.loadSettings()).skippedUpdateVersion, '');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(AppleAlertDialog), findsNothing);

    // 3. Next cold launch prompts again -> tap "跳过此版本".
    await pumpColdLaunchHomeShell(
      tester,
      repository: repository,
      service: service,
      launcher: launcher,
    );
    expect(requestCount, 2);
    expect(find.byType(AppleAlertDialog), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('update-dialog-skip')));
    await tester.pumpAndSettle();
    expect(find.byType(AppleAlertDialog), findsNothing);
    expect((await repository.loadSettings()).skippedUpdateVersion, '1.6.1');

    // 4. Next cold launch with same latest version stays silent.
    await pumpColdLaunchHomeShell(
      tester,
      repository: repository,
      service: service,
      launcher: launcher,
    );
    expect(requestCount, 3);
    expect(find.byType(AppleAlertDialog), findsNothing);

    // 5. Newer release v1.6.2 prompts again -> tap "更新" launches release URL.
    latestTag = 'v1.6.2';
    await pumpColdLaunchHomeShell(
      tester,
      repository: repository,
      service: service,
      launcher: launcher,
    );
    expect(requestCount, 4);
    expect(find.text('发现新版本 v1.6.2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('update-dialog-update')));
    await tester.pumpAndSettle();
    expect(find.byType(AppleAlertDialog), findsNothing);
    expect(
      launcher.launched,
      [
        Uri.parse(
          'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.2',
        ),
      ],
    );

    // 6. Disabling autoCheckUpdates skips cold-launch HTTP request completely.
    await repository.saveSettings(
      (await repository.loadSettings()).copyWith(autoCheckUpdates: false),
    );
    await pumpColdLaunchHomeShell(
      tester,
      repository: repository,
      service: service,
      launcher: launcher,
    );
    expect(requestCount, 4);
    expect(find.byType(AppleAlertDialog), findsNothing);
  });

  testWidgets(
      'HomeShell cold launch respects includeBetaUpdates for beta1 to beta2',
      (tester) async {
    tester.view.physicalSize = const Size(420, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    installPlatformMocks();
    addTearDown(clearPlatformMocks);
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();

    final requestedUrls = <Uri>[];
    final service = UpdateCheckService(
      client: MockClient((request) async {
        requestedUrls.add(request.url);
        if (request.url == UpdateCheckService.releasesListApi) {
          return http.Response(
            jsonEncode([
              {
                'tag_name': 'v1.6.0-beta.2',
                'html_url':
                    'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.0-beta.2',
                'body': 'Beta 2 fixes',
                'prerelease': true,
              },
              {
                'tag_name': 'v1.5.0',
                'html_url':
                    'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.5.0',
                'prerelease': false,
              },
            ]),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.5.0',
            'html_url':
                'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.5.0',
          }),
          200,
        );
      }),
    );
    addTearDown(service.close);
    final launcher = _RecordingLauncher();

    // With includeBetaUpdates=false, only /releases/latest is checked (1.6.0-beta.1 > 1.5.0).
    await pumpColdLaunchHomeShell(
      tester,
      repository: repository,
      service: service,
      launcher: launcher,
      currentVersion: '1.6.0-beta.1',
    );
    expect(requestedUrls, [UpdateCheckService.latestReleaseApi]);
    expect(find.byType(AppleAlertDialog), findsNothing);

    // With includeBetaUpdates=true, /releases?per_page=20 detects beta.2 > beta.1.
    await repository.saveSettings(
      (await repository.loadSettings()).copyWith(includeBetaUpdates: true),
    );
    await pumpColdLaunchHomeShell(
      tester,
      repository: repository,
      service: service,
      launcher: launcher,
      currentVersion: '1.6.0-beta.1',
    );
    expect(requestedUrls.last, UpdateCheckService.releasesListApi);
    expect(find.byType(AppleAlertDialog), findsOneWidget);
    expect(find.text('发现新版本 v1.6.0-beta.2'), findsOneWidget);
    expect(
      find.text('当前版本 v1.6.0-beta.1，GitHub 已发布最新 Beta 版本 v1.6.0-beta.2'),
      findsOneWidget,
    );
  });
}
