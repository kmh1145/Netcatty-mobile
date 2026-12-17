import 'dart:collection';
import 'dart:math' show max, min;
import 'dart:ui';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart';

import 'package:xterm2/src/ui/glyph_fit.dart';
import 'package:xterm2/src/ui/palette_builder.dart';
import 'package:xterm2/src/ui/paragraph_cache.dart';
import 'package:xterm2/src/ui/procedural_glyphs.dart';
import 'package:xterm2/xterm.dart';

const _dimColorFactor = 0.66;
const _specialBoldColor = 0;
const _specialUnderlineColor = 1;
const _specialBlinkColor = 2;
const _specialReverseColor = 3;
const _specialItalicColor = 4;
const _defaultParagraphCacheSize = 4096;
const _defaultLinePictureCacheSize = 160;

class _CachedLinePicture {
  const _CachedLinePicture({
    required this.lineVersion,
    required this.stateRevision,
    required this.highlightSpans,
    required this.hasBlinkingText,
    required this.blinkVisible,
    required this.picture,
  });

  final int lineVersion;
  final int stateRevision;
  final List<TerminalLineHighlightSpan>? highlightSpans;
  final bool hasBlinkingText;
  final bool blinkVisible;
  final Picture picture;
}

/// Encapsulates the logic for painting various terminal elements.
class TerminalPainter {
  TerminalPainter({
    required TerminalTheme theme,
    required TerminalStyle textStyle,
    required TextScaler textScaler,
    int paragraphCacheSize = _defaultParagraphCacheSize,
  })  : _textStyle = textStyle,
        _theme = theme,
        _textScaler = textScaler,
        _paragraphCache = ParagraphCache(paragraphCacheSize);

  /// A lookup table from terminal colors to Flutter colors.
  late var _colorPalette = PaletteBuilder(_theme).build();

  /// Size of each character in the terminal.
  late var _cellSize = _measureCharSize();

  /// The cached for cells in the terminal. Should be cleared when the same
  /// cell no longer produces the same visual output. For example, when
  /// [_textStyle] is changed, or when the system font changes.
  final ParagraphCache _paragraphCache;

  /// Reused during cell painting to avoid allocating objects per visible cell.
  final _foregroundPaint = Paint();
  final _backgroundPaint = Paint();
  final _cellData = CellData.empty();
  final _flushCellData = CellData.empty();
  final _runCodeUnits = <int>[];

  final LinkedHashMap<BufferLine, _CachedLinePicture> _lineForegroundCache =
      LinkedHashMap<BufferLine, _CachedLinePicture>.identity();
  int _lineCacheRevision = 0;
  bool _isStrictlyMonospaceAscii = false;
  bool _isStrictlyMonospaceAsciiBold = false;
  bool _isStrictlyMonospaceCjk = false;
  bool _isStrictlyMonospaceCjkBold = false;

  final Map<int, Color> _indexedColorOverrides = {};
  final Map<int, Color> _specialColorOverrides = {};

  int _colorRevision = -1;

  Object? _colorSource;

  Color? _foregroundColorOverride;

  Color? _backgroundColorOverride;

  Color? _cursorColorOverride;

  Color? _selectionColorOverride;

  Color? _selectionForegroundColorOverride;

  TerminalStyle get textStyle => _textStyle;
  TerminalStyle _textStyle;
  set textStyle(TerminalStyle value) {
    if (value == _textStyle) return;
    _textStyle = value;
    _cellSize = _measureCharSize();
    _paragraphCache.clear();
    _clearLinePictureCache();
  }

  TextScaler get textScaler => _textScaler;
  TextScaler _textScaler = TextScaler.linear(1.0);
  set textScaler(TextScaler value) {
    if (value == _textScaler) return;
    _textScaler = value;
    _cellSize = _measureCharSize();
    _paragraphCache.clear();
    _clearLinePictureCache();
  }

  TerminalTheme get theme => _theme;
  TerminalTheme _theme;
  set theme(TerminalTheme value) {
    if (value == _theme) return;
    _theme = value;
    _colorPalette = PaletteBuilder(value).build();
    _paragraphCache.clear();
    _clearLinePictureCache();
  }

  bool get reverseDisplay => _reverseDisplay;
  bool _reverseDisplay = false;
  set reverseDisplay(bool value) {
    if (value == _reverseDisplay) return;
    _reverseDisplay = value;
    _paragraphCache.clear();
    _clearLinePictureCache();
  }

  Size _measureCharSize() {
    final textStyle = _textStyle.toTextStyle();
    final paragraphStyle = textStyle.getParagraphStyle();
    final textStyleRun = textStyle.getTextStyle(textScaler: _textScaler);

    var width = 0.0;
    var height = 0.0;
    for (var codePoint = 0x21; codePoint <= 0x7e; codePoint++) {
      final builder = ParagraphBuilder(paragraphStyle);
      builder.pushStyle(textStyleRun);
      builder.addText(String.fromCharCode(codePoint));

      final paragraph = builder.build();
      paragraph.layout(ParagraphConstraints(width: double.infinity));

      width = max(width, paragraph.maxIntrinsicWidth);
      height = max(height, paragraph.height);
      paragraph.dispose();
    }

    _isStrictlyMonospaceAscii =
        _probeMonospaceAscii(width, height, bold: false);
    _isStrictlyMonospaceAsciiBold =
        _probeMonospaceAscii(width, height, bold: true);
    _isStrictlyMonospaceCjk = _probeMonospaceCjk(width, height, bold: false);
    _isStrictlyMonospaceCjkBold = _probeMonospaceCjk(width, height, bold: true);
    return Size(width, height);
  }

  bool _probeFixedSampleWidths(
    double cellWidth,
    double cellHeight, {
    required bool bold,
    required List<String> samples,
    required int cellsPerSample,
    required double tolerance,
  }) {
    if (cellWidth <= 0 || cellHeight <= 0) return false;
    final style = _textStyle.toTextStyle(bold: bold);
    final paragraphStyle = style.getParagraphStyle();
    final textStyleRun = style.getTextStyle(textScaler: _textScaler);
    final expectedWidth = cellsPerSample * cellWidth;
    for (final sample in samples) {
      final builder = ParagraphBuilder(paragraphStyle);
      builder.pushStyle(textStyleRun);
      builder.addText(sample);
      final paragraph = builder.build();
      paragraph.layout(ParagraphConstraints(width: double.infinity));
      final matches =
          (paragraph.maxIntrinsicWidth - expectedWidth).abs() <= tolerance &&
              paragraph.height <= cellHeight + tolerance;
      paragraph.dispose();
      if (!matches) return false;
    }
    return true;
  }

