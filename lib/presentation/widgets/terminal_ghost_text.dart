import 'dart:math' as math;

import 'package:flutter/material.dart';

class TerminalGhostText extends StatelessWidget {
  const TerminalGhostText({
    super.key,
    required this.ghostText,
    required this.cursorAnchor,
    required this.containerSize,
    required this.fontSize,
    this.fontFamily = 'monospace',
    this.onAccept,
  });

  final String ghostText;
  final Offset cursorAnchor;
  final Size containerSize;
  final double fontSize;
  final String fontFamily;
  final VoidCallback? onAccept;

  @override
  Widget build(BuildContext context) {
    if (ghostText.isEmpty ||
        cursorAnchor.dx >= containerSize.width ||
        cursorAnchor.dy < 0 ||
        cursorAnchor.dy >= containerSize.height) {
      return const SizedBox.shrink();
    }

    final maxWidth = math.max(0.0, containerSize.width - cursorAnchor.dx - 8);
    if (maxWidth <= 0) return const SizedBox.shrink();

    final fg = Theme.of(context).colorScheme.onSurface;
    return Positioned(
      left: cursorAnchor.dx,
      top: cursorAnchor.dy,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: onAccept,
          child: Text(
            ghostText,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: TextStyle(
              fontFamily: fontFamily,
              fontSize: fontSize,
              color: fg.withValues(alpha: 0.4),
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}
