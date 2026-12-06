import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/session_controller.dart';
import 'package:netcatty_mobile/application/settings_controller.dart';
import 'package:netcatty_mobile/application/vault_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/settings_screen.dart';
import 'package:netcatty_mobile/presentation/screens/terminal_screen.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm2/xterm.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AppSettings.terminalSplitDirection defaults and round-trips cleanly',
      () {
    expect(const AppSettings().terminalSplitDirection, 'topBottom');
    expect(AppSettings.fromJson(const {}).terminalSplitDirection, 'topBottom');

    final leftRight =
        AppSettings.fromJson(const {'terminalSplitDirection': 'leftRight'});
    expect(leftRight.terminalSplitDirection, 'leftRight');
    expect(leftRight.toJson()['terminalSplitDirection'], 'leftRight');

    final invalid =
        AppSettings.fromJson(const {'terminalSplitDirection': 'diagonal'});
    expect(invalid.terminalSplitDirection, 'topBottom');

    final updated = leftRight.copyWith(terminalSplitDirection: 'topBottom');
    expect(updated.terminalSplitDirection, 'topBottom');
  });

  testWidgets('Settings terminal section persists split preference',
      (tester) async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    const packageInfoChannel =
        MethodChannel('dev.fluttercommunity.plus/package_info');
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
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(packageInfoChannel, null);
    });

    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final settingsController = _SeededSettingsController(repository);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
          settingsControllerProvider.overrideWith((_) => settingsController),
        ],
        child: const PrismAppScope(
          liquidGlassMode: 'none',
          child: MaterialApp(
            home: SettingsScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('终端与连接'));
    await tester.pumpAndSettle();

    final splitPref = find.byKey(const ValueKey('terminal-split-direction'));
    await tester.scrollUntilVisible(splitPref, 240);
    await tester.pumpAndSettle();

    expect(find.text('分屏偏好'), findsOneWidget);
    expect(find.text('上下分屏'), findsOneWidget);
    expect(find.text('左右分屏'), findsOneWidget);

    await tester.tap(find.text('左右分屏'));
    await tester.pumpAndSettle();

    expect(settingsController.state.terminalSplitDirection, 'leftRight');
    final persisted = await repository.loadSettings();
    expect(persisted.terminalSplitDirection, 'leftRight');
  });

  testWidgets('terminal tab drag proxy renders transparent pill without box',
      (tester) async {
    final session = _session('session-drag', 'Alpha');
    await _pumpTerminalScreen(
      tester,
      sessions: [session],
    );

    final listView = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    expect(listView.proxyDecorator, isNotNull);

    final pill = const InputChip(label: Text('Alpha'));
    final decorated = listView.proxyDecorator!(
      pill,
      0,
      const AlwaysStoppedAnimation<double>(1.0),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: decorated)),
      ),
    );
    await tester.pump();

    final wrapperMaterial = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(Transform),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(wrapperMaterial.type, MaterialType.transparency);
    expect(wrapperMaterial.color, Colors.transparent);
    expect(wrapperMaterial.elevation, 0);
  });

  testWidgets('single-session split uses configured split preference',
      (tester) async {
    final session = _session('session-single', 'Prod-01');
    final controller = await _pumpTerminalScreen(
      tester,
      sessions: [session],
      initialSettings: const AppSettings(terminalSplitDirection: 'leftRight'),
    );

    await tester.tap(find.byKey(const ValueKey('terminal-action-split')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(TerminalView), findsNWidgets(2));
    final pill0 = find.byKey(const ValueKey('split-pane-0-server-selector'));
    final pill1 = find.byKey(const ValueKey('split-pane-1-server-selector'));
    expect(pill0, findsOneWidget);
    expect(pill1, findsOneWidget);
    expect(tester.getCenter(pill1).dx, greaterThan(tester.getCenter(pill0).dx));

    // Exit split, switch preference to topBottom, and re-enter split.
    await tester.tap(find.byKey(const ValueKey('terminal-action-split')));
    await tester.pumpAndSettle();
    expect(find.byType(TerminalView), findsOneWidget);

    await controller.updateTerminalSplitDirection('topBottom');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('terminal-action-split')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(TerminalView), findsNWidgets(2));
    expect(tester.getCenter(pill1).dy, greaterThan(tester.getCenter(pill0).dy));
  });

  testWidgets('top-right pill server selector lists servers and switches pane',
      (tester) async {
    final sessionA = _session('session-a', 'Alpha');
    final sessionB = _session('session-b', 'Beta');
    await _pumpTerminalScreen(
      tester,
      sessions: [sessionA, sessionB],
    );

    await tester.tap(find.byKey(const ValueKey('terminal-action-split')));
    await tester.pumpAndSettle();

    final pill1 = find.byKey(const ValueKey('split-pane-1-server-selector'));
    expect(pill1, findsOneWidget);
    expect(
      find.descendant(of: pill1, matching: find.text('Beta')),
      findsOneWidget,
    );

    await tester.tap(pill1);
    await tester.pumpAndSettle();

    final itemA = find.byKey(const ValueKey('split-pane-1-server-session-a'));
    final itemB = find.byKey(const ValueKey('split-pane-1-server-session-b'));
    expect(itemA, findsOneWidget);
    expect(itemB, findsOneWidget);

    // Switch pane 1 to Alpha -> same-server split.
    await tester.tap(itemA);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.descendant(of: pill1, matching: find.text('Alpha')),
      findsOneWidget,
    );
    final views = tester.widgetList<TerminalView>(find.byType(TerminalView));
    expect(views.length, 2);
    for (final view in views) {
      expect(view.terminal, same(sessionA.terminal));
    }

    // Switch pane 1 back to Beta.
    await tester.tap(pill1);
    await tester.pumpAndSettle();
    await tester.tap(itemB);
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: pill1, matching: find.text('Beta')),
      findsOneWidget,
    );
  });

  testWidgets('long-pressing split button chooses layout or exits split',
      (tester) async {
    final sessionA = _session('session-a', 'Alpha');
    final sessionB = _session('session-b', 'Beta');
    await _pumpTerminalScreen(
      tester,
      sessions: [sessionA, sessionB],
    );

    final splitButton = find.byKey(const ValueKey('terminal-action-split'));
    await tester.longPress(splitButton);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('split-menu-top-bottom')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('split-menu-left-right')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('split-menu-exit')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('split-menu-left-right')));
    await tester.pumpAndSettle();

    final pill0 = find.byKey(const ValueKey('split-pane-0-server-selector'));
    final pill1 = find.byKey(const ValueKey('split-pane-1-server-selector'));
    expect(tester.getCenter(pill1).dx, greaterThan(tester.getCenter(pill0).dx));

    await tester.longPress(splitButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('split-menu-exit')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('split-menu-top-bottom')));
    await tester.pumpAndSettle();
    expect(tester.getCenter(pill1).dy, greaterThan(tester.getCenter(pill0).dy));

    await tester.longPress(splitButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('split-menu-exit')));
    await tester.pumpAndSettle();
    expect(find.byType(TerminalView), findsOneWidget);
    expect(pill0, findsNothing);
  });
}

