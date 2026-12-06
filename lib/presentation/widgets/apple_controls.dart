import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:prism_ui/icons/icons.dart' show Glyphs, Glyph, GlyphIcon;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../localization/localized_widgets.dart';
import 'prism_bridge.dart';

/// Wraps [child] in FlClash / iOS 27's elastic spring press physics while
/// respecting reduced-motion accessibility settings.
class ApplePress extends StatelessWidget {
  const ApplePress({
    super.key,
    this.enabled = true,
    required this.child,
  });

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return prism.ElasticPress(
      enabled: enabled && !disableAnimations,
      child: child,
    );
  }
}

/// An item in an [ApplePopupMenuButton] or [AppleDropdownField].
class AppleMenuEntry<T> {
  const AppleMenuEntry({
    required this.value,
    required this.label,
    this.subtitle,
    this.detail,
    this.icon,
    this.glyph,
    this.checked = false,
    this.destructive = false,
    this.enabled = true,
    this.startsSection = false,
    this.sectionTitle,
    this.key,
  });

  final T value;
  final String label;
  final String? subtitle;
  final String? detail;
  final IconData? icon;
  final Glyph? glyph;
  final bool checked;
  final bool destructive;
  final bool enabled;
  final bool startsSection;
  final String? sectionTitle;
  final Key? key;
}

Rect _anchorRectOf(BuildContext context) {
  final renderBox = context.findRenderObject() as RenderBox?;
  if (renderBox == null || !renderBox.attached || !renderBox.hasSize) {
    return Rect.zero;
  }
  final navigatorBox =
      Navigator.of(context).context.findRenderObject() as RenderBox?;
  final origin = renderBox.localToGlobal(Offset.zero, ancestor: navigatorBox);
  return origin & renderBox.size;
}

/// Presents an anchored FlClash / iOS 27 spring-morphed popup menu at
/// [anchorContext].
Future<T?> showApplePopupMenu<T>({
  required BuildContext anchorContext,
  required List<AppleMenuEntry<T>> items,
  prism.PopupPlacement placement = prism.PopupPlacement.overAnchorEnd,
  double minWidth = 176,
  double maxWidth = 280,
}) async {
  if (items.isEmpty) return null;

  final callerTheme = Theme.of(anchorContext);
  final prismScheme = prismThemeFromMaterial(callerTheme).colorScheme;
  final glassEnabled = prism.LiquidGlassScope.of(anchorContext);
  final surfaceColor =
      prism.SurfaceLevel.floatingOf(prismScheme).colorOf(prismScheme);

  return Navigator.of(anchorContext).push<T>(
    prism.AnchoredPopupRoute<T>(
      anchorOf: () =>
          anchorContext.mounted ? _anchorRectOf(anchorContext) : null,
      placement: placement,
      barrierLabel: localized('关闭'),
      sourceColor: glassEnabled ? Colors.transparent : surfaceColor,
      builder: (routeContext) => _ApplePopupSurface<T>(
        callerTheme: callerTheme,
        glassEnabled: glassEnabled,
        items: items,
        minWidth: minWidth,
        maxWidth: maxWidth,
        onPicked: (value) => Navigator.of(routeContext).pop<T>(value),
      ),
    ),
  );
}

/// FlClash / iOS 27 anchored spring-morphed popup menu.
///
/// Uses [prism.AnchoredPopupRoute] for the droplet-like anchored expansion
/// and renders a superellipse card backed by [prism.LiquidGlass] when liquid
/// glass is active.
class ApplePopupMenuButton<T> extends StatelessWidget {
  const ApplePopupMenuButton({
    super.key,
    required this.itemBuilder,
    this.onSelected,
    this.tooltip,
    this.enabled = true,
    this.child,
    this.icon,
    this.iconSize,
    this.padding,
    this.placement = prism.PopupPlacement.overAnchorEnd,
    this.minWidth = 176,
    this.maxWidth = 280,
  });

  final List<AppleMenuEntry<T>> Function(BuildContext context) itemBuilder;
  final ValueChanged<T>? onSelected;
  final String? tooltip;
  final bool enabled;
  final Widget? child;
  final Widget? icon;
  final double? iconSize;
  final EdgeInsetsGeometry? padding;
  final prism.PopupPlacement placement;
  final double minWidth;
  final double maxWidth;

