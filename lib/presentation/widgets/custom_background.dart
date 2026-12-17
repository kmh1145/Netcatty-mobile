import 'dart:io';

import 'package:flutter/material.dart';

import '../../domain/models/settings.dart';

Alignment resolveCustomBackgroundAlignment(String value) => switch (value) {
      'topLeft' => Alignment.topLeft,
      'topCenter' => Alignment.topCenter,
      'topRight' => Alignment.topRight,
      'centerLeft' => Alignment.centerLeft,
      'centerRight' => Alignment.centerRight,
      'bottomLeft' => Alignment.bottomLeft,
      'bottomCenter' => Alignment.bottomCenter,
      'bottomRight' => Alignment.bottomRight,
      _ => Alignment.center,
    };

bool hasCustomBackground(AppSettings settings) =>
    settings.customBackgroundEnabled &&
    settings.customBackgroundPath.trim().isNotEmpty;

bool hasGlobalCustomBackground(AppSettings settings) =>
    hasCustomBackground(settings) && settings.customBackgroundScope == 'global';

bool customBackgroundAppliesToTab(AppSettings settings, int tabIndex) =>
    hasCustomBackground(settings) &&
    (settings.customBackgroundScope == 'global' || tabIndex == 1);

class CustomBackgroundImage extends StatelessWidget {
  const CustomBackgroundImage({
    super.key,
    this.settings,
    this.enabled,
    this.path,
    this.opacity,
    this.alignment,
  }) : assert(
          settings != null || path != null,
          'Provide either settings or explicit path parameters.',
        );

  final AppSettings? settings;
  final bool? enabled;
  final String? path;
  final double? opacity;
  final String? alignment;

  @override
  Widget build(BuildContext context) {
    final s = settings;
    final isEnabled = enabled ?? (s?.customBackgroundEnabled ?? false);
    final imagePath = (path ?? s?.customBackgroundPath ?? '').trim();
    if (!isEnabled || imagePath.isEmpty) return const SizedBox.shrink();

    final effectiveOpacity =
        (opacity ?? s?.customBackgroundOpacity ?? 1.0).clamp(0.0, 1.0);
    final effectiveAlignment =
        alignment ?? s?.customBackgroundAlignment ?? 'center';
    final media = MediaQuery.maybeOf(context);
    final cacheWidth = media == null || media.size.width <= 0
        ? null
        : (media.size.width * media.devicePixelRatio).round().clamp(320, 2160);

    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: Image.file(
            File(imagePath),
            fit: BoxFit.cover,
            alignment: resolveCustomBackgroundAlignment(effectiveAlignment),
            opacity: AlwaysStoppedAnimation<double>(effectiveOpacity),
            cacheWidth: cacheWidth,
            filterQuality: FilterQuality.low,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}