Future<_SeededSettingsController> _pumpTerminalScreen(
  WidgetTester tester, {
  required List<ActiveTerminalSession> sessions,
  AppSettings initialSettings = const AppSettings(),
}) async {
  SharedPreferences.setMockInitialValues({});
  final repository = await VaultRepository.open();
  await repository.saveSettings(initialSettings);
  final settingsController =
      _SeededSettingsController(repository, initialSettings);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        vaultRepositoryProvider.overrideWithValue(repository),
        settingsControllerProvider.overrideWith((_) => settingsController),
        sessionControllerProvider.overrideWith(
          (ref) => _SeededSessionController(
            ref.read(vaultControllerProvider.notifier),
            ref,
            SessionState(sessions: sessions),
          ),
        ),
      ],
      child: const PrismAppScope(
        liquidGlassMode: 'none',
        child: MaterialApp(
          home: Scaffold(body: TerminalScreen()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return settingsController;
}

class _SeededSessionController extends SessionController {
  _SeededSessionController(
    VaultController vaultController,
    Ref ref,
    SessionState initialState,
  ) : super(SshService(), vaultController, ref) {
    state = initialState;
  }
}

class _SeededSettingsController extends SettingsController {
  _SeededSettingsController(
    super.repository, [
    AppSettings initialState = const AppSettings(),
  ]) {
    state = initialState;
  }
}

ActiveTerminalSession _session(String id, String label) =>
    ActiveTerminalSession(
      id: id,
      host: HostProfile.create(
        id: 'host-$id',
        label: label,
        hostname: '$id.example.com',
        username: 'root',
      ),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
