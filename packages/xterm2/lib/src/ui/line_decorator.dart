import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:xterm2/src/core/buffer/buffer.dart';
import 'package:xterm2/src/core/buffer/line.dart';

/// A column-range decoration applied to a single terminal buffer line.
class TerminalLineHighlightSpan {
  const TerminalLineHighlightSpan({
    required this.start,
    required this.end,
    this.backgroundColor,
    this.foregroundColor,
    this.bold = false,
    this.priority = 0,
  });

  /// Inclusive start cell column.
  final int start;

  /// Exclusive end cell column.
  final int end;

  /// Optional background fill painted beneath selection/text.
  final Color? backgroundColor;

  /// Optional foreground text color override.
  final Color? foregroundColor;

  /// Whether matching cells should be rendered bold.
  final bool bold;

  /// Higher priority spans win when overlapping.
  final int priority;
}

/// Provides per-line highlight spans on demand for visible terminal rows only.
abstract class TerminalLineDecorator implements Listenable {
  List<TerminalLineHighlightSpan>? decorateLine(
    Buffer buffer,
    int lineIndex,
    BufferLine line,
  );
}
