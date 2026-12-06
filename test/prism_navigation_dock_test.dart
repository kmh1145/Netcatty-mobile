import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/navigation_glyphs.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

void main() {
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
}
