import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/icons/icons.dart' show AnimatedGlyph;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../application/app_update_controller.dart';
import '../application/home_navigation.dart';
import '../application/settings_controller.dart';
import '../infrastructure/update_check_service.dart';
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
import 'widgets/update_prompt_dialog.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  static const _pages = [
    VaultScreen(),
    TerminalScreen(),
    SftpScreen(),
    SnippetsScreen(),
    SettingsScreen(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_checkStartupUpdate()),
    );
  }

  Future<void> _checkStartupUpdate() async {
    if (!mounted || ref.read(startupUpdateCheckTriggeredProvider)) {
      return;
    }
    ref.read(startupUpdateCheckTriggeredProvider.notifier).state = true;
    final settings = ref.read(settingsControllerProvider);
    if (!settings.autoCheckUpdates) {
      return;
    }
    late final UpdateCheckResult result;
    try {
      result = await ref.read(appUpdateSessionProvider).check(
            loadVersion: () => ref.read(currentAppVersionProvider.future),
            service: ref.read(updateCheckServiceProvider),
            includePrerelease: settings.includeBetaUpdates,
          );
    } on Object {
      return;
    }
    if (!mounted) {
      return;
    }
    final latestSettings = ref.read(settingsControllerProvider);
    if (!latestSettings.includeBetaUpdates && result.isPrerelease) {
      return;
    }
    if (!shouldPromptForUpdate(
      result,
      autoCheckUpdates: latestSettings.autoCheckUpdates,
      skippedVersion: latestSettings.skippedUpdateVersion,
    )) {
      return;
    }
    final action = await showAppleUpdatePromptDialog(
      context: context,
      result: result,
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case UpdatePromptAction.skipVersion:
        await ref
            .read(settingsControllerProvider.notifier)
            .updateSkippedUpdateVersion(result.latestVersion);
      case UpdatePromptAction.update:
        var opened = false;
        try {
          opened = await ref.read(updateReleaseLauncherProvider)(
            result.releaseUri,
          );
        } on Object {
          opened = false;
        }
        if (!opened && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: LText('无法打开 GitHub Release 页面')),
          );
        }
      case UpdatePromptAction.later:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final index = ref.watch(homeTabProvider);
    final terminalFullscreen = ref.watch(terminalFullscreenProvider);
    final terminalPictureInPicture =
        ref.watch(terminalPictureInPictureProvider);
    final settings = ref.watch(
      settingsControllerProvider.select(
        (value) => (
          floatingNavigationBar: value.floatingNavigationBar,
          tabAnimation: value.tabAnimation,
          liquidGlassMode: value.liquidGlassMode,
          customBackgroundEnabled: value.customBackgroundEnabled,
          customBackgroundPath: value.customBackgroundPath,
          customBackgroundScope: value.customBackgroundScope,
          customBackgroundOpacity: value.customBackgroundOpacity,
          customBackgroundAlignment: value.customBackgroundAlignment,
          language: value.language,
        ),
      ),
    );
    final hasCustomBg = settings.customBackgroundEnabled &&
        settings.customBackgroundPath.trim().isNotEmpty;
    final globalBackground =
        hasCustomBg && settings.customBackgroundScope == 'global';
    final customBackground = hasCustomBg &&
        (settings.customBackgroundScope == 'global' || index == 1);
    final hideNavigation = shouldHideHomeNavigation(
      index,
      terminalFullscreen || terminalPictureInPicture,
    );
    final glassQuality = PrismAppScope.qualityForMode(settings.liquidGlassMode);
    final hasRootHost = PrismAppScope.hasRootHost(context);
    final scaffold = Scaffold(
      // Pages scroll under the floating bar; the docked bar is opaque
      // and the terminal keeps its own layout unless a global background
      // image spans every tab.
      extendBody:
          settings.floatingNavigationBar && (globalBackground || index != 1),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Keep this slot even without a background: inserting it only on
          // some tabs shifted the page stack to another child position, so
          // Flutter rebuilt every page and the terminal lost its state.
          if (customBackground)
            CustomBackgroundImage(
              enabled: settings.customBackgroundEnabled,
              path: settings.customBackgroundPath,
              opacity: settings.customBackgroundOpacity,
              alignment: settings.customBackgroundAlignment,
            )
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
            child: HomeTabStack(
              index: index,
              tabAnimation: settings.tabAnimation,
              children: _pages,
            ),
          ),
        ],
      ),
      bottomNavigationBar: hideNavigation
          ? null
          : _navigationBar(
              context,
              index,
              floating: settings.floatingNavigationBar,
            ),
    );
    return HomeBackScope(
      child: hasRootHost
          ? scaffold
          : prism.LiquidGlassScope(
              enabled: glassQuality != null,
              quality: glassQuality ?? prism.LiquidGlassQuality.standard,
              child: prism.LiquidGlassHost(
                enabled: glassQuality != null,
                minSnapshotInterval: const Duration(milliseconds: 50),
                child: scaffold,
              ),
            ),
    );
  }

  Widget _navigationBar(
    BuildContext context,
    int selectedIndex, {
    required bool floating,
  }) {
    final destinations = [
      (glyph: NavigationGlyphs.vault, label: localized('保险库')),
      (glyph: NavigationGlyphs.terminal, label: localized('终端')),
      (glyph: NavigationGlyphs.files, label: localized('文件')),
      (glyph: NavigationGlyphs.snippets, label: localized('片段')),
      (glyph: NavigationGlyphs.settings, label: localized('设置')),
    ];
    void onSelected(int value) =>
        ref.read(homeTabProvider.notifier).state = value;

    return prism.Theme(
      data: prismThemeFromMaterial(Theme.of(context)),
      child: MediaQuery.removePadding(
        context: context,
        removeTop: true,
        removeBottom: false,
        removeLeft: true,
        removeRight: true,
        child: floating
            ? prism.BarItemPresence.held(
                child: prism.NavigationDock(
                  key: const ValueKey('home-navigation-bar'),
                  selectedIndex: selectedIndex,
                  onSelected: onSelected,
                  destinations: [
                    for (final item in destinations)
                      prism.NavigationDockDestination(
                        glyph: item.glyph,
                        label: item.label,
                      ),
                  ],
                ),
              )
            : prism.NavigationBar(
                key: const ValueKey('home-navigation-bar'),
                selectedIndex: selectedIndex,
                onDestinationSelected: onSelected,
                destinations: [
                  for (var i = 0; i < destinations.length; i++)
                    prism.NavigationDestination(
                      icon: AnimatedGlyph(
                        glyph: destinations[i].glyph,
                        filled: i == selectedIndex,
                      ),
                      label: destinations[i].label,
                    ),
                ],
              ),
      ),
    );
  }
}

