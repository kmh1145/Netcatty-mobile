import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../localization/localized_widgets.dart';
import '../theme.dart';

/// Maps Netcatty's active Material [ThemeData] to `prism_ui`'s independent
/// theme system.
prism.ThemeData prismThemeFromMaterial(ThemeData materialTheme) {
  final scheme = materialTheme.colorScheme;
  return prism.ThemeData(
    colorScheme: prism.ColorScheme(
      brightness: scheme.brightness,
      primary: scheme.primary,
      onPrimary: scheme.onPrimary,
      primaryContainer: scheme.primaryContainer,
      onPrimaryContainer: scheme.onPrimaryContainer,
      primaryFixed: scheme.primaryFixed,
      primaryFixedDim: scheme.primaryFixedDim,
      onPrimaryFixed: scheme.onPrimaryFixed,
      onPrimaryFixedVariant: scheme.onPrimaryFixedVariant,
      secondary: scheme.secondary,
      onSecondary: scheme.onSecondary,
      secondaryContainer: scheme.secondaryContainer,
      onSecondaryContainer: scheme.onSecondaryContainer,
      secondaryFixed: scheme.secondaryFixed,
      secondaryFixedDim: scheme.secondaryFixedDim,
      onSecondaryFixed: scheme.onSecondaryFixed,
      onSecondaryFixedVariant: scheme.onSecondaryFixedVariant,
      tertiary: scheme.tertiary,
      onTertiary: scheme.onTertiary,
      tertiaryContainer: scheme.tertiaryContainer,
      onTertiaryContainer: scheme.onTertiaryContainer,
      tertiaryFixed: scheme.tertiaryFixed,
      tertiaryFixedDim: scheme.tertiaryFixedDim,
      onTertiaryFixed: scheme.onTertiaryFixed,
      onTertiaryFixedVariant: scheme.onTertiaryFixedVariant,
      error: scheme.error,
      onError: scheme.onError,
      errorContainer: scheme.errorContainer,
      onErrorContainer: scheme.onErrorContainer,
      surface: scheme.surface,
      onSurface: scheme.onSurface,
      surfaceDim: scheme.surfaceDim,
      surfaceBright: scheme.surfaceBright,
      surfaceContainerLowest: scheme.surfaceContainerLowest,
      surfaceContainerLow: scheme.surfaceContainerLow,
      surfaceContainer: scheme.surfaceContainer,
      surfaceContainerHigh: scheme.surfaceContainerHigh,
      surfaceContainerHighest: scheme.surfaceContainerHighest,
      onSurfaceVariant: scheme.onSurfaceVariant,
      outline: scheme.outline,
      outlineVariant: scheme.outlineVariant,
      shadow: scheme.shadow,
      scrim: scheme.scrim,
      inverseSurface: scheme.inverseSurface,
      onInverseSurface: scheme.onInverseSurface,
      inversePrimary: scheme.inversePrimary,
      surfaceTint: scheme.surfaceTint,
    ),
    platform: materialTheme.platform,
    fontFamily: NetcattyTheme.uiFont,
    scaffoldBackgroundColor: materialTheme.scaffoldBackgroundColor,
  );
}

/// Bridges `prism_ui`'s [prism.UiLocalizations] to Netcatty's active locale.
class NetcattyUiLocalizations extends prism.UiLocalizations {
  NetcattyUiLocalizations();

  static const LocalizationsDelegate<prism.UiLocalizations> delegate =
      _NetcattyUiLocalizationsDelegate();

  @override
  String get back => localized('返回');

  @override
  String get cancel => localized('取消');

  @override
  String get clearSearch => localized('清空搜索');

  @override
  String get close => localized('关闭');

  @override
  String get copy => localized('复制');

  @override
  String get cut => localized('剪切');

  @override
  String get dialog => localized('对话框');

  @override
  String get hidePassword => localized('隐藏密码');

  @override
  String get more => localized('更多');

  @override
  String get noSearchResults => localized('无搜索结果');

  @override
  String get paste => localized('粘贴');

  @override
  String get reset => localized('重置');

  @override
  String get select => localized('选择');

  @override
  String get search => localized('搜索');

  @override
  String get selectAll => localized('全选');

  @override
  String get showLess => localized('收起');

  @override
  String get showMore => localized('展开更多');

  @override
  String get showPassword => localized('显示密码');

  @override
  String get sort => localized('排序');

  @override
  String get submit => localized('确定');
}

class _NetcattyUiLocalizationsDelegate
    extends LocalizationsDelegate<prism.UiLocalizations> {
  const _NetcattyUiLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<prism.UiLocalizations> load(Locale locale) =>
      SynchronousFuture<prism.UiLocalizations>(NetcattyUiLocalizations());

  @override
  bool shouldReload(
          covariant LocalizationsDelegate<prism.UiLocalizations> old) =>
      false;
}

class _RootPrismHostMarker extends InheritedWidget {
  const _RootPrismHostMarker({required super.child});

  @override
  bool updateShouldNotify(covariant _RootPrismHostMarker oldWidget) => false;
}

/// Mounts the shared `prism_ui` theme and root `LiquidGlassHost` above the
/// app's [Navigator], so every route, dialog, popup menu, and sheet can use
/// liquid glass and Apple/FlClash surfaces without duplicating capture hosts.
class PrismAppScope extends StatelessWidget {
  const PrismAppScope({
    super.key,
    required this.liquidGlassMode,
    required this.child,
  });

  final String liquidGlassMode;
  final Widget child;

  static prism.LiquidGlassQuality? qualityForMode(String mode) =>
      switch (mode) {
        'standard' => prism.LiquidGlassQuality.standard,
        'ultra' => prism.LiquidGlassQuality.ultra,
        _ => null,
      };

  static bool hasRootHost(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_RootPrismHostMarker>() !=
      null;

  @override
  Widget build(BuildContext context) {
    final materialTheme = Theme.of(context);
    final materialIcons = IconTheme.of(context);
    final glassQuality = qualityForMode(liquidGlassMode);
    return _RootPrismHostMarker(
      child: prism.Theme(
        data: prismThemeFromMaterial(materialTheme),
        // `prism.Theme` inserts its own `IconTheme`, so restore Material's
        // icon defaults immediately for Material pages and controls.
        child: IconTheme(
          data: materialIcons,
          child: prism.LiquidGlassScope(
            enabled: glassQuality != null,
            quality: glassQuality ?? prism.LiquidGlassQuality.standard,
            child: prism.LiquidGlassHost(
              enabled: glassQuality != null,
              minSnapshotInterval: const Duration(milliseconds: 50),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Provides an up-to-date `prism.Theme` for individual Apple-style controls,
/// keeping Material's [IconTheme] intact around [child].
class PrismWidgetScope extends StatelessWidget {
  const PrismWidgetScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final materialTheme = Theme.of(context);
    final materialIcons = IconTheme.of(context);
    return prism.Theme(
      data: prismThemeFromMaterial(materialTheme),
      child: IconTheme(
        data: materialIcons,
        child: child,
      ),
    );
  }
}
