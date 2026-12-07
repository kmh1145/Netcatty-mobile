import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

/// Cropped bottom strip of [AppearanceMiniScreen], used as an option thumbnail.
class AppearanceOptionThumb extends StatelessWidget {
  const AppearanceOptionThumb({super.key, required this.screen});

  static const Size _screenSize = Size(96, 128);
  static const double _shownHeight = 66;
  static const double _height = 30;

  final Widget screen;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: _height,
      width: _height * _screenSize.width / _shownHeight,
      child: ClipRSuperellipse(
        borderRadius: prism.AppRadius.sm,
        child: FittedBox(
          child: SizedBox(
            width: _screenSize.width,
            height: _shownHeight,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.bottomCenter,
                minHeight: _screenSize.height,
                maxHeight: _screenSize.height,
                child: screen,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PrismColorSchemeTween extends Tween<prism.ColorScheme> {
  _PrismColorSchemeTween({super.end});

  @override
  prism.ColorScheme lerp(double t) => prism.ColorScheme.lerp(begin!, end!, t);
}

/// Interactive phone-shaped live preview of the current appearance settings.
/// Tapping any destination in its mini navigation bar previews the active tab
/// animation (`fade` or `slide`), and changing `tabAnimation` triggers a demo.
class AppearanceLivePreview extends StatefulWidget {
  const AppearanceLivePreview({
    super.key,
    required this.colorScheme,
    required this.floatingNavigationBar,
    required this.tabAnimation,
    required this.liquidGlassEnabled,
  });

  final prism.ColorScheme colorScheme;
  final bool floatingNavigationBar;
  final String tabAnimation;
  final bool liquidGlassEnabled;

  @override
  State<AppearanceLivePreview> createState() => _AppearanceLivePreviewState();
}

class _AppearanceLivePreviewState extends State<AppearanceLivePreview>
    with SingleTickerProviderStateMixin {
  static const double _phoneWidth = 168;
  static const _switchDuration = Duration(milliseconds: 280);
  static const _fadeDuration = Duration(milliseconds: 220);
  static const _slideDuration = Duration(milliseconds: 300);

  late final AnimationController _slide = AnimationController(
    vsync: this,
    duration: _slideDuration,
  );
  late final CurvedAnimation _slideCurve = CurvedAnimation(
    parent: _slide,
    curve: Curves.easeOut,
  );
  int _selected = 0;
  int? _previous;

  @override
  void didUpdateWidget(covariant AppearanceLivePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabAnimation != widget.tabAnimation) {
      _select((_selected + 1) % AppearanceMiniScreen.destinationCount);
    }
  }

  Future<void> _select(int index) async {
    if (index == _selected) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() {
        _previous = null;
        _selected = index;
      });
      return;
    }
    final fade = widget.tabAnimation != 'slide';
    _slide.duration = fade ? _fadeDuration : _slideDuration;
    _slideCurve.curve = fade ? Curves.easeOutCubic : Curves.easeOut;
    setState(() {
      _previous = _selected;
      _selected = index;
    });
    await _slide.forward(from: 0).orCancel.catchError((_) {});
    if (mounted && _selected == index) {
      setState(() => _previous = null);
    }
  }

  @override
  void dispose() {
    _slideCurve.dispose();
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final corner = prism.AppCorner.fit(_phoneWidth);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(20),
      ),
      child: SizedBox(
        width: _phoneWidth,
        child: AspectRatio(
          aspectRatio: 9 / 17,
          child: ClipRSuperellipse(
            borderRadius: prism.AppRadius.all(corner),
            child: TweenAnimationBuilder<prism.ColorScheme>(
              tween: _PrismColorSchemeTween(end: widget.colorScheme),
              duration: disableAnimations ? Duration.zero : _switchDuration,
              builder: (_, animatedScheme, __) => AnimatedSwitcher(
                duration: disableAnimations ? Duration.zero : _switchDuration,
                child: AnimatedBuilder(
                  key: ValueKey(
                    (widget.floatingNavigationBar, widget.liquidGlassEnabled),
                  ),
                  animation: _slideCurve,
                  builder: (_, __) => AppearanceMiniScreen(
                    colorScheme: animatedScheme,
                    floatingBar: widget.floatingNavigationBar,
                    liquidGlass: widget.liquidGlassEnabled,
                    selected: _selected,
                    previous: _previous,
                    progress: _previous == null ? 1 : _slideCurve.value,
                    tabAnimation: widget.tabAnimation,
                    onSelect: _select,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _MiniPage { vault, terminal, files, settings }

/// A phone-shaped sketch drawn in [colorScheme], optionally caught [progress]
/// of the way through a tab transition from [previous] to [selected].
class AppearanceMiniScreen extends StatelessWidget {
  const AppearanceMiniScreen({
    super.key,
    required this.colorScheme,
    required this.floatingBar,
    this.liquidGlass = false,
    this.selected = 0,
    this.previous,
    this.progress = 1,
    this.tabAnimation = 'fade',
    this.onSelect,
  });

  static const int destinationCount = 4;

  final prism.ColorScheme colorScheme;
  final bool floatingBar;
  final bool liquidGlass;
  final int selected;
  final int? previous;
  final double progress;
  final String tabAnimation;
  final ValueChanged<int>? onSelect;

  @override
  Widget build(BuildContext context) {
    final sketch = SizedBox.expand(
      child: CustomPaint(
        painter: _MiniScreenPainter(
          colorScheme: colorScheme,
          floatingBar: floatingBar,
          liquidGlass: liquidGlass,
          selected: selected,
          previous: previous,
          progress: progress,
          tabAnimation: tabAnimation,
        ),
      ),
    );
    final callback = onSelect;
    if (callback == null) return sketch;
    return LayoutBuilder(
      builder: (_, constraints) {
        final geometry = _MiniGeometry(
          constraints.biggest,
          floatingBar: floatingBar,
        );
        return Stack(
          children: [
            sketch,
            Positioned.fromRect(
              rect: geometry.bar,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < destinationCount; i++)
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => callback(i),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MiniGeometry {
  _MiniGeometry(this.size, {required bool floatingBar})
      : unit = size.width / 20 {
    margin = unit * 1.5;
    final barHeight = floatingBar ? unit * 3.2 : unit * 3.6;
    pageBottom = floatingBar ? 0 : barHeight;
    bar = floatingBar
        ? Rect.fromLTWH(
            margin,
            size.height - margin - barHeight,
            size.width - margin * 2,
            barHeight,
          )
        : Rect.fromLTWH(0, size.height - barHeight, size.width, barHeight);
  }

  final Size size;
  final double unit;
  late final double margin;
  late final double pageBottom;
  late final Rect bar;
}

class _MiniScreenPainter extends CustomPainter {
  const _MiniScreenPainter({
    required this.colorScheme,
    required this.floatingBar,
    required this.liquidGlass,
    required this.selected,
    required this.previous,
    required this.progress,
    required this.tabAnimation,
  });

  final prism.ColorScheme colorScheme;
  final bool floatingBar;
  final bool liquidGlass;
  final int selected;
  final int? previous;
  final double progress;
  final String tabAnimation;

  bool get _glass => floatingBar && liquidGlass;

  static _MiniPage _pageOf(int index) =>
      _MiniPage.values[index % _MiniPage.values.length];

  static void _fill(
    Canvas canvas,
    Rect rect,
    Color color,
    ShapeBorder shape, {
    List<BoxShadow>? shadows,
    MaskFilter? blur,
  }) {
    if (blur != null) {
      shape.paintInterior(
        canvas,
        rect,
        Paint()
          ..color = color
          ..maskFilter = blur,
      );
      return;
    }
    ShapeDecoration(color: color, shape: shape, shadows: shadows)
        .createBoxPainter(() {})
        .paint(canvas, rect.topLeft, ImageConfiguration(size: rect.size));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final geometry = _MiniGeometry(size, floatingBar: floatingBar);
    _paintPages(canvas, geometry);
    final unit = geometry.unit;
    final dock =
        prism.SurfaceLevel.floatingOf(colorScheme).colorOf(colorScheme);
    final shadow = BoxShadow(
      color: colorScheme.shadow.withValues(alpha: 0.12),
      blurRadius: unit,
      offset: Offset(0, unit * 0.3),
    );
    if (_glass) {
      _paintGlassBar(canvas, geometry, shadow);
    } else if (floatingBar) {
      _fill(canvas, geometry.bar, dock, prism.AppShape.full, shadows: [shadow]);
    } else {
      canvas.drawRect(geometry.bar, Paint()..color = dock);
    }
    _paintDestinations(canvas, geometry.bar, unit);
  }

  void _paintPages(
    Canvas canvas,
    _MiniGeometry geometry, {
    MaskFilter? blur,
  }) {
    final size = geometry.size;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = prism.SurfaceLevel.page.colorOf(colorScheme),
    );
    canvas.save();
    canvas.clipRect(Offset.zero & size, doAntiAlias: false);
    final previous = this.previous;
    if (previous == null) {
      _paintPage(canvas, geometry, selected, 0, blur: blur);
    } else if (tabAnimation != 'slide') {
      _paintPage(
        canvas,
        geometry,
        previous,
        0,
        opacity: 1 - progress,
        blur: blur,
      );
      _paintPage(
        canvas,
        geometry,
        selected,
        0,
        opacity: progress,
        blur: blur,
      );
    } else {
      final direction = previous > selected ? -1 : 1;
      _paintPage(
        canvas,
        geometry,
        previous,
        -direction * size.width * progress,
        blur: blur,
      );
      _paintPage(
        canvas,
        geometry,
        selected,
        direction * size.width * (1 - progress),
        blur: blur,
      );
    }
    canvas.restore();
  }

  void _paintGlassBar(
    Canvas canvas,
    _MiniGeometry geometry,
    BoxShadow shadow,
  ) {
    final bar = geometry.bar;
    final unit = geometry.unit;
    final path = prism.AppShape.full.getOuterPath(bar);
    final style = prism.LiquidGlassStyle.pill(colorScheme);
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(bar.inflate(unit * 3))
          ..addPath(path, Offset.zero),
      );
    prism.AppShape.full.paintInterior(
      canvas,
      bar.shift(shadow.offset),
      shadow.toPaint(),
    );
    canvas
      ..restore()
      ..save()
      ..clipPath(path);
    _paintPages(
      canvas,
      geometry,
      blur: MaskFilter.blur(BlurStyle.normal, unit * 0.4),
    );
    final rimWidth = unit * 0.15;
    canvas
      ..drawPath(path, Paint()..color = style.tint)
      ..drawPath(
        prism.AppShape.full.getOuterPath(bar.deflate(rimWidth / 2)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = rimWidth
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: style.rim),
              Colors.white.withValues(alpha: style.rim * 0.15),
              Colors.white.withValues(alpha: style.rim * 0.5),
            ],
          ).createShader(bar),
      )
      ..restore();
  }

  void _paintPage(
    Canvas canvas,
    _MiniGeometry geometry,
    int index,
    double offset, {
    double opacity = 1,
    MaskFilter? blur,
  }) {
    final alpha = (opacity.clamp(0.0, 1.0) * 255).round();
    if (alpha == 0) return;
    final size = geometry.size;
    final margin = geometry.margin;
    final content = Rect.fromLTRB(
      offset + margin,
      margin,
      offset + size.width - margin,
      size.height - geometry.pageBottom,
    );
    if (alpha < 255) {
      canvas.saveLayer(null, Paint()..color = Color.fromARGB(alpha, 0, 0, 0));
    } else {
      canvas.save();
    }
    canvas.clipRect(content, doAntiAlias: false);
    _PageSketch(
      canvas,
      colorScheme,
      geometry.unit,
      content,
      blur: blur,
    ).paint(_pageOf(index));
    canvas.restore();
  }

  void _paintDestinations(Canvas canvas, Rect bar, double unit) {
    final cell = bar.width / AppearanceMiniScreen.destinationCount;
    final dark = colorScheme.brightness == Brightness.dark;
    final indicator = _glass
        ? colorScheme.onSurface.withValues(alpha: dark ? 0.14 : 0.08)
        : prism.SurfaceLevel.floatingOf(colorScheme).next.colorOf(colorScheme);
    for (var i = 0; i < AppearanceMiniScreen.destinationCount; i++) {
      final center = Offset(bar.left + cell * i + cell / 2, bar.center.dy);
      final icon = center.translate(0, -unit * 0.4);
      final isSelected = i == selected;
      if (isSelected) {
        _fill(
          canvas,
          floatingBar
              ? Rect.fromCenter(
                  center: center,
                  width: cell - unit * 0.5,
                  height: bar.height - unit * 0.5,
                )
              : Rect.fromCenter(
                  center: icon,
                  width: unit * 2.8,
                  height: unit * 1.5,
                ),
          indicator,
          prism.AppShape.full,
        );
      }
      final ink =
          isSelected ? colorScheme.primary : colorScheme.onSurfaceVariant;
      _fill(
        canvas,
        Rect.fromCircle(center: icon, radius: unit * 0.45),
        ink,
        prism.AppShape.circle,
      );
      _fill(
        canvas,
        Rect.fromCenter(
          center: center.translate(0, unit * 0.8),
          width: unit * 1.7,
          height: unit * 0.35,
        ),
        isSelected ? ink : ink.withValues(alpha: 0.6),
        prism.AppShape.full,
      );
    }
  }

  @override
  bool shouldRepaint(_MiniScreenPainter oldDelegate) =>
      oldDelegate.colorScheme != colorScheme ||
      oldDelegate.floatingBar != floatingBar ||
      oldDelegate.liquidGlass != liquidGlass ||
      oldDelegate.selected != selected ||
      oldDelegate.previous != previous ||
      oldDelegate.progress != progress ||
      oldDelegate.tabAnimation != tabAnimation;
}

class _PageSketch {
  _PageSketch(
    this.canvas,
    this.colorScheme,
    this.unit,
    this.content, {
    this.blur,
  })  : width = content.width / unit,
        card = prism.SurfaceLevel.card.colorOf(colorScheme),
        inset = prism.SurfaceLevel.inset.colorOf(colorScheme),
        text = colorScheme.onSurface.withValues(alpha: 0.72),
        line = colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
        faint = colorScheme.onSurfaceVariant.withValues(alpha: 0.16);

  static const double _gap = 0.6;

  final Canvas canvas;
  final prism.ColorScheme colorScheme;
  final double unit;
  final Rect content;
  final MaskFilter? blur;
  final double width;
  final Color card;
  final Color inset;
  final Color text;
  final Color line;
  final Color faint;

  void paint(_MiniPage page) {
    switch (page) {
      case _MiniPage.vault:
        _vault(_header(actions: 2));
      case _MiniPage.terminal:
        _terminal(_header(actions: 1));
      case _MiniPage.files:
        _files(_header(actions: 2));
      case _MiniPage.settings:
        _settings(_header(actions: 0));
    }
  }

  Rect _rect(double x, double y, double w, double h) => Rect.fromLTWH(
        content.left + x * unit,
        content.top + y * unit,
        w * unit,
        h * unit,
      );

  ShapeBorder _shape(double extent) =>
      prism.AppShape.all(prism.AppCorner.fit(unit * extent));

  void _block(Rect rect, Color color, {double extent = 5}) {
    _MiniScreenPainter._fill(canvas, rect, color, _shape(extent), blur: blur);
  }

  void _pill(double x, double y, double w, double h, Color color) {
    _MiniScreenPainter._fill(
      canvas,
      _rect(x, y, w, h),
      color,
      prism.AppShape.full,
      blur: blur,
    );
  }

  void _dot(double x, double y, double radius, Color color) {
    _MiniScreenPainter._fill(
      canvas,
      _rect(x - radius, y - radius, radius * 2, radius * 2),
      color,
      prism.AppShape.circle,
      blur: blur,
    );
  }

  double _header({required int actions}) {
    _pill(0, 0.45, 7, 1.1, text);
    for (var i = 0; i < actions; i++) {
      final x = width - 1 - i * 2.4;
      _dot(x, 1, 1, card);
      _dot(x, 1, 0.3, line);
    }
    return 2.8;
  }

  void _vault(double top) {
    var y = top;
    final tileWidth = (width - 0.6) / 2;
    for (var row = 0; row < 5; row++) {
      for (var col = 0; col < 2; col++) {
        final x = col * (tileWidth + 0.6);
        final rect = _rect(x, y, tileWidth, 4.4);
        _block(rect, card);
        _dot(x + 1.4, y + 1.5, 0.75,
            row == 0 && col == 0 ? colorScheme.primary : inset);
        _pill(x + 2.6, y + 1.15, tileWidth - 3.6, 0.7, line);
        _pill(x + 0.8, y + 2.9, tileWidth * 0.55, 0.55, faint);
      }
      y += 4.4 + _gap;
    }
  }

  void _terminal(double top) {
    var y = top;
    _block(_rect(0, y, width, 16), card);
    _pill(1, y + 1.1, 4.5, 0.7, colorScheme.primary);
    for (var i = 0; i < 6; i++) {
      final lineLen = 5.0 + ((i * 3) % 8);
      _pill(1, y + 2.8 + i * 1.9, math.min(lineLen, width - 2), 0.65,
          i.isEven ? line : faint);
    }
    y += 16 + _gap;
    _block(_rect(0, y, width, 4.2), card);
    for (var i = 0; i < 4; i++) {
      final keyW = (width - 3.5) / 4;
      _pill(0.8 + i * (keyW + 0.6), y + 1.2, keyW, 1.8, inset);
    }
  }

  void _files(double top) {
    var y = top;
    for (var i = 0; i < 9; i++) {
      _block(_rect(0, y, width, 2.6), card);
      _dot(1.5, y + 1.3, 0.8, inset);
      _pill(3, y + 0.6, 3 + i % 3, 0.7, line);
      _pill(3, y + 1.55, 4, 0.5, faint);
      _dot(width - 1.3, y + 1.3, 0.55, inset);
      y += 2.6 + _gap;
    }
  }

  void _settings(double top) {
    const rowHeight = 2.4;
    var y = top;
    for (final rows in [4, 7]) {
      _pill(0.8, y + 0.2, 1.6 + rows * 0.15, 0.5, faint);
      y += 1.3;
      _block(_rect(0, y, width, rows * rowHeight), card);
      for (var i = 0; i < rows; i++) {
        final row = y + i * rowHeight;
        _dot(1.3, row + rowHeight / 2, 0.45, line);
        _pill(2.6, row + 0.85, 4 + (i * 3 + rows) % 4, 0.7, line);
        if (i < rows - 1) {
          canvas.drawRect(
            _rect(2.6, row + rowHeight - 0.03, width - 3.4, 0.06),
            Paint()
              ..color = faint
              ..maskFilter = blur,
          );
        }
      }
      y += rows * rowHeight + _gap * 2;
    }
  }
}