/// Keeps every tab page mounted in a fixed slot so switching tabs or changing
/// appearance settings never recreates terminal or nested-navigation state.
class HomeTabStack extends StatefulWidget {
  const HomeTabStack({
    super.key,
    required this.index,
    required this.tabAnimation,
    required this.children,
  });

  final int index;
  final String tabAnimation;
  final List<Widget> children;

  @override
  State<HomeTabStack> createState() => _HomeTabStackState();
}

class _HomeTabStackState extends State<HomeTabStack>
    with SingleTickerProviderStateMixin {
  static const _fadeDuration = Duration(milliseconds: 220);
  static const _slideDuration = Duration(milliseconds: 300);

  late int _current = widget.index;
  int? _previous;
  late final AnimationController _controller = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted && _previous != null) {
        setState(() => _previous = null);
      }
    });
  late final CurvedAnimation _curved = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );

  @override
  void didUpdateWidget(covariant HomeTabStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != _current) {
      final disableAnimations = MediaQuery.disableAnimationsOf(context);
      if (disableAnimations) {
        _controller.stop();
        _previous = null;
        _current = widget.index;
      } else {
        final fade = widget.tabAnimation != 'slide';
        _controller.duration = fade ? _fadeDuration : _slideDuration;
        _curved.curve = fade ? Curves.easeOutCubic : Curves.easeOut;
        _previous = _current;
        _current = widget.index;
        _controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (var i = 0; i < widget.children.length; i++)
            _buildSlot(i, widget.children[i]),
        ],
      ),
    );
  }

  Widget _buildSlot(int index, Widget child) {
    final isCurrent = index == _current;
    final isPrevious = index == _previous;
    final visible = isCurrent || isPrevious;
    return Offstage(
      offstage: !visible,
      child: TickerMode(
        enabled: visible,
        child: ExcludeFocus(
          excluding: !isCurrent,
          child: IgnorePointer(
            ignoring: !isCurrent,
            child: AnimatedBuilder(
              animation: _curved,
              builder: (context, inner) {
                var dx = 0.0;
                var opacity = 1.0;
                if (_previous != null && visible) {
                  final t = _curved.value;
                  if (widget.tabAnimation == 'slide') {
                    final direction = _previous! > _current ? -1.0 : 1.0;
                    dx = isCurrent ? direction * (1.0 - t) : -direction * t;
                  } else {
                    opacity = (isCurrent ? t : 1.0 - t).clamp(0.0, 1.0);
                  }
                }
                return FractionalTranslation(
                  translation: Offset(dx, 0),
                  child: Opacity(
                    opacity: opacity,
                    child: inner,
                  ),
                );
              },
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