  bool _probeMonospaceAscii(
    double cellWidth,
    double cellHeight, {
    required bool bold,
  }) {
    return _probeFixedSampleWidths(
      cellWidth,
      cellHeight,
      bold: bold,
      samples: const ['MMMMMMMMMM', 'iiiiiiiiii', '          '],
      cellsPerSample: 10,
      tolerance: 0.1,
    );
  }

  bool _probeMonospaceCjk(
    double cellWidth,
    double cellHeight, {
    required bool bold,
  }) {
    return _probeFixedSampleWidths(
      cellWidth,
      cellHeight,
      bold: bold,
      samples: const ['中文测试日志系统终端', '一二三四五六七八九十'],
      cellsPerSample: 20,
      tolerance: 0.25,
    );
  }

  void _clearLinePictureCache() {
    for (final entry in _lineForegroundCache.values) {
      entry.picture.dispose();
    }
    _lineForegroundCache.clear();
    _lineCacheRevision++;
  }

  /// The size of each character in the terminal.
  Size get cellSize => _cellSize;

  int get paragraphCacheLength => _paragraphCache.length;

  @visibleForTesting
  int get linePictureCacheLength => _lineForegroundCache.length;

  Color get foregroundColor => _foregroundColorOverride ?? _theme.foreground;

  Color get backgroundColor => _backgroundColorOverride ?? _theme.background;

  Color get cursorColor => _cursorColorOverride ?? _theme.cursor;

  Color get selectionColor => _selectionColorOverride ?? _theme.selection;

  Color? get selectionForegroundColor => _selectionForegroundColorOverride;

  Color get cursorLineHighlightColor => selectionColor.withValues(alpha: 0.18);

  Color? get backgroundColorOverride => _backgroundColorOverride;

  void updateColorOverrides(
    Object source,
    int revision,
    Iterable<MapEntry<int, int>> indexedColors,
    Iterable<MapEntry<int, int>> specialColors,
    int? foreground,
    int? background,
    int? cursor,
    int? selection,
    int? selectionForeground,
  ) {
    if (identical(_colorSource, source) && _colorRevision == revision) return;
    _colorSource = source;
    _colorRevision = revision;
    _indexedColorOverrides
      ..clear()
      ..addEntries(indexedColors.map(
        (entry) => MapEntry(entry.key, Color(0xff000000 | entry.value)),
      ));
    _specialColorOverrides
      ..clear()
      ..addEntries(specialColors.map(
        (entry) => MapEntry(entry.key, Color(0xff000000 | entry.value)),
      ));
    _foregroundColorOverride = switch (foreground) {
      final value? => Color(0xff000000 | value),
      null => null,
    };
    _backgroundColorOverride = switch (background) {
      final value? => Color(0xff000000 | value),
      null => null,
    };
    _cursorColorOverride = switch (cursor) {
      final value? => Color(0xff000000 | value),
      null => null,
    };
    _selectionColorOverride = switch (selection) {
      final value? => Color(0xff000000 | value),
      null => null,
    };
    _selectionForegroundColorOverride = switch (selectionForeground) {
      final value? => Color(0xff000000 | value),
      null => null,
    };
    _paragraphCache.clear();
    _clearLinePictureCache();
  }

  /// When the set of font available to the system changes, call this method to
  /// clear cached state related to font rendering.
  void clearFontCache() {
    _cellSize = _measureCharSize();
    _paragraphCache.clear();
    _clearLinePictureCache();
  }

  void dispose() {
    _clearLinePictureCache();
    _paragraphCache.dispose();
  }

  /// Paints the cursor based on the current cursor type.
  void paintCursor(
    Canvas canvas,
    Offset offset, {
    required TerminalCursorType cursorType,
    bool hasFocus = true,
    int cellWidth = 1,
    Color? color,
  }) {
    final cursorSize = Size(_cellSize.width * cellWidth, _cellSize.height);
    final paint = Paint()
      ..color = color ?? cursorColor
      ..strokeWidth = 1;

    if (!hasFocus) {
      paint.style = PaintingStyle.stroke;
      canvas.drawRect(offset & cursorSize, paint);
      return;
    }

    switch (cursorType) {
      case TerminalCursorType.block:
        paint.style = PaintingStyle.fill;
        canvas.drawRect(offset & cursorSize, paint);
        return;
      case TerminalCursorType.underline:
        final underlineHeight = max(2.0, _cellSize.height * 0.12);
        return canvas.drawRect(
          Rect.fromLTWH(
            offset.dx,
            offset.dy + _cellSize.height - underlineHeight,
            cursorSize.width,
            underlineHeight,
          ),
          paint,
        );
      case TerminalCursorType.verticalBar:
        final barWidth = max(2.0, _cellSize.width * 0.2);
        return canvas.drawRect(
          Rect.fromLTWH(offset.dx, offset.dy, barWidth, _cellSize.height),
          paint,
        );
    }
  }

  @pragma('vm:prefer-inline')
  void paintHighlight(Canvas canvas, Offset offset, int length, Color color) {
    final endOffset =
        offset.translate(length * _cellSize.width, _cellSize.height);

    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;

    canvas.drawRect(
      Rect.fromPoints(offset, endOffset),
      paint,
    );
  }

  @pragma('vm:prefer-inline')
  void paintHighlightSpan(
    Canvas canvas,
    Offset offset,
    int startColumn,
    int endColumn,
    Color color,
  ) {
    if (endColumn <= startColumn) return;
    paintBackgroundRun(canvas, offset, startColumn, endColumn, color);
  }