  Future<void> _open(BuildContext anchorContext) async {
    if (!enabled) return;
    final selected = await showApplePopupMenu<T>(
      anchorContext: anchorContext,
      items: itemBuilder(anchorContext),
      placement: placement,
      minWidth: minWidth,
      maxWidth: maxWidth,
    );
    if (selected != null) {
      onSelected?.call(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget trigger;
    if (child != null) {
      trigger = ApplePress(
        enabled: enabled,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => _open(context) : null,
          child: AbsorbPointer(child: child),
        ),
      );
    } else {
      final iconWidget = icon ?? const Icon(Icons.more_vert);
      trigger = ApplePress(
        enabled: enabled,
        child: IconButton(
          onPressed: enabled ? () => _open(context) : null,
          icon: iconWidget,
          iconSize: iconSize,
          padding: padding,
        ),
      );
    }

    if (tooltip != null && tooltip!.isNotEmpty) {
      trigger = Tooltip(message: tooltip!, child: trigger);
    }
    return trigger;
  }
}

class _ApplePopupSurface<T> extends StatelessWidget {
  const _ApplePopupSurface({
    required this.callerTheme,
    required this.glassEnabled,
    required this.items,
    required this.minWidth,
    required this.maxWidth,
    required this.onPicked,
  });

  final ThemeData callerTheme;
  final bool glassEnabled;
  final List<AppleMenuEntry<T>> items;
  final double minWidth;
  final double maxWidth;
  final ValueChanged<T> onPicked;

  @override
  Widget build(BuildContext context) {
    final routeAnimation = ModalRoute.of(context)?.animation;
    return Theme(
      data: callerTheme,
      child: PrismWidgetScope(
        child: routeAnimation == null
            ? _buildCard(context, showChrome: true)
            : AnimatedBuilder(
                animation: routeAnimation,
                builder: (context, _) {
                  // `_PopupMorph` paints its own growing platter + backdrop
                  // capture during forward motion; paint the menu card chrome
                  // once settled or during reverse shrink so panes never stack.
                  final platterActive =
                      routeAnimation.status == AnimationStatus.forward &&
                          !routeAnimation.isCompleted;
                  return _buildCard(context, showChrome: !platterActive);
                },
              ),
      ),
    );
  }

  Widget _buildCard(BuildContext context, {required bool showChrome}) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final prismScheme = prism.Theme.of(context).colorScheme;
    final shadows = prism.menuShadows(prismScheme);
    final media = MediaQuery.of(context);
    final maxHeight = math.max(180.0, media.size.height * 0.62);

