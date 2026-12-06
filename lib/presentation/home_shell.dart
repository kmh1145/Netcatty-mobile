import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../application/home_navigation.dart';
import '../application/settings_controller.dart';
import 'localization/localized_widgets.dart';
import 'screens/settings_screen.dart';
import 'screens/sftp_screen.dart';
import 'screens/snippets_screen.dart';
import 'screens/terminal_screen.dart';
import 'screens/vault_screen.dart';
import 'widgets/custom_background.dart';
import 'widgets/home_back_scope.dart';
import 'widgets/navigation_glyphs.dart';
import 'widgets/prism_bridge.dart';

class HomeShell extends ConsumerWidget {
  const HomeShell({super.key});

  static const _pages = [
    VaultScreen(),
    TerminalScreen(),
    SftpScreen(),
    SnippetsScreen(),
    SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final index = ref.watch(homeTabProvider);
    final terminalFullscreen = ref.watch(terminalFullscreenProvider);
    final terminalPictureInPicture =
        ref.watch(terminalPictureInPictureProvider);
    final settings = ref.watch(settingsControllerProvider);
    final customBackground = customBackgroundAppliesToTab(settings, index);
    final globalBackground = hasGlobalCustomBackground(settings);
    final hideNavigation = shouldHideHomeNavigation(
      index,
      terminalFullscreen || terminalPictureInPicture,
    );
    return HomeBackScope(
      child: prism.LiquidGlassScope(
        enabled: true,
        quality: prism.LiquidGlassQuality.ultra,
        child: prism.LiquidGlassHost(
          enabled: true,
          child: Scaffold(
            // Pages scroll under the floating glass tab bar. The terminal keeps
            // its own layout (it stops above the bar) unless a background image
            // spans every tab.
            extendBody: globalBackground || index != 1,
            body: Stack(
              fit: StackFit.expand,
              children: [
                // Keep this slot even without a background: inserting it only on
                // some tabs shifted the page stack to another child position, so
                // Flutter rebuilt every page and the terminal lost its state.
                if (customBackground)
                  CustomBackgroundImage(settings: settings)
                else
                  const SizedBox.shrink(),
                Theme(
                  data: customBackground
                      ? Theme.of(context).copyWith(
                          scaffoldBackgroundColor: Colors.transparent,
                          appBarTheme: Theme.of(context).appBarTheme.copyWith(
                                backgroundColor: Colors.transparent,
                              ),
                        )
                      : Theme.of(context),
                  // Hidden tabs stay alive but their animations pause (cursor
                  // blink, spinners, progress), so they stop using frames.
                  child: IndexedStack(
                    index: index,
                    children: [
                      for (var page = 0; page < _pages.length; page++)
                        TickerMode(enabled: page == index, child: _pages[page]),
                    ],
                  ),
                ),
              ],
            ),
            bottomNavigationBar:
                hideNavigation ? null : _navigationBar(context, ref, index),
          ),
        ),
      ),
    );
  }

  Widget _navigationBar(
    BuildContext context,
    WidgetRef ref,
    int selectedIndex,
  ) =>
      prism.Theme(
        data: prismThemeFromMaterial(Theme.of(context)),
        child: prism.BarItemPresence.held(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            removeBottom: false,
            removeLeft: true,
            removeRight: true,
            child: prism.NavigationDock(
              key: const ValueKey('home-navigation-bar'),
              selectedIndex: selectedIndex,
              onSelected: (value) =>
                  ref.read(homeTabProvider.notifier).state = value,
              destinations: [
                prism.NavigationDockDestination(
                  glyph: NavigationGlyphs.vault,
                  label: localized('保险库'),
                ),
                prism.NavigationDockDestination(
                  glyph: NavigationGlyphs.terminal,
                  label: localized('终端'),
                ),
                prism.NavigationDockDestination(
                  glyph: NavigationGlyphs.files,
                  label: localized('文件'),
                ),
                prism.NavigationDockDestination(
                  glyph: NavigationGlyphs.snippets,
                  label: localized('片段'),
                ),
                prism.NavigationDockDestination(
                  glyph: NavigationGlyphs.settings,
                  label: localized('设置'),
                ),
              ],
            ),
          ),
        ),
      );
}