  /// Paints [line] to [canvas] at [offset]. The x offset of [offset] is usually
  /// 0, and the y offset is the top of the line.
  bool paintLine(
    Canvas canvas,
    Offset offset,
    BufferLine line, {
    bool blinkVisible = true,
    int? activeHyperlinkId,
  }) {
    paintLineBackgrounds(canvas, offset, line);
    return paintLineForegrounds(
      canvas,
      offset,
      line,
      blinkVisible: blinkVisible,
      activeHyperlinkId: activeHyperlinkId,
    );
  }

  void paintLineBackgrounds(
    Canvas canvas,
    Offset offset,
    BufferLine line,
  ) {
    final cellData = _cellData;

    var backgroundRunStart = 0;
    var backgroundRunEnd = 0;
    Color? backgroundRunColor;

    for (var i = 0; i < line.length; i++) {
      if (!_reverseDisplay &&
          (line.getBackground(i) & CellColor.typeMask) == CellColor.normal &&
          (line.getAttributes(i) & CellFlags.inverse) == 0) {
        final runColor = backgroundRunColor;
        if (runColor != null) {
          paintBackgroundRun(
            canvas,
            offset,
            backgroundRunStart,
            backgroundRunEnd,
            runColor,
          );
          backgroundRunColor = null;
        }
        final cellSpan = line.getWidth(i) == 2 ? 2 : 1;
        backgroundRunStart = i + cellSpan;
        backgroundRunEnd = backgroundRunStart;
        if (cellSpan == 2) {
          i++;
        }
        continue;
      }

      line.getCellData(i, cellData, includeUnderlineColor: false);

      final charWidth = cellData.content >> CellContent.widthShift;
      final cellSpan = switch (charWidth == 2) {
        true => 2,
        false => 1,
      };
      final color = resolveCellBackgroundColor(cellData);
      final runColor = backgroundRunColor;

      if (color == null) {
        if (runColor != null) {
          paintBackgroundRun(
            canvas,
            offset,
            backgroundRunStart,
            backgroundRunEnd,
            runColor,
          );
        }
        backgroundRunColor = null;
        backgroundRunStart = i + cellSpan;
        backgroundRunEnd = backgroundRunStart;

        if (charWidth == 2) {
          i++;
        }
        continue;
      }

      if (runColor != null && runColor == color && backgroundRunEnd == i) {
        backgroundRunEnd += cellSpan;

        if (charWidth == 2) {
          i++;
        }
        continue;
      }

      if (runColor != null) {
        paintBackgroundRun(
          canvas,
          offset,
          backgroundRunStart,
          backgroundRunEnd,
          runColor,
        );
      }

      backgroundRunColor = color;
      backgroundRunStart = i;
      backgroundRunEnd = i + cellSpan;

      if (charWidth == 2) {
        i++;
      }
    }

    final runColor = backgroundRunColor;
    if (runColor != null) {
      paintBackgroundRun(
        canvas,
        offset,
        backgroundRunStart,
        backgroundRunEnd,
        runColor,
      );
    }
  }

  bool paintLineForegrounds(
    Canvas canvas,
    Offset offset,
    BufferLine line, {
    bool blinkVisible = true,
    int? activeHyperlinkId,
    int? cursorColumn,
    Color? cursorForeground,
    Color? foregroundOverride,
    bool ensureSelectionContrast = false,
    List<TerminalLineHighlightSpan>? highlightSpans,
  }) {
    final canUseLineCache = cursorColumn == null &&
        activeHyperlinkId == null &&
        foregroundOverride == null &&
        !ensureSelectionContrast;
    if (!canUseLineCache) {
      return _paintLineForegroundsUncached(
        canvas,
        offset,
        line,
        blinkVisible: blinkVisible,
        activeHyperlinkId: activeHyperlinkId,
        cursorColumn: cursorColumn,
        cursorForeground: cursorForeground,
        foregroundOverride: foregroundOverride,
        ensureSelectionContrast: ensureSelectionContrast,
        highlightSpans: highlightSpans,
      );
    }

    final existing = _lineForegroundCache.remove(line);
    if (existing != null &&
        existing.lineVersion == line.version &&
        existing.stateRevision == _lineCacheRevision &&
        identical(existing.highlightSpans, highlightSpans) &&
        (!existing.hasBlinkingText || existing.blinkVisible == blinkVisible)) {
      _lineForegroundCache[line] = existing;
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
      canvas.drawPicture(existing.picture);
      canvas.restore();
      return existing.hasBlinkingText;
    }
    existing?.picture.dispose();

    final recorder = PictureRecorder();
    final recordCanvas = Canvas(recorder);
    final hasBlinkingText = _paintLineForegroundsUncached(
      recordCanvas,
      Offset.zero,
      line,
      blinkVisible: blinkVisible,
      activeHyperlinkId: activeHyperlinkId,
      cursorColumn: cursorColumn,
      cursorForeground: cursorForeground,
      foregroundOverride: foregroundOverride,
      ensureSelectionContrast: ensureSelectionContrast,
      highlightSpans: highlightSpans,
    );
    final picture = recorder.endRecording();
    if (_lineForegroundCache.length >= _defaultLinePictureCacheSize) {
      _lineForegroundCache
          .remove(_lineForegroundCache.keys.first)
          ?.picture
          .dispose();
    }
    _lineForegroundCache[line] = _CachedLinePicture(
      lineVersion: line.version,
      stateRevision: _lineCacheRevision,
      highlightSpans: highlightSpans,
      hasBlinkingText: hasBlinkingText,
      blinkVisible: blinkVisible,
      picture: picture,
    );
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawPicture(picture);
    canvas.restore();
    return hasBlinkingText;
  }