    final children = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.startsSection) {
        if (i > 0) {
          children.add(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              child: Divider(
                height: 1,
                color: theme.colorScheme.outlineVariant
                    .withValues(alpha: dark ? 0.5 : 0.65),
              ),
            ),
          );
        }
        if (item.sectionTitle case final title?) {
          children.add(
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
              child: LText(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          );
        }
      }
      children.add(_ApplePopupRow<T>(item: item, onPicked: onPicked));
    }

    final listContent = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: minWidth,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      ),
      child: IntrinsicWidth(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );

    if (!showChrome) {
      return Material(
        type: MaterialType.transparency,
        child: listContent,
      );
    }

    const radius = prism.AppCorner.listGroup;
    if (glassEnabled) {
      final rim = prism.LiquidGlassRim.menu(prismScheme);
      return CustomPaint(
        foregroundPainter: _RimPainter(rim: rim, radius: radius),
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.menu(prismScheme),
          borderRadius: BorderRadius.circular(radius),
          shadows: shadows,
          child: ClipPath(
            clipper: const ShapeBorderClipper(
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.all(Radius.circular(radius)),
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: listContent,
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: ShapeDecoration(
        color: prism.SurfaceLevel.floatingOf(prismScheme).colorOf(prismScheme),
        shape: prism.AppShape.all(radius).copyWith(
          side: BorderSide(
            color: theme.colorScheme.outlineVariant
                .withValues(alpha: dark ? 0.55 : 0.7),
            width: 0.7,
          ),
        ),
        shadows: shadows,
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: listContent,
      ),
    );
  }
}

class _ApplePopupRow<T> extends StatelessWidget {
  const _ApplePopupRow({required this.item, required this.onPicked});

  final AppleMenuEntry<T> item;
  final ValueChanged<T> onPicked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = !item.enabled
        ? scheme.onSurface.withValues(alpha: 0.36)
        : item.destructive
            ? scheme.error
            : scheme.onSurface;

    return InkWell(
      key: item.key,
      borderRadius: BorderRadius.circular(14),
      hoverColor: item.destructive
          ? scheme.error.withValues(alpha: 0.08)
          : scheme.onSurface.withValues(alpha: 0.06),
      highlightColor: item.destructive
          ? scheme.error.withValues(alpha: 0.10)
          : scheme.onSurface.withValues(alpha: 0.08),
      onTap: item.enabled ? () => onPicked(item.value) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            if (item.glyph != null) ...[
              GlyphIcon(item.glyph!, size: 19, color: foreground),
              const SizedBox(width: 11),
            ] else if (item.icon != null) ...[
              Icon(item.icon, size: 19, color: foreground),
              const SizedBox(width: 11),
            ],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          localized(item.label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: foreground,
                          ),
                        ),
                      ),
                      if (item.detail != null) ...[
                        const SizedBox(width: 8),
                        Text(
                          localized(item.detail!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (item.subtitle != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        localized(item.subtitle!),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (item.checked) ...[
              const SizedBox(width: 10),
              Icon(Icons.check_rounded, size: 18, color: scheme.primary),
            ],
          ],
        ),
      ),
    );
  }
}

/// FlClash / iOS 27 form selector backed by [ApplePopupMenuButton].
class AppleDropdownField<T> extends StatelessWidget {
  const AppleDropdownField({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.labelText,
    this.hintText,
    this.prefixIcon,
    this.enabled = true,
  });

  final T? value;
  final List<AppleMenuEntry<T>> items;
  final ValueChanged<T?>? onChanged;
  final String? labelText;
  final String? hintText;
  final Widget? prefixIcon;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = enabled && onChanged != null && items.isNotEmpty;
    AppleMenuEntry<T>? selected;
    for (final item in items) {
      if (item.value == value) {
        selected = item;
        break;
      }
    }
    final displayText = selected != null
        ? localized(selected.label)
        : (hintText != null ? localized(hintText!) : '');
    final decoration = LInputDecoration(
      labelText: labelText,
      prefixIcon: prefixIcon,
      suffixIcon: const Padding(
        padding: EdgeInsets.only(right: 12),
        child: GlyphIcon(Glyphs.picker, size: 18),
      ),
    ).copyWith(
      suffixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 24),
    );

    final fieldVisual = InputDecorator(
      decoration: decoration.applyDefaults(theme.inputDecorationTheme),
      isEmpty: selected == null && (hintText == null || hintText!.isEmpty),
      child: Text(
        displayText,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyLarge?.copyWith(
          color: selected == null
              ? theme.colorScheme.onSurfaceVariant
              : active
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.onSurface.withValues(alpha: 0.38),
        ),
      ),
    );

    if (!active) {
      return fieldVisual;
    }

    return ApplePopupMenuButton<T>(
      enabled: active,
      placement: prism.PopupPlacement.overAnchorStart,
      onSelected: (next) => onChanged?.call(next),
      itemBuilder: (_) => [
        for (final item in items)
          AppleMenuEntry<T>(
            key: item.key,
            value: item.value,
            label: item.label,
            subtitle: item.subtitle,
            detail: item.detail,
            icon: item.icon,
            glyph: item.glyph,
            checked: item.value == value,
            destructive: item.destructive,
            enabled: item.enabled,
            startsSection: item.startsSection,
            sectionTitle: item.sectionTitle,
          ),
      ],
      child: fieldVisual,
    );
  }
}

