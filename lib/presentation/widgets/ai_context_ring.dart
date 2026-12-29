import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../localization/localized_widgets.dart';

/// Compact circular token-usage indicator modeled after upstream `ContextRing`.
class AiContextRing extends StatelessWidget {
  const AiContextRing({
    super.key,
    required this.usedTokens,
    this.capacityTokens = 128000,
    this.onTap,
  });

  final int usedTokens;
  final int capacityTokens;
  final VoidCallback? onTap;

  static String formatTokens(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 100000) return '${((n + 500) ~/ 1000)}K';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  @override
  Widget build(BuildContext context) {
    final safeCap = math.max(1, capacityTokens);
    final ratio = (usedTokens / safeCap).clamp(0.0, 1.0);
    final percent = (ratio * 100).round();
    final colors = Theme.of(context).colorScheme;
    final activeColor = percent >= 80
        ? const Color(0xffe05252)
        : percent >= 50
            ? const Color(0xffd9822b)
            : const Color(0xff2e9e5b);
    final usageText =
        '${formatTokens(usedTokens)} / ${formatTokens(safeCap)} ($percent%)';

    final contextLabel = localized('上下文用量');
    return Tooltip(
      message: '$contextLabel · $usageText',
      child: InkWell(
        key: const ValueKey('ai-context-ring'),
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).dividerColor),
            borderRadius: BorderRadius.circular(10),
          ),
          child: CustomPaint(
            size: const Size.square(16),
            painter: _ContextRingPainter(
              progress: ratio,
              activeColor: activeColor,
              trackColor: colors.onSurfaceVariant.withValues(alpha: 0.22),
            ),
          ),
        ),
      ),
    );
  }
}

class _ContextRingPainter extends CustomPainter {
  const _ContextRingPainter({
    required this.progress,
    required this.activeColor,
    required this.trackColor,
  });

  final double progress;
  final Color activeColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width * (10 / 28);
    final strokeWidth = size.width * (3.5 / 28);
    final rect = Rect.fromCircle(center: center, radius: radius);

    final track = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, track);

    if (progress <= 0) return;
    final active = Paint()
      ..color = activeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, -math.pi / 2, math.pi * 2 * progress, false, active);
  }

  @override
  bool shouldRepaint(_ContextRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.trackColor != trackColor;
}