  bool _paintLineForegroundsUncached(
    Canvas canvas,
    Offset offset,
    BufferLine line, {
    bool blinkVisible = true,
    int? activeHyperlinkId,
    int? cursorColumn,
    Color? cursorForeground,
    Color? foregroundOverride,
    bool ensureSelectionContrast = false,
    List<TerminalLineHighlightSpan>? highlightSpans,
  }) {
    final cellData = _cellData;
    final cellWidth = _cellSize.width;
    final hasCombiningCharacters = line.hasCombiningCharacters;
    final hasSpans = highlightSpans != null && highlightSpans.isNotEmpty;
    var minSpanStart = 0x7fffffff;
    var maxSpanEnd = -1;
    if (hasSpans) {
      for (final span in highlightSpans) {
        if (span.start < minSpanStart) minSpanStart = span.start;
        if (span.end > maxSpanEnd) maxSpanEnd = span.end;
      }
    }
    var hasBlinkingText = false;
    final allowAsciiRunBatching = _isStrictlyMonospaceAscii;
    final allowCjkRunBatching = _isStrictlyMonospaceCjk;

    var runStartCol = -1;
    var runLen = 0;
    var runLastNonSpaceLen = 0;
    var runCellSpan = 1;
    var runColSpan = 0;
    Color? runColor;
    Color? runDecorationColor;
    var runVisualFlags = 0;
    var runHyperlinkFlag = 0;
    Color? runFirstFgOverride;
    var runFirstBoldOverride = false;

    void flushRun() {
      if (runLen <= 0) return;
      final trimmedLen = runLastNonSpaceLen;
      final startCol = runStartCol;
      final span = runCellSpan;
      runLen = 0;
      runLastNonSpaceLen = 0;
      runColSpan = 0;
      if (trimmedLen <= 0) return;
      if (trimmedLen == 1) {
        line.getCellData(startCol, _flushCellData);
        final nextCol = startCol + span;
        final nextCode =
            nextCol < line.length ? line.getCodePoint(nextCol) : -1;
        paintCellForeground(
          canvas,
          offset.translate(startCol * cellWidth, 0),
          _flushCellData,
          blinkVisible: blinkVisible,
          activeHyperlinkId: activeHyperlinkId,
          foregroundOverride: runFirstFgOverride,
          boldOverride: runFirstBoldOverride,
          ensureSelectionContrast:
              ensureSelectionContrast && startCol != cursorColumn,
          nextCellBlank: nextCode == 0 || nextCode == 0x20,
        );
        return;
      }

      final style = _textStyle.toTextStyle(
        color: runColor,
        decorationColor: runDecorationColor,
        bold: runVisualFlags & CellFlags.bold != 0,
        italic: false,
        underline: _hasUnderline(runVisualFlags) || runHyperlinkFlag != 0,
        doubleUnderline:
            _hasDoubleUnderline(runVisualFlags, runHyperlinkFlag != 0),
        decorationStyle: _decorationStyle(runVisualFlags),
        strikethrough: runVisualFlags & CellAttr.strikethrough != 0,
        overline: runVisualFlags & CellAttr.overline != 0,
      );
      final builder = ParagraphBuilder(style.getParagraphStyle());
      builder.pushStyle(style.getTextStyle(textScaler: _textScaler));
      builder.addText(String.fromCharCodes(_runCodeUnits, 0, trimmedLen));
      final paragraph = builder.build();
      paragraph.layout(ParagraphConstraints(width: double.infinity));

      final runOffset = offset.translate(startCol * cellWidth, 0);
      final runAllocatedWidth = trimmedLen * span * cellWidth;
      if (paragraph.maxIntrinsicWidth <= runAllocatedWidth + 0.5 &&
          paragraph.height <= _cellSize.height + 0.5) {
        canvas.drawParagraph(paragraph, runOffset);
      } else {
        canvas.save();
        canvas.clipRect(
          Rect.fromLTWH(
            runOffset.dx,
            runOffset.dy,
            runAllocatedWidth,
            _cellSize.height,
          ),
        );
        canvas.drawParagraph(paragraph, runOffset);
        canvas.restore();
      }
      paragraph.dispose();
    }

    for (var i = 0; i < line.length; i++) {
      line.getCellData(i, cellData);

      final charWidth = cellData.content >> CellContent.widthShift;
      final charCode = cellData.content & CellContent.codepointMask;
      if (charCode == 0) {
        flushRun();
        if (charWidth == 2) {
          i++;
        }
        continue;
      }

      if (charCode == 0x09) {
        flushRun();
        continue;
      }

      Color? cellForegroundOverride;
      var cellBoldOverride = false;
      if (i == cursorColumn) {
        cellForegroundOverride = cursorForeground;
      } else {
        cellForegroundOverride = foregroundOverride;
        if (hasSpans && i >= minSpanStart && i < maxSpanEnd) {
          var bestFgPriority = -0x7fffffff;
          Color? spanFg;
          for (final span in highlightSpans) {
            if (i >= span.start && i < span.end) {
              if (span.bold) cellBoldOverride = true;
              if (span.foregroundColor != null &&
                  span.priority >= bestFgPriority) {
                bestFgPriority = span.priority;
                spanFg = span.foregroundColor;
              }
            }
          }
          if (cellForegroundOverride == null && spanFg != null) {
            cellForegroundOverride = spanFg;
          }
        }
      }

      final cellFlags =
          cellBoldOverride ? (cellData.flags | CellFlags.bold) : cellData.flags;
      if (cellFlags & CellFlags.blink != 0) {
        hasBlinkingText = true;
      }

      final combining =
          hasCombiningCharacters ? line.getCombiningCharacters(i) : null;

      final isAsciiBatchCandidate = allowAsciiRunBatching &&
          charWidth == 1 &&
          charCode >= 0x20 &&
          charCode <= 0x7E &&
          combining == null;
      final isCjkBatchCandidate = allowCjkRunBatching &&
          charWidth == 2 &&
          charCode >= 0x4E00 &&
          charCode <= 0x9FFF &&
          combining == null;

      if (isAsciiBatchCandidate || isCjkBatchCandidate) {
        final cellSpan = isCjkBatchCandidate ? 2 : 1;
        final hidden = cellFlags & CellFlags.invisible != 0 ||
            (cellFlags & CellFlags.blink != 0 && !blinkVisible);
        if (hidden) {
          flushRun();
          if (cellSpan == 2) {
            i++;
          }
          continue;
        }
        final isActiveHyperlink = cellData.hyperlinkId != 0 &&
            cellData.hyperlinkId == activeHyperlinkId;
        final isSpace = charCode == 0x20;
        final isUndecoratedSpace = isSpace &&
            !isActiveHyperlink &&
            !_hasVisibleSpaceDecoration(cellFlags);
        final allowBoldForSpan = isCjkBatchCandidate
            ? _isStrictlyMonospaceCjkBold
            : _isStrictlyMonospaceAsciiBold;
        final canBatchCell = (cellFlags & CellAttr.frameMask) == 0 &&
            (cellFlags & CellFlags.italic) == 0 &&
            ((cellFlags & CellFlags.bold) == 0 || allowBoldForSpan) &&
            (!isSpace || isUndecoratedSpace);

        if (canBatchCell) {
          if (isUndecoratedSpace && runLen == 0) {
            continue;
          }
          final color = switch (ensureSelectionContrast && i != cursorColumn) {
            true => resolveSelectionForegroundColor(
                cellData,
                foregroundOverride: cellForegroundOverride,
              ),
            false => resolveCellForegroundColor(
                cellData,
                foregroundOverride: cellForegroundOverride,
              ),
          };
          final decorationColor = switch (cellData.underlineColor) {
            0 => _underlineDecorationColor(cellFlags, color),
            _ => resolveForegroundColor(cellData.underlineColor),
          };
          final visualFlags = cellFlags & CellAttr.visualMask;
          final hyperlinkFlag =
              isActiveHyperlink ? CellAttr.hyperlinkMarker : 0;

          if (runLen > 0 &&
              runCellSpan == cellSpan &&
              runStartCol + runColSpan == i &&
              color == runColor &&
              decorationColor == runDecorationColor &&
              visualFlags == runVisualFlags &&
              hyperlinkFlag == runHyperlinkFlag) {
            if (_runCodeUnits.length <= runLen) {
              _runCodeUnits.add(charCode);
            } else {
              _runCodeUnits[runLen] = charCode;
            }
            runLen++;
            runColSpan += cellSpan;
            if (!isUndecoratedSpace) {
              runLastNonSpaceLen = runLen;
            }
            if (cellSpan == 2) {
              i++;
            }
            continue;
          }

          flushRun();
          if (isUndecoratedSpace) {
            continue;
          }
          runStartCol = i;
          runCellSpan = cellSpan;
          runColSpan = cellSpan;
          if (_runCodeUnits.isEmpty) {
            _runCodeUnits.add(charCode);
          } else {
            _runCodeUnits[0] = charCode;
          }
          runLen = 1;
          runLastNonSpaceLen = 1;
          runColor = color;
          runDecorationColor = decorationColor;
          runVisualFlags = visualFlags;
          runHyperlinkFlag = hyperlinkFlag;
          runFirstFgOverride = cellForegroundOverride;
          runFirstBoldOverride = cellBoldOverride;
          if (cellSpan == 2) {
            i++;
          }
          continue;
        }
      }

      flushRun();
      final cellOffset = offset.translate(i * cellWidth, 0);
      final nextColumn = i + (charWidth == 2 ? 2 : 1);
      final nextCode =
          nextColumn < line.length ? line.getCodePoint(nextColumn) : -1;

      paintCellForeground(
        canvas,
        cellOffset,
        cellData,
        combiningCharacters: combining,
        blinkVisible: blinkVisible,
        activeHyperlinkId: activeHyperlinkId,
        foregroundOverride: cellForegroundOverride,
        boldOverride: cellBoldOverride,
        ensureSelectionContrast: ensureSelectionContrast && i != cursorColumn,
        nextCellBlank: nextCode == 0 || nextCode == 0x20,
      );

      if (charWidth == 2) {
        i++;
      }
    }
    flushRun();
    return hasBlinkingText;
  }

