import 'dart:ui';

import 'package:flutter/material.dart';

/// Tint, rim and shadow shared by the "liquid glass" surfaces.
class GlassStyle {
  const GlassStyle._(this.tint, this.rim, this.highlight, this.shadow);

  factory GlassStyle.of(BuildContext context, {double opacity = 0.7}) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final surface = theme.colorScheme.surface;
    return GlassStyle._(
      surface.withValues(alpha: opacity),
      // Hairline outline like Claude's round buttons: dark on light
      // surfaces, a faint highlight on dark ones.
      dark
          ? Colors.white.withValues(alpha: 0.12)
          : Colors.black.withValues(alpha: 0.07),
      Colors.white.withValues(alpha: dark ? 0.06 : 0.35),
      Colors.black.withValues(alpha: dark ? 0.38 : 0.10),
    );
  }

  final Color tint;
  final Color rim;
  final Color highlight;
  final Color shadow;
}

/// A translucent, blurred panel with a light rim and a soft drop shadow.
///
/// [blur] is the expensive part: a backdrop filter re-blurs whatever is
/// behind it on every frame while content scrolls. It is off by default;
/// a nearly opaque tint looks almost the same and costs nothing.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(24)),
    this.blur = false,
    this.opacity,
    this.padding = EdgeInsets.zero,
    this.shadow = true,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final bool blur;

  /// Tint opacity; defaults to 0.7 with blur and 0.9 without.
  final double? opacity;
  final EdgeInsetsGeometry padding;
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final style =
        GlassStyle.of(context, opacity: opacity ?? (blur ? 0.7 : 0.9));
    Widget body = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(style.highlight, style.tint),
            style.tint,
          ],
        ),
        border: Border.all(color: style.rim, width: 0.8),
      ),
      child: Padding(padding: padding, child: child),
    );
    if (blur) {
      body = BackdropFilter(
        // Blur plus a saturation boost: colours behind the glass stay vivid
        // instead of turning grey.
        filter: ImageFilter.compose(
          outer: const ColorFilter.matrix(_saturate),
          inner: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        ),
        child: body,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: shadow
            ? [
                BoxShadow(
                  color: style.shadow,
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: ClipRRect(borderRadius: borderRadius, child: body),
    );
  }
}

// Saturation 1.6 colour matrix.
const _saturate = <double>[
  1.4748, -0.4272, -0.0476, 0, 0, //
  -0.1252, 1.1728, -0.0476, 0, 0, //
  -0.1252, -0.4272, 1.5524, 0, 0, //
  0, 0, 0, 1, 0,
];

/// Round glass button for top bars.
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.tooltip,
    this.size = 40,
  });

  final Widget icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;

  @override
  Widget build(BuildContext context) {
    final button = PressScale(
      child: GlassSurface(
        borderRadius: BorderRadius.circular(size / 2),
        child: SizedBox.square(
          dimension: size,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: IconTheme.merge(
                data: const IconThemeData(size: 21),
                child: Center(child: icon),
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// Shrinks its child slightly while pressed, like iOS controls. It only
/// listens to pointers, so taps and long presses still reach the child.
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.child, this.scale = 0.96});

  final Widget child;
  final double scale;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _pressed = false;

  void _set(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: AnimatedScale(
          scale: _pressed ? widget.scale : 1,
          duration: Duration(milliseconds: _pressed ? 90 : 220),
          curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
          child: widget.child,
        ),
      );
}