/// Shows an iOS 27 / FlClash spring-animated modal dialog.
Future<T?> showAppleDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final callerTheme = Theme.of(context);
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    _AppleDialogRoute<T>(
      callerTheme: callerTheme,
      barrierColor: callerTheme.brightness == Brightness.dark
          ? Colors.black.withValues(alpha: 0.45)
          : Colors.black.withValues(alpha: 0.24),
      barrierDismissible: barrierDismissible,
      barrierLabel: barrierDismissible ? localized('关闭') : null,
      settings: routeSettings,
      builder: builder,
    ),
  );
}

class _AppleDialogRoute<T> extends PopupRoute<T>
    with prism.AlertMotionRouteMixin<T>, prism.AlertHostRoute<T> {
  _AppleDialogRoute({
    required this.callerTheme,
    required this.barrierColor,
    required this.barrierDismissible,
    required this.barrierLabel,
    required this.builder,
    super.settings,
  });

  final ThemeData callerTheme;

  @override
  final Color barrierColor;

  @override
  final bool barrierDismissible;

  @override
  final String? barrierLabel;

  final WidgetBuilder builder;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return Theme(
      data: callerTheme,
      child: PrismWidgetScope(
        child: Semantics(
          scopesRoute: true,
          explicitChildNodes: true,
          child: SafeArea(
            child: Builder(builder: builder),
          ),
        ),
      ),
    );
  }
}

/// Semantic definition for an [AppleAlertDialog] action pill button.
class AppleDialogAction {
  const AppleDialogAction({
    this.key,
    required this.label,
    required this.onPressed,
    this.isDefault = false,
    this.destructive = false,
    this.enabled = true,
  });

  final Key? key;
  final String label;
  final VoidCallback? onPressed;
  final bool isDefault;
  final bool destructive;
  final bool enabled;
}

/// FlClash / iOS 27 superellipse alert dialog with full-width pill action
/// buttons and optional [prism.LiquidGlass] translucency.
class AppleAlertDialog extends StatelessWidget {
  const AppleAlertDialog({
    super.key,
    this.icon,
    this.title,
    this.titleText,
    this.trailing,
    this.content,
    this.actions,
    this.dialogActions,
    this.destructive = false,
    this.maxWidth = 360,
    this.contentPadding,
    this.scrollable = false,
  });

  final Widget? icon;
  final Widget? title;
  final String? titleText;
  final Widget? trailing;
  final Widget? content;
  final List<Widget>? actions;
  final List<AppleDialogAction>? dialogActions;
  final bool destructive;
  final double maxWidth;
  final EdgeInsetsGeometry? contentPadding;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final prismScheme = prism.Theme.of(context).colorScheme;
    final glassEnabled = prism.LiquidGlassScope.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final resolvedTitle = title ??
        (titleText == null
            ? null
            : Text(
                localized(titleText!),
              ));

    final hasContent = content != null;
    final resolvedContentPadding = contentPadding ??
        EdgeInsets.fromLTRB(22, resolvedTitle == null ? 22 : 10, 22, 18);

    final effectiveActions = _buildActionWidgets(context, theme);