  @pragma('vm:prefer-inline')
  void paintCell(Canvas canvas, Offset offset, CellData cellData) {
    paintCellBackground(canvas, offset, cellData);
    paintCellForeground(canvas, offset, cellData);
  }

  /// Paints the character in the cell represented by [cellData] to [canvas] at
  /// [offset].
  @pragma('vm:prefer-inline')
  void paintCellForeground(
    Canvas canvas,
    Offset offset,
    CellData cellData, {
    String? combiningCharacters,
    bool blinkVisible = true,
    int? activeHyperlinkId,
    Color? foregroundOverride,
    bool boldOverride = false,
    bool ensureSelectionContrast = false,
    bool nextCellBlank = false,
  }) {
    final charCode = cellData.content & CellContent.codepointMask;
    if (charCode == 0) return;
    if (charCode == 0x09) return;

    final cellFlags =
        boldOverride ? (cellData.flags | CellFlags.bold) : cellData.flags;
    if (cellFlags & CellFlags.invisible != 0) return;
    if (cellFlags & CellFlags.blink != 0 && !blinkVisible) return;

    final isActiveHyperlink =
        cellData.hyperlinkId != 0 && cellData.hyperlinkId == activeHyperlinkId;
    final isBlankBraille = charCode == 0x2800;
    if (combiningCharacters == null &&
        (charCode == 0x20 || isBlankBraille) &&
        !isActiveHyperlink &&
        !_hasVisibleSpaceDecoration(cellFlags)) {
      return;
    }
    final color = switch (ensureSelectionContrast) {
      true => resolveSelectionForegroundColor(
          cellData,
          foregroundOverride: foregroundOverride,
        ),
      false => resolveCellForegroundColor(
          cellData,
          foregroundOverride: foregroundOverride,
        ),
    };
    final charWidth = cellData.content >> CellContent.widthShift;
    final cellSpan = switch (charWidth) {
      2 => 2,
      _ => 1,
    };
    final allocatedWidth = _cellSize.width * cellSpan;
    final decorationColor = switch (cellData.underlineColor) {
      0 => _underlineDecorationColor(cellFlags, color),
      _ => resolveForegroundColor(cellData.underlineColor),
    };

    if (combiningCharacters == null &&
        (charCode == 0x20 || isBlankBraille) &&
        !isActiveHyperlink &&
        cellFlags &
                (CellAttr.underlineMask |
                    CellAttr.strikethrough |
                    CellAttr.overline) ==
            0) {
      _paintFrameDecoration(
        canvas,
        offset,
        color,
        cellFlags,
        allocatedWidth: allocatedWidth,
      );
      return;
    }

    _foregroundPaint.color = color;
    if (combiningCharacters == null &&
        paintProceduralGlyph(
          canvas,
          offset,
          _cellSize,
          charCode,
          _foregroundPaint,
        )) {
      if (isActiveHyperlink ||
          cellFlags &
                  (CellFlags.underline |
                      CellAttr.undercurl |
                      CellAttr.dottedUnderline |
                      CellAttr.dashedUnderline) !=
              0) {
        _paintUnderlineDecoration(
          canvas,
          offset,
          decorationColor,
          cellFlags,
          allocatedWidth: allocatedWidth,
          isHyperlink: isActiveHyperlink,
        );
      }
      if (cellFlags & CellAttr.doubleUnderline != 0) {
        _foregroundPaint.color = decorationColor;
        canvas.drawLine(
          offset.translate(0, _cellSize.height - 3),
          offset.translate(allocatedWidth, _cellSize.height - 3),
          _foregroundPaint,
        );
        canvas.drawLine(
          offset.translate(0, _cellSize.height - 1),
          offset.translate(allocatedWidth, _cellSize.height - 1),
          _foregroundPaint,
        );
      }
      if (cellFlags & CellAttr.strikethrough != 0) {
        canvas.drawLine(
          offset.translate(0, _cellSize.height / 2),
          offset.translate(allocatedWidth, _cellSize.height / 2),
          _foregroundPaint,
        );
      }
      if (cellFlags & CellAttr.overline != 0) {
        canvas.drawLine(
          offset,
          offset.translate(allocatedWidth, 0),
          _foregroundPaint,
        );
      }
      _paintFrameDecoration(
        canvas,
        offset,
        color,
        cellFlags,
        allocatedWidth: allocatedWidth,
      );
      return;
    }

    final visualFlags = cellFlags & CellAttr.visualMask;
    final hyperlinkFlag = switch (isActiveHyperlink) {
      true => CellAttr.hyperlinkMarker,
      false => 0,
    };
    final cacheKey = (
      color,
      decorationColor,
      visualFlags | hyperlinkFlag,
      cellData.content,
      _textScaler,
      combiningCharacters,
    );
    var paragraph = _paragraphCache.getLayoutFromCache(cacheKey);

    if (paragraph == null) {
      final style = _textStyle.toTextStyle(
        color: color,
        decorationColor: decorationColor,
        bold: cellFlags & CellFlags.bold != 0,
        italic: cellFlags & CellFlags.italic != 0,
        underline: _hasUnderline(cellFlags) || isActiveHyperlink,
        doubleUnderline: _hasDoubleUnderline(cellFlags, isActiveHyperlink),
        decorationStyle: _decorationStyle(cellFlags),
        strikethrough: cellFlags & CellAttr.strikethrough != 0,
        overline: cellFlags & CellAttr.overline != 0,
      );

      // Flutter does not draw an underline below a space which is not between
      // other regular characters. As only single characters are drawn, this
      // will never produce an underline below a space in the terminal. As a
      // workaround the regular space CodePoint 0x20 is replaced with
      // the CodePoint 0xA0. This is a non breaking space and a underline can be
      // drawn below it.
      var char = String.fromCharCode(charCode);
      if ((_hasUnderline(cellFlags) || isActiveHyperlink) &&
          (charCode == 0x20 || isBlankBraille)) {
        char = String.fromCharCode(0xA0);
      }
      if (combiningCharacters != null) {
        char += combiningCharacters;
      }

      paragraph = _paragraphCache.performAndCacheLayout(
        char,
        style,
        _textScaler,
        cacheKey,
      );
    }

    final fit = combiningCharacters == null
        ? fitPrivateUseGlyph(
            codePoint: charCode,
            glyphWidth: paragraph.maxIntrinsicWidth,
            glyphHeight: paragraph.height,
            cellWidth: _cellSize.width,
            cellHeight: _cellSize.height,
            cellSpan: cellSpan,
            nextCellBlank: nextCellBlank,
          )
        : null;
    if (fit != null) {
      canvas.save();
      canvas.clipRect(
        Rect.fromLTWH(offset.dx, offset.dy, fit.width, _cellSize.height),
      );
      if (fit.scale == 1) {
        canvas.drawParagraph(paragraph, offset);
      } else {
        // Scaled about the cell's left edge, centred vertically.
        final scaledHeight = paragraph.height * fit.scale;
        canvas.translate(
          offset.dx,
          offset.dy + (_cellSize.height - scaledHeight) / 2,
        );
        canvas.scale(fit.scale);
        canvas.drawParagraph(paragraph, Offset.zero);
      }
      canvas.restore();
      _paintFrameDecoration(
        canvas,
        offset,
        color,
        cellFlags,
        allocatedWidth: allocatedWidth,
      );
      return;
    }

    if (paragraph.maxIntrinsicWidth <= allocatedWidth &&
        paragraph.height <= _cellSize.height) {
      canvas.drawParagraph(paragraph, offset);
      _paintFrameDecoration(
        canvas,
        offset,
        color,
        cellFlags,
        allocatedWidth: allocatedWidth,
      );
      return;
    }
    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(
        offset.dx,
        offset.dy,
        allocatedWidth,
        _cellSize.height,
      ),
    );
    canvas.drawParagraph(paragraph, offset);
    canvas.restore();
    _paintFrameDecoration(
      canvas,
      offset,
      color,
      cellFlags,
      allocatedWidth: allocatedWidth,
    );
  }

  @pragma('vm:prefer-inline')
  bool _hasUnderline(int cellFlags) {
    return cellFlags & CellAttr.underlineMask != 0;
  }

  @pragma('vm:prefer-inline')
  bool _hasDoubleUnderline(int cellFlags, bool isActiveHyperlink) {
    if (cellFlags & CellAttr.doubleUnderline != 0) {
      return true;
    }
    return isActiveHyperlink && (cellFlags & CellFlags.underline != 0);
  }

  @pragma('vm:prefer-inline')
  bool _hasVisibleSpaceDecoration(int cellFlags) {
    return cellFlags &
            (CellAttr.underlineMask |
                CellAttr.strikethrough |
                CellAttr.overline |
                CellAttr.frameMask) !=
        0;
  }

  void _paintFrameDecoration(
    Canvas canvas,
    Offset offset,
    Color color,
    int cellFlags, {
    required double allocatedWidth,
  }) {
    if (cellFlags & CellAttr.frameMask == 0) return;

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final rect = Rect.fromLTWH(
      offset.dx + 0.5,
      offset.dy + 0.5,
      allocatedWidth - 1,
      _cellSize.height - 1,
    );

    if (cellFlags & CellAttr.encircled != 0) {
      canvas.drawOval(rect, paint);
      return;
    }

    canvas.drawRect(rect, paint);
  }

  @pragma('vm:prefer-inline')
  TextDecorationStyle _decorationStyle(int cellFlags) {
    if (cellFlags & CellAttr.undercurl != 0) {
      return TextDecorationStyle.wavy;
    }
    if (cellFlags & CellAttr.dottedUnderline != 0) {
      return TextDecorationStyle.dotted;
    }
    if (cellFlags & CellAttr.dashedUnderline != 0) {
      return TextDecorationStyle.dashed;
    }
    return TextDecorationStyle.solid;
  }

  void _paintUnderlineDecoration(
    Canvas canvas,
    Offset offset,
    Color color,
    int cellFlags, {
    required double allocatedWidth,
    required bool isHyperlink,
  }) {
    if (isHyperlink && (cellFlags & CellFlags.underline != 0)) {
      _paintDoubleUnderline(canvas, offset, color, allocatedWidth);
      return;
    }
    if (cellFlags & CellAttr.undercurl != 0) {
      _paintWavyUnderline(canvas, offset, color, allocatedWidth);
      return;
    }
    if (cellFlags & CellAttr.dottedUnderline != 0) {
      _paintDottedUnderline(canvas, offset, color, allocatedWidth);
      return;
    }
    if (cellFlags & CellAttr.dashedUnderline != 0) {
      _paintDashedUnderline(canvas, offset, color, allocatedWidth);
      return;
    }
    if (cellFlags & CellFlags.underline == 0 && !isHyperlink) {
      return;
    }

    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    canvas.drawLine(
      offset.translate(0, _cellSize.height - 1),
      offset.translate(allocatedWidth, _cellSize.height - 1),
      paint,
    );
  }

  void _paintDoubleUnderline(
    Canvas canvas,
    Offset offset,
    Color color,
    double allocatedWidth,
  ) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    canvas.drawLine(
      offset.translate(0, _cellSize.height - 3),
      offset.translate(allocatedWidth, _cellSize.height - 3),
      paint,
    );
    canvas.drawLine(
      offset.translate(0, _cellSize.height - 1),
      offset.translate(allocatedWidth, _cellSize.height - 1),
      paint,
    );
  }

  void _paintWavyUnderline(
    Canvas canvas,
    Offset offset,
    Color color,
    double allocatedWidth,
  ) {
    final baseline = offset.dy + _cellSize.height - 2;
    final amplitude = (_cellSize.height / 12).clamp(1.0, 2.0).toDouble();
    final segmentWidth = (_cellSize.width / 2).clamp(3.0, 6.0).toDouble();
    final path = Path()..moveTo(offset.dx, baseline);
    var x = offset.dx;
    var waveUp = true;
    while (x < offset.dx + allocatedWidth) {
      final controlY = switch (waveUp) {
        true => baseline - amplitude,
        false => baseline + amplitude,
      };
      final nextX = (x + segmentWidth)
          .clamp(offset.dx, offset.dx + allocatedWidth)
          .toDouble();
      path.quadraticBezierTo(
        x + segmentWidth / 2,
        controlY,
        nextX,
        baseline,
      );
      x = nextX;
      waveUp = !waveUp;
    }

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawPath(path, paint);
  }

  void _paintDottedUnderline(
    Canvas canvas,
    Offset offset,
    Color color,
    double allocatedWidth,
  ) {
    final y = offset.dy + _cellSize.height - 1;
    final radius = (_cellSize.height / 18).clamp(0.75, 1.25).toDouble();
    final step = (radius * 4).clamp(3.0, 5.0).toDouble();
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    var x = offset.dx + radius;
    while (x < offset.dx + allocatedWidth) {
      canvas.drawCircle(Offset(x, y), radius, paint);
      x += step;
    }
  }

  void _paintDashedUnderline(
    Canvas canvas,
    Offset offset,
    Color color,
    double allocatedWidth,
  ) {
    final y = offset.dy + _cellSize.height - 1;
    final dashWidth = (_cellSize.width / 3).clamp(3.0, 6.0).toDouble();
    final gapWidth = (dashWidth / 2).clamp(1.0, 3.0).toDouble();
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;

    var x = offset.dx;
    while (x < offset.dx + allocatedWidth) {
      final endX = (x + dashWidth)
          .clamp(offset.dx, offset.dx + allocatedWidth)
          .toDouble();
      canvas.drawLine(Offset(x, y), Offset(endX, y), paint);
      x = endX + gapWidth;
    }
  }

  /// Paints the background of a cell represented by [cellData] to [canvas] at
  /// [offset].
  @pragma('vm:prefer-inline')
  void paintCellBackground(Canvas canvas, Offset offset, CellData cellData) {
    final color = resolveCellBackgroundColor(cellData);
    if (color == null) return;

    _backgroundPaint.color = color;
    final doubleWidth = cellData.content >> CellContent.widthShift == 2;
    final widthScale = switch (doubleWidth) {
      true => 2,
      false => 1,
    };
    final size = Size(_cellSize.width * widthScale, _cellSize.height);
    canvas.drawRect(offset & size, _backgroundPaint);
  }

  @pragma('vm:prefer-inline')
  void paintBackgroundRun(
    Canvas canvas,
    Offset offset,
    int start,
    int end,
    Color color,
  ) {
    _backgroundPaint.color = color;
    final runOffset = offset.translate(start * _cellSize.width, 0);
    final runSize = Size(
      (end - start) * _cellSize.width,
      _cellSize.height,
    );
    canvas.drawRect(runOffset & runSize, _backgroundPaint);
  }

  /// Get the effective background color for a cell, or null when the cell uses
  /// the normal transparent terminal background.
  @pragma('vm:prefer-inline')
  Color? resolveCellBackgroundColor(CellData cellData) {
    final colorType = cellData.background & CellColor.typeMask;

    final inverse =
        (cellData.flags & CellFlags.inverse != 0) != _reverseDisplay;
    if (inverse) {
      return _resolveLogicalForegroundColor(cellData);
    }

    if (colorType == CellColor.normal) return null;

    return resolveBackgroundColor(cellData.background);
  }

  Color resolveCellForegroundColor(
    CellData cellData, {
    Color? foregroundOverride,
  }) {
    final inverse =
        (cellData.flags & CellFlags.inverse != 0) != _reverseDisplay;
    final color = foregroundOverride ??
        switch (inverse) {
          false => _resolveLogicalForegroundColor(cellData),
          true => _specialColorOverrides[_specialReverseColor] ??
              resolveBackgroundColor(cellData.background),
        };
    return color;
  }

  Color resolveSelectionForegroundColor(
    CellData cellData, {
    Color? foregroundOverride,
  }) {
    final foreground = resolveCellForegroundColor(
      cellData,
      foregroundOverride: foregroundOverride,
    );
    final cellBackground =
        resolveCellBackgroundColor(cellData) ?? backgroundColor;
    final selectedBackground = Color.alphaBlend(
      selectionColor,
      cellBackground,
    );
    if (_contrastRatio(foreground, selectedBackground) >= 1.5) {
      return foreground;
    }

    final terminalBackgroundContrast =
        _contrastRatio(backgroundColor, selectedBackground);
    final terminalForegroundContrast =
        _contrastRatio(foregroundColor, selectedBackground);
    return switch (terminalBackgroundContrast >= terminalForegroundContrast) {
      true => backgroundColor,
      false => foregroundColor,
    };
  }

  Color _resolveLogicalForegroundColor(CellData cellData) {
    final specialColor = _attributeForegroundColor(cellData.flags);
    final color =
        specialColor ?? resolveForegroundColor(_boldBrightForeground(cellData));
    if (cellData.flags & CellFlags.faint == 0) return color;
    return color.withValues(
      red: color.r * _dimColorFactor,
      green: color.g * _dimColorFactor,
      blue: color.b * _dimColorFactor,
    );
  }

  Color? _attributeForegroundColor(int cellFlags) {
    if (cellFlags & CellFlags.bold != 0) {
      final color = _specialColorOverrides[_specialBoldColor];
      if (color != null) return color;
    }
    if (cellFlags & CellFlags.italic != 0) {
      final color = _specialColorOverrides[_specialItalicColor];
      if (color != null) return color;
    }
    if (cellFlags & CellFlags.blink != 0) {
      final color = _specialColorOverrides[_specialBlinkColor];
      if (color != null) return color;
    }
    return null;
  }

  int _boldBrightForeground(CellData cellData) {
    if (!_textStyle.drawBoldTextWithBrightColors) {
      return cellData.foreground;
    }
    if (cellData.flags & CellFlags.bold == 0) {
      return cellData.foreground;
    }

    final colorType = cellData.foreground & CellColor.typeMask;
    if (colorType != CellColor.named && colorType != CellColor.palette) {
      return cellData.foreground;
    }

    final colorValue = cellData.foreground & CellColor.valueMask;
    if (colorValue > 7) {
      return cellData.foreground;
    }

    return colorType | (colorValue + 8);
  }

  Color _underlineDecorationColor(int cellFlags, Color fallback) {
    if (cellFlags & CellAttr.underlineMask == 0) return fallback;
    return _specialColorOverrides[_specialUnderlineColor] ?? fallback;
  }

  ({Color background, Color foreground}) resolveCursorColors(
    CellData cellData,
  ) {
    final inverse =
        (cellData.flags & CellFlags.inverse != 0) != _reverseDisplay;
    final cellForeground = switch (inverse) {
      true => resolveBackgroundColor(cellData.background),
      false => _resolveLogicalForegroundColor(cellData),
    };
    final cellBackground = switch (inverse) {
      true => _resolveLogicalForegroundColor(cellData),
      false => resolveBackgroundColor(cellData.background),
    };

    if (_contrastRatio(cellForeground, cellBackground) < 1.5) {
      return (
        background: foregroundColor,
        foreground: backgroundColor,
      );
    }
    return (
      background: cursorColor,
      foreground: cellBackground,
    );
  }

  /// Get the effective foreground color for a cell from information encoded in
  /// [cellColor].
  @pragma('vm:prefer-inline')
  Color resolveForegroundColor(int cellColor) {
    final colorType = cellColor & CellColor.typeMask;
    final colorValue = cellColor & CellColor.valueMask;

    switch (colorType) {
      case CellColor.normal:
        return foregroundColor;
      case CellColor.named:
      case CellColor.palette:
        return _indexedColorOverrides[colorValue] ??
            _paletteColorOrDefault(colorValue, foregroundColor);
      case CellColor.rgb:
      default:
        return Color(colorValue | 0xFF000000);
    }
  }

  /// Get the effective background color for a cell from information encoded in
  /// [cellColor].
  @pragma('vm:prefer-inline')
  Color resolveBackgroundColor(int cellColor) {
    final colorType = cellColor & CellColor.typeMask;
    final colorValue = cellColor & CellColor.valueMask;

    switch (colorType) {
      case CellColor.normal:
        return backgroundColor;
      case CellColor.named:
      case CellColor.palette:
        return _indexedColorOverrides[colorValue] ??
            _paletteColorOrDefault(colorValue, backgroundColor);
      case CellColor.rgb:
      default:
        return Color(colorValue | 0xFF000000);
    }
  }

  Color _paletteColorOrDefault(int colorValue, Color defaultColor) {
    if (colorValue < 0 || colorValue >= _colorPalette.length) {
      return defaultColor;
    }
    return _colorPalette[colorValue];
  }
}

double _contrastRatio(Color first, Color second) {
  final firstLuminance = first.computeLuminance();
  final secondLuminance = second.computeLuminance();
  final lighter = max(firstLuminance, secondLuminance);
  final darker = min(firstLuminance, secondLuminance);
  return (lighter + 0.05) / (darker + 0.05);
}
