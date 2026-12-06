import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/settings_controller.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/home_shell.dart';
import 'package:netcatty_mobile/presentation/screens/settings_screen.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/appearance_preview.dart';
import 'package:netcatty_mobile/presentation/widgets/navigation_glyphs.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
import 'package:prism_ui/icons/icons.dart' show AnimatedGlyph;
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

class _StatefulCounterPage extends StatefulWidget {
  const _StatefulCounterPage({required this.label});

  final String label;

  @override
  State<_StatefulCounterPage> createState() => _StatefulCounterPageState();
}

class _StatefulCounterPageState extends State<_StatefulCounterPage> {
  int _count = 0;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: TextButton(
        onPressed: () => setState(() => _count++),
        child: Text('${widget.label}:$_count'),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prismThemeFromMaterial maps light and dark Material themes', () {
    for (final brightness in Brightness.values) {
      final material = NetcattyTheme.build(brightness, NetcattyTheme.defaultId);
      final mapped = prismThemeFromMaterial(material);
      expect(mapped.brightness, brightness);
      expect(mapped.colorScheme.primary, material.colorScheme.primary);
      expect(mapped.colorScheme.surface, material.colorScheme.surface);
      expect(mapped.colorScheme.onSurface, material.colorScheme.onSurface);
      expect(
        mapped.colorScheme.surfaceContainer,
        material.colorScheme.surfaceContainer,
      );
      expect(mapped.fontFamily, NetcattyTheme.uiFont);
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'NavigationDock renders under LiquidGlassHost in ${brightness.name} mode and switches tabs',
      (tester) async {
        var selected = 0;
        final materialTheme = NetcattyTheme.build(
          brightness,
          NetcattyTheme.defaultId,
        );
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) => MaterialApp(
              theme: materialTheme,
              home: prism.LiquidGlassScope(
                enabled: true,
                quality: prism.LiquidGlassQuality.ultra,
                child: prism.LiquidGlassHost(
                  enabled: true,
                  child: Scaffold(
                    extendBody: true,
                    body: const SizedBox.expand(),
                    bottomNavigationBar: prism.Theme(
                      data: prismThemeFromMaterial(materialTheme),
                      child: prism.BarItemPresence.held(
                        child: prism.NavigationDock(
                          key: const ValueKey('home-navigation-bar'),
                          selectedIndex: selected,
                          onSelected: (value) =>
                              setState(() => selected = value),
                          destinations: const [
                            prism.NavigationDockDestination(
                              glyph: NavigationGlyphs.vault,
                              label: '保险库',
                            ),
                            prism.NavigationDockDestination(
                              glyph: NavigationGlyphs.terminal,
                              label: '终端',
                            ),
                            prism.NavigationDockDestination(
                              glyph: NavigationGlyphs.files,
                              label: '文件',
                            ),
                            prism.NavigationDockDestination(
                              glyph: NavigationGlyphs.snippets,
                              label: '片段',
                            ),
                            prism.NavigationDockDestination(
                              glyph: NavigationGlyphs.settings,
                              label: '设置',
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('保险库'), findsOneWidget);
        expect(find.text('终端'), findsOneWidget);
        expect(find.text('文件'), findsOneWidget);
        expect(find.text('片段'), findsOneWidget);
        expect(find.text('设置'), findsOneWidget);

        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(selected, 4);

        await tester.tap(find.text('文件'));
        await tester.pumpAndSettle();
        expect(selected, 2);

        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('docked NavigationBar with AnimatedGlyph switches tabs cleanly',
      (tester) async {
    var selected = 0;
    final materialTheme = NetcattyTheme.build(
      Brightness.dark,
      NetcattyTheme.defaultId,
    );
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          theme: materialTheme,
          home: Scaffold(
            extendBody: false,
            body: const SizedBox.expand(),
            bottomNavigationBar: prism.Theme(
              data: prismThemeFromMaterial(materialTheme),
              child: prism.NavigationBar(
                key: const ValueKey('home-navigation-bar'),
                selectedIndex: selected,
                onDestinationSelected: (value) =>
                    setState(() => selected = value),
                destinations: [
                  prism.NavigationDestination(
                    icon: AnimatedGlyph(
                      glyph: NavigationGlyphs.vault,
                      filled: selected == 0,
                    ),
                    label: '保险库',
                  ),
                  prism.NavigationDestination(
                    icon: AnimatedGlyph(
                      glyph: NavigationGlyphs.terminal,
                      filled: selected == 1,
                    ),
                    label: '终端',
                  ),
                  prism.NavigationDestination(
                    icon: AnimatedGlyph(
                      glyph: NavigationGlyphs.settings,
                      filled: selected == 2,
                    ),
                    label: '设置',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('终端'));
    await tester.pumpAndSettle();
    expect(selected, 1);

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(selected, 2);

    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'HomeTabStack preserves page state across fade, slide, and reduced motion',
      (tester) async {
    var index = 0;
    var tabAnimation = 'fade';
    var disableAnimations = false;
    late StateSetter updateHost;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              updateHost = setState;
              return MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: disableAnimations,
                ),
                child: HomeTabStack(
                  index: index,
                  tabAnimation: tabAnimation,
                  children: const [
                    _StatefulCounterPage(label: 'vault'),
                    _StatefulCounterPage(label: 'terminal'),
                    _StatefulCounterPage(label: 'files'),
                    _StatefulCounterPage(label: 'snippets'),
                    _StatefulCounterPage(label: 'settings'),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('vault:0'));
    await tester.pump();
    expect(find.text('vault:1'), findsOneWidget);

    // Switch to terminal (fade) and mutate state there too.
    updateHost(() => index = 1);
    await tester.pumpAndSettle();
    await tester.tap(find.text('terminal:0'));
    await tester.pump();
    expect(find.text('terminal:1'), findsOneWidget);

    // Switch animation mode to slide and jump across multiple tabs.
    updateHost(() {
      tabAnimation = 'slide';
      index = 4;
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('settings:0'));
    await tester.pump();
    expect(find.text('settings:1'), findsOneWidget);

    // Enable system reduced motion and switch back to terminal & vault.
    updateHost(() {
      disableAnimations = true;
      index = 1;
    });
    await tester.pump();
    expect(find.text('terminal:1'), findsOneWidget);

    updateHost(() => index = 0);
    await tester.pump();
    expect(find.text('vault:1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'SettingsScreen appearance section renders preview and persists bar/animation/glass choices',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
          theme: NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-appearance')));
    await tester.pumpAndSettle();

    expect(find.byType(AppearanceLivePreview), findsOneWidget);

    final docked = find.byKey(const ValueKey('settings-nav-docked'));
    await tester.scrollUntilVisible(docked, 200);
    await tester.tap(docked);
    await tester.pumpAndSettle();

    final slide = find.byKey(const ValueKey('settings-tab-slide'));
    await tester.scrollUntilVisible(slide, 200);
    await tester.tap(slide);
    await tester.pumpAndSettle();

    final ultra = find.byKey(const ValueKey('settings-glass-ultra'));
    await tester.scrollUntilVisible(ultra, 200);
    await tester.tap(ultra);
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SettingsScreen)),
    );
    final updated = container.read(settingsControllerProvider);
    expect(updated.floatingNavigationBar, isFalse);
    expect(updated.tabAnimation, 'slide');
    expect(updated.liquidGlassMode, 'ultra');
    expect(tester.takeException(), isNull);
  });
}