    final column = IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (icon != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
              child: IconTheme(
                data: IconThemeData(size: 32, color: scheme.primary),
                child: Center(child: icon),
              ),
            ),
          if (resolvedTitle != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                24,
                icon == null ? 22 : 12,
                24,
                hasContent ? 0 : 18,
              ),
              child: DefaultTextStyle(
                style: (theme.textTheme.titleMedium ??
                        const TextStyle(fontSize: 18))
                    .copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
                child: trailing == null
                    ? resolvedTitle
                    : Row(
                        children: [
                          Expanded(child: resolvedTitle),
                          trailing!,
                        ],
                      ),
              ),
            ),
          if (hasContent)
            Flexible(
              child: Padding(
                padding: resolvedContentPadding,
                child: DefaultTextStyle(
                  style: (theme.textTheme.bodyMedium ??
                          const TextStyle(fontSize: 14.5))
                      .copyWith(color: scheme.onSurfaceVariant),
                  child: SingleChildScrollView(child: content),
                ),
              ),
            ),
          if (effectiveActions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: _AppleAlertActionsLayout(children: effectiveActions),
            ),
        ],
      ),
    );

    const radius = prism.AppCorner.alert;
    final shadows = prism.menuShadows(prismScheme);

    Widget surface;
    if (glassEnabled) {
      final rim = prism.LiquidGlassRim.alert(prismScheme);
      surface = CustomPaint(
        foregroundPainter: _RimPainter(rim: rim, radius: radius),
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.alert(prismScheme),
          borderRadius: BorderRadius.circular(radius),
          shadows: shadows,
          steadyFrost: true,
          child: ClipPath(
            clipper: const ShapeBorderClipper(
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.all(Radius.circular(radius)),
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: column,
            ),
          ),
        ),
      );
    } else {
      surface = Container(
        decoration: ShapeDecoration(
          color:
              prism.SurfaceLevel.floatingOf(prismScheme).colorOf(prismScheme),
          shape: prism.AppShape.all(radius).copyWith(
            side: BorderSide(
              color:
                  scheme.outlineVariant.withValues(alpha: dark ? 0.55 : 0.72),
              width: 0.7,
            ),
          ),
          shadows: shadows,
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: column,
        ),
      );
    }

    return AnimatedPadding(
      padding: MediaQuery.viewInsetsOf(context) +
          const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
      duration: Duration.zero,
      child: MediaQuery.removeViewInsets(
        removeLeft: true,
        removeTop: true,
        removeRight: true,
        removeBottom: true,
        context: context,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: 280, maxWidth: maxWidth),
            child: prism.ElasticPress(
              enabled: !disableAnimations,
              pullPastEdges: true,
              maxGrowth: 4,
              maxPull: 3,
              child: surface,
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildActionWidgets(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final tonalFill = scheme.onSurface.withValues(alpha: dark ? 0.11 : 0.07);

    if (dialogActions != null && dialogActions!.isNotEmpty) {
      return [
        for (final action in dialogActions!)
          _AppleDialogPillButton(
            key: action.key,
            label: localized(action.label),
            onPressed: action.enabled ? action.onPressed : null,
            background: action.destructive
                ? scheme.error
                : action.isDefault
                    ? scheme.primary
                    : tonalFill,
            foreground: action.destructive
                ? scheme.onError
                : action.isDefault
                    ? scheme.onPrimary
                    : scheme.onSurface,
            emphasized: action.isDefault || action.destructive,
          ),
      ];
    }

    final rawActions = actions ?? const <Widget>[];
    if (rawActions.isEmpty) return const [];

    return [
      for (var i = 0; i < rawActions.length; i++)
        _styleActionWidget(
          context,
          theme,
          rawActions[i],
          isLast: i == rawActions.length - 1,
          tonalFill: tonalFill,
        ),
    ];
  }

  Widget _styleActionWidget(
    BuildContext context,
    ThemeData theme,
    Widget action, {
    required bool isLast,
    required Color tonalFill,
  }) {
    final scheme = theme.colorScheme;
    final filledBg = destructive && isLast ? scheme.error : scheme.primary;
    final filledFg = destructive && isLast ? scheme.onError : scheme.onPrimary;

    return Theme(
      data: theme.copyWith(
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: filledBg,
            foregroundColor: filledFg,
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: const StadiumBorder(),
            textStyle: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            backgroundColor: tonalFill,
            foregroundColor:
                destructive && isLast ? scheme.error : scheme.onSurface,
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: const StadiumBorder(),
            textStyle: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            backgroundColor: tonalFill,
            foregroundColor: scheme.onSurface,
            side: BorderSide.none,
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: const StadiumBorder(),
            textStyle: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
      child: ApplePress(child: action),
    );
  }
}

class _AppleDialogPillButton extends StatelessWidget {
  const _AppleDialogPillButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.background,
    required this.foreground,
    required this.emphasized,
  });

  final String label;
  final VoidCallback? onPressed;
  final Color background;
  final Color foreground;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    return ApplePress(
      enabled: onPressed != null,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          backgroundColor: background,
          foregroundColor: foreground,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          shape: const StadiumBorder(),
          textStyle: TextStyle(
            fontSize: 15.5,
            fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

/// Lays out two short alert actions side by side and stacks >2 or long labels
/// cleanly in full-width pills while supporting [IntrinsicWidth] measurement.
class _AppleAlertActionsLayout extends MultiChildRenderObjectWidget {
  const _AppleAlertActionsLayout({required super.children});

  @override
  _RenderAppleAlertActions createRenderObject(BuildContext context) =>
      _RenderAppleAlertActions(textDirection: Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAppleAlertActions renderObject,
  ) {
    renderObject.textDirection = Directionality.of(context);
  }
}

class _AppleAlertActionsParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderAppleAlertActions extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _AppleAlertActionsParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox,
            _AppleAlertActionsParentData> {
  _RenderAppleAlertActions({required TextDirection textDirection})
      : _textDirection = textDirection;

  static const _gap = 8.0;

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _AppleAlertActionsParentData) {
      child.parentData = _AppleAlertActionsParentData();
    }
  }

  bool _sideBySide(List<RenderBox> children, double width) =>
      children.length == 2 &&
      children.every(
        (child) =>
            child.getMaxIntrinsicWidth(double.infinity) <= (width - _gap) / 2,
      );

  double _childWidth(bool sideBySide, double width) =>
      sideBySide ? math.max(0.0, (width - _gap) / 2) : width;

  double _widest(double Function(RenderBox child) widthOf) =>
      getChildrenAsList().map(widthOf).fold(0.0, math.max);

  double _heightFor(
    double width,
    double Function(RenderBox child, double width) heightOf,
  ) {
    final children = getChildrenAsList();
    if (children.isEmpty) return 0;
    final resolvedWidth = width.isFinite
        ? width
        : _widest((c) => c.getMaxIntrinsicWidth(double.infinity));
    final sideBySide = _sideBySide(children, resolvedWidth);
    final childWidth = _childWidth(sideBySide, resolvedWidth);
    final heights = children.map((child) => heightOf(child, childWidth));
    return sideBySide
        ? heights.reduce(math.max)
        : heights.reduce((a, b) => a + b) + _gap * (children.length - 1);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _widest((child) => child.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) {
    final children = getChildrenAsList();
    final widest = _widest((child) => child.getMaxIntrinsicWidth(height));
    if (children.length == 2) {
      return widest * 2 + _gap;
    }
    return widest;
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _heightFor(width, (child, w) => child.getMinIntrinsicHeight(w));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _heightFor(width, (child, w) => child.getMaxIntrinsicHeight(w));

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, ChildLayoutHelper.dryLayoutChild);

  @override
  void performLayout() {
    size = _layout(constraints, ChildLayoutHelper.layoutChild, place: true);
  }

  Size _layout(
    BoxConstraints constraints,
    ChildLayouter layoutChild, {
    bool place = false,
  }) {
    final children = getChildrenAsList();
    if (children.isEmpty) {
      return constraints.constrain(Size.zero);
    }
    final widest = _widest((c) => c.getMaxIntrinsicWidth(double.infinity));
    final width = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : (children.length == 2 ? widest * 2 + _gap : widest);
    final sideBySide = _sideBySide(children, width);
    final childConstraints = BoxConstraints.tightFor(
      width: _childWidth(sideBySide, width),
    );
    final sizes = [
      for (final child in children) layoutChild(child, childConstraints),
    ];
    final height = sideBySide
        ? math.max(sizes.first.height, sizes.last.height)
        : sizes.fold(0.0, (sum, s) => sum + s.height) +
            _gap * (sizes.length - 1);
    if (place) {
      final rtl = _textDirection == TextDirection.rtl;
      var y = 0.0;
      // When stacked, place the primary/last action on top and cancel at the
      // bottom (matching iOS / FlClash alerts).
      for (var step = 1; step <= children.length; step++) {
        final index = sideBySide ? step - 1 : step % children.length;
        final childSize = sizes[index];
        final parentData =
            children[index].parentData! as _AppleAlertActionsParentData;
        if (sideBySide) {
          final atLeft = (index == 0) != rtl;
          parentData.offset = Offset(
            atLeft ? 0 : width - childSize.width,
            (height - childSize.height) / 2,
          );
        } else {
          parentData.offset = Offset(0, y);
          y += childSize.height + _gap;
        }
      }
    }
    return constraints.constrain(Size(width, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// Presents an Apple/FlClash superellipse modal bottom sheet with grab handle.
Future<T?> showAppleBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  bool isDismissible = true,
  bool enableDrag = true,
  bool showGrabHandle = true,
  Color? backgroundColor,
  RouteSettings? routeSettings,
}) {
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    showDragHandle: false,
    routeSettings: routeSettings,
    backgroundColor: backgroundColor ?? theme.bottomSheetTheme.backgroundColor,
    barrierColor: Colors.black.withValues(alpha: dark ? 0.45 : 0.25),
    shape: const RoundedSuperellipseBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(34)),
    ),
    clipBehavior: Clip.antiAlias,
    builder: (sheetContext) {
      if (!showGrabHandle) {
        return builder(sheetContext);
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          Container(
            width: 36,
            height: 4.5,
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurfaceVariant
                  .withValues(alpha: dark ? 0.42 : 0.3),
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          const SizedBox(height: 4),
          Flexible(child: builder(sheetContext)),
        ],
      );
    },
  );
}

/// Wraps `prism_ui`'s iOS 27 elastic/glass [prism.Switch].
class AppleSwitch extends StatelessWidget {
  const AppleSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final materialTheme = Theme.of(context);
    final materialIcons = IconTheme.of(context);
    final dark = materialTheme.brightness == Brightness.dark;
    final basePrism = prismThemeFromMaterial(materialTheme);
    final scheme = basePrism.colorScheme;
    final trackOff = Color.alphaBlend(
      (dark ? Colors.white : Colors.black)
          .withValues(alpha: dark ? 0.18 : 0.14),
      scheme.surface,
    );
    final thumbOff = dark ? const Color(0xFFEAEAE6) : Colors.white;
    return prism.Theme(
      data: basePrism.copyWith(
        colorScheme: scheme.copyWith(
          surfaceContainerHighest: trackOff,
          outline: thumbOff,
        ),
      ),
      child: IconTheme(
        data: materialIcons,
        child: prism.Switch(
          value: value,
          onChanged: onChanged,
          semanticLabel: semanticLabel,
        ),
      ),
    );
  }
}

