import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../localization/localized_widgets.dart';
import 'prism_bridge.dart';

class ContextMenuAction<T> {
  const ContextMenuAction({
    required this.value,
    required this.label,
    required this.icon,
    this.destructive = false,
  });

  final T value;
  final String label;
  final IconData icon;

  /// Shown in red, after a separator (e.g. delete).
  final bool destructive;
}

/// The global rectangle of the widget that owns [context], used to anchor a
/// context menu to the long-pressed item.
Rect globalRectOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// iOS-style context menu: the screen blurs, [preview] lifts at [anchor],
/// and the actions appear below it (above it when there is no room).
Future<T?> showContextMenu<T>({
  required BuildContext context,
  required Rect anchor,
  required Widget preview,
  required List<ContextMenuAction<T>> actions,
}) {
  final callerTheme = Theme.of(context);
  return Navigator.of(context, rootNavigator: true).push<T>(
    _ContextMenuRoute<T>(
      anchor: anchor,
      preview: preview,
      actions: actions,
      callerTheme: callerTheme,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _ContextMenuRoute<T> extends PopupRoute<T> {
  _ContextMenuRoute({
    required this.anchor,
    required this.preview,
    required this.actions,
    required this.callerTheme,
    required this.barrierLabel,
  });

  final Rect anchor;
  final Widget preview;
  final List<ContextMenuAction<T>> actions;
  final ThemeData callerTheme;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 260);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 170);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final dark = callerTheme.brightness == Brightness.dark;
    final fade = disableAnimations
        ? kAlwaysCompleteAnimation
        : CurvedAnimation(parent: animation, curve: Curves.easeOut);
    final pop = disableAnimations
        ? kAlwaysCompleteAnimation
        : CurvedAnimation(
            parent: animation,
            curve: const Cubic(0.34, 1.32, 0.64, 1),
            reverseCurve: Curves.easeIn,
          );
    return Theme(
      data: callerTheme,
      child: PrismWidgetScope(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // The blur is static while the menu is open, so it is only computed
            // during the short fade.
            FadeTransition(
              opacity: fade,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.pop(context),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: dark ? 0.35 : 0.14),
                  ),
                ),
              ),
            ),
            CustomMultiChildLayout(
              delegate: _ContextMenuLayout(
                anchor: anchor,
                padding: MediaQuery.paddingOf(context),
              ),
              children: [
                LayoutId(
                  id: _Slot.preview,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.97, end: 1).animate(pop),
                    child: FadeTransition(
                      opacity: fade,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(22),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black
                                    .withValues(alpha: dark ? 0.45 : 0.16),
                                blurRadius: 24,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: preview,
                        ),
                      ),
                    ),
                  ),
                ),
                LayoutId(
                  id: _Slot.menu,
                  child: FadeTransition(
                    opacity: fade,
                    child: ScaleTransition(
                      alignment: Alignment.topLeft,
                      scale: Tween<double>(begin: 0.85, end: 1).animate(pop),
                      child: prism.ElasticPress(
                        enabled: !disableAnimations,
                        child: _ContextMenuPanel<T>(actions: actions),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _Slot { preview, menu }

class _ContextMenuLayout extends MultiChildLayoutDelegate {
  _ContextMenuLayout({required this.anchor, required this.padding});

  final Rect anchor;
  final EdgeInsets padding;

  static const _margin = 16.0;
  static const _gap = 10.0;

  @override
  void performLayout(Size size) {
    final available = size.width - _margin * 2;
    // Narrow grid cards get a wider preview so the details fit.
    final previewWidth = math.min(math.max(anchor.width, 300.0), available);
    final previewSize = layoutChild(
      _Slot.preview,
      BoxConstraints.tightFor(width: previewWidth),
    );
    final menuSize = layoutChild(
      _Slot.menu,
      BoxConstraints.tightFor(width: math.min(256.0, available)),
    );
    final top = padding.top + 8;
    final bottom = size.height - padding.bottom - 8;
    final total = previewSize.height + _gap + menuSize.height;
    final previewLeft = anchor.left
        .clamp(_margin, math.max(_margin, size.width - _margin - previewWidth))
        .toDouble();
    var previewTop = anchor.top;
    if (previewTop + total > bottom) previewTop = bottom - total;
    if (previewTop < top) previewTop = top;
    positionChild(_Slot.preview, Offset(previewLeft, previewTop));
    final menuLeft = previewLeft
        .clamp(
            _margin, math.max(_margin, size.width - _margin - menuSize.width))
        .toDouble();
    positionChild(
      _Slot.menu,
      Offset(menuLeft, previewTop + previewSize.height + _gap),
    );
  }

  @override
  bool shouldRelayout(_ContextMenuLayout oldDelegate) =>
      oldDelegate.anchor != anchor || oldDelegate.padding != padding;
}

class _ContextMenuPanel<T> extends StatelessWidget {
  const _ContextMenuPanel({required this.actions});

  final List<ContextMenuAction<T>> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final prismScheme = prism.Theme.of(context).colorScheme;
    final glassEnabled = prism.LiquidGlassScope.of(context);
    final shadows = prism.menuShadows(prismScheme);
    final rows = <Widget>[];
    for (var index = 0; index < actions.length; index++) {
      final action = actions[index];
      if (index > 0) {
        // iOS separates destructive actions with a thicker gap.
        rows.add(
          action.destructive
              ? Container(
                  height: 7,
                  color: theme.colorScheme.onSurface
                      .withValues(alpha: dark ? 0.12 : 0.06),
                )
              : Divider(
                  height: 1,
                  indent: 48,
                  color: theme.colorScheme.outlineVariant
                      .withValues(alpha: dark ? 0.45 : 0.6),
                ),
        );
      }
      final color = action.destructive
          ? theme.colorScheme.error
          : theme.colorScheme.onSurface;
      rows.add(
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('context-menu-${action.value}'),
            borderRadius: BorderRadius.circular(14),
            hoverColor: action.destructive
                ? theme.colorScheme.error.withValues(alpha: 0.08)
                : theme.colorScheme.onSurface.withValues(alpha: 0.06),
            highlightColor: theme.colorScheme.onSurface.withValues(alpha: 0.08),
            onTap: () => Navigator.pop(context, action.value),
            child: SizedBox(
              height: 48,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    Icon(action.icon, size: 20, color: color),
                    const SizedBox(width: 12),
                    Expanded(
                      child: LText(
                        action.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w500,
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    const radius = prism.AppCorner.listGroup;
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      child: Column(mainAxisSize: MainAxisSize.min, children: rows),
    );

    if (glassEnabled) {
      final rim = prism.LiquidGlassRim.menu(prismScheme);
      return CustomPaint(
        foregroundPainter: _ContextMenuRimPainter(rim: rim, radius: radius),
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
            child: body,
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
      child: body,
    );
  }
}

class _ContextMenuRimPainter extends CustomPainter {
  const _ContextMenuRimPainter({required this.rim, required this.radius});

  final prism.LiquidGlassRim rim;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    rim.paintLine(canvas, Offset.zero & size, radius);
  }

  @override
  bool shouldRepaint(covariant _ContextMenuRimPainter oldDelegate) =>
      oldDelegate.rim != rim || oldDelegate.radius != radius;
}