/// Drop-in Apple/FlClash replacement for [SwitchListTile] using [AppleSwitch].
class AppleSwitchListTile extends StatelessWidget {
  const AppleSwitchListTile({
    super.key,
    required this.value,
    required this.onChanged,
    this.title,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    this.dense = false,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget? title;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: dense,
      contentPadding: contentPadding,
      leading: secondary,
      title: title,
      subtitle: subtitle,
      trailing: AppleSwitch(
        value: value,
        onChanged: onChanged,
      ),
      onTap: onChanged == null ? null : () => onChanged!(!value),
    );
  }
}

/// Wraps `prism_ui`'s iOS 27 sliding pill [prism.SegmentedControl].
class AppleSegmentedControl<T> extends StatelessWidget {
  const AppleSegmentedControl({
    super.key,
    required this.segments,
    required this.value,
    required this.onChanged,
  });

  final List<(T, String)> segments;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final materialTheme = Theme.of(context);
    final materialIcons = IconTheme.of(context);
    final dark = materialTheme.brightness == Brightness.dark;
    final basePrism = prismThemeFromMaterial(materialTheme);
    final scheme = basePrism.colorScheme;
    final trackColor = Color.alphaBlend(
      (dark ? Colors.white : Colors.black)
          .withValues(alpha: dark ? 0.10 : 0.06),
      scheme.surface,
    );
    return prism.Theme(
      data: basePrism.copyWith(
        colorScheme: scheme.copyWith(surfaceContainerHighest: trackColor),
      ),
      child: IconTheme(
        data: materialIcons,
        child: prism.SurfaceScope(
          level: prism.SurfaceLevel.block,
          child: prism.SegmentedControl<T>(
            segments: [
              for (final (segmentValue, label) in segments)
                (segmentValue, localized(label)),
            ],
            value: value,
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }
}

class _RimPainter extends CustomPainter {
  const _RimPainter({required this.rim, required this.radius});

  final prism.LiquidGlassRim rim;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    rim.paintLine(canvas, Offset.zero & size, radius);
  }

  @override
  bool shouldRepaint(covariant _RimPainter oldDelegate) =>
      oldDelegate.rim != rim || oldDelegate.radius != radius;
}
