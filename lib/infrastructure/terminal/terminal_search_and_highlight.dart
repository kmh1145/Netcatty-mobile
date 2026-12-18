import 'dart:async';
import 'dart:collection';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:xterm2/xterm.dart';

import '../../domain/models/settings.dart';

/// Extracts searchable/highlightable text from a single [BufferLine] along with
/// UTF-16 offset -> cell column mappings.
({
  String text,
  List<int> charStartCols,
  List<int> charEndCols,
}) _extractLineWithColumns(BufferLine line, int viewWidth) {
  final end = line.getTrimmedLength(viewWidth);
  if (end <= 0) {
    return (text: '', charStartCols: const [], charEndCols: const []);
  }
  final text = StringBuffer();
  final charStartCols = <int>[];
  final charEndCols = <int>[];
  final hasCombining = line.hasCombiningCharacters;

  for (var col = 0; col < end; col++) {
    final codePoint = line.getCodePoint(col);
    final width = line.getWidth(col);
    final isWideSpacer = width == 0 && col > 0 && line.getWidth(col - 1) == 2;
    if (isWideSpacer) continue;

    final colSpan = width == 2 ? 2 : 1;
    final beforeLen = text.length;
    text.writeCharCode(codePoint == 0 ? 0x20 : codePoint);
    if (hasCombining) {
      final combining = line.getCombiningCharacters(col);
      if (combining != null) {
        text.write(combining);
      }
    }
    final afterLen = text.length;
    for (var u = beforeLen; u < afterLen; u++) {
      charStartCols.add(col);
      charEndCols.add(col + colSpan);
    }
  }

  return (
    text: text.toString(),
    charStartCols: charStartCols,
    charEndCols: charEndCols,
  );
}

class _CompiledHighlightRule {
  const _CompiledHighlightRule({
    required this.regex,
    this.foregroundColor,
    this.backgroundColor,
    required this.bold,
  });

  final RegExp regex;
  final Color? foregroundColor;
  final Color? backgroundColor;
  final bool bold;
}

class _CachedLineSpans {
  const _CachedLineSpans({
    required this.lineVersion,
    required this.revision,
    required this.spans,
  });

  final int lineVersion;
  final int revision;
  final List<TerminalLineHighlightSpan>? spans;
}

/// Evaluates user-configured keyword/regex highlight rules **only** on visible
/// terminal rows, backed by a bounded LRU cache keyed by [BufferLine] and its
/// mutation version counter.
class TerminalKeywordDecorator extends ChangeNotifier
    implements TerminalLineDecorator {
  TerminalKeywordDecorator({
    bool enabled = false,
    List<TerminalHighlightRule> rules = const [],
  }) {
    updateRules(enabled: enabled, rules: rules);
  }

  static const _maxCacheEntries = 512;
  static const _maxSpansPerLine = 64;

  bool _enabled = false;
  int _revision = 0;
  List<_CompiledHighlightRule> _compiled = const [];
  final LinkedHashMap<BufferLine, _CachedLineSpans> _cache =
      LinkedHashMap<BufferLine, _CachedLineSpans>.identity();

  bool get enabled => _enabled;

  void updateRules({
    required bool enabled,
    required List<TerminalHighlightRule> rules,
  }) {
    final compiled = <_CompiledHighlightRule>[];
    if (enabled) {
      for (final rule in rules) {
        if (!rule.enabled || rule.pattern.isEmpty) continue;
        if (rule.foregroundColorValue == null &&
            rule.backgroundColorValue == null &&
            !rule.bold) {
          continue;
        }
        try {
          final pattern =
              rule.isRegex ? rule.pattern : RegExp.escape(rule.pattern);
          final regex = RegExp(
            pattern,
            caseSensitive: rule.caseSensitive,
            unicode: true,
          );
          compiled.add(
            _CompiledHighlightRule(
              regex: regex,
              foregroundColor: rule.foregroundColorValue == null
                  ? null
                  : Color(rule.foregroundColorValue!),
              backgroundColor: rule.backgroundColorValue == null
                  ? null
                  : Color(rule.backgroundColorValue!),
              bold: rule.bold,
            ),
          );
        } on FormatException {
          // Ignore malformed user regexes safely.
        }
      }
    }
    _enabled = enabled;
    _compiled = compiled;
    _revision++;
    _cache.clear();
    notifyListeners();
  }

  @override
  List<TerminalLineHighlightSpan>? decorateLine(
    Buffer buffer,
    int lineIndex,
    BufferLine line,
  ) {
    if (!_enabled || _compiled.isEmpty || buffer.isAltBuffer) {
      return null;
    }

    final existing = _cache.remove(line);
    if (existing != null &&
        existing.lineVersion == line.version &&
        existing.revision == _revision) {
      _cache[line] = existing;
      return existing.spans;
    }

    var spans = _evaluateHighlightSpans(line, buffer.viewWidth);

    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[line] = _CachedLineSpans(
      lineVersion: line.version,
      revision: _revision,
      spans: spans,
    );
    return spans;
  }

  List<TerminalLineHighlightSpan>? _evaluateHighlightSpans(
    BufferLine line,
    int viewWidth,
  ) {
    final end = line.getTrimmedLength(viewWidth);
    if (end <= 0) return null;

    if (!line.hasCombiningCharacters) {
      var simple = true;
      var prevWidth = 1;
      for (var col = 0; col < end; col++) {
        final width = line.getWidth(col);
        final codePoint = line.getCodePoint(col);
        if (width == 2 ||
            (width == 0 && prevWidth == 2) ||
            codePoint > 0xFFFF) {
          simple = false;
          break;
        }
        prevWidth = width;
      }
      if (simple) {
        final buffer = StringBuffer();
        for (var col = 0; col < end; col++) {
          final codePoint = line.getCodePoint(col);
          buffer.writeCharCode(codePoint == 0 ? 0x20 : codePoint);
        }
        return _matchHighlightSpans(buffer.toString());
      }
    }

    final extracted = _extractLineWithColumns(line, viewWidth);
    if (extracted.text.isEmpty) return null;
    return _matchHighlightSpans(
      extracted.text,
      charStartCols: extracted.charStartCols,
      charEndCols: extracted.charEndCols,
    );
  }

  List<TerminalLineHighlightSpan>? _matchHighlightSpans(
    String text, {
    List<int>? charStartCols,
    List<int>? charEndCols,
  }) {
    if (text.isEmpty) return null;
    final found = <TerminalLineHighlightSpan>[];
    for (final rule in _compiled) {
      for (final match in rule.regex.allMatches(text)) {
        if (match.end <= match.start) continue;
        final int startCol;
        final int endCol;
        if (charStartCols != null && charEndCols != null) {
          if (match.start >= charStartCols.length ||
              match.end - 1 >= charEndCols.length) {
            continue;
          }
          startCol = charStartCols[match.start];
          endCol = charEndCols[match.end - 1];
        } else {
          startCol = match.start;
          endCol = match.end;
        }
        if (endCol <= startCol) continue;
        found.add(
          TerminalLineHighlightSpan(
            start: startCol,
            end: endCol,
            foregroundColor: rule.foregroundColor,
            backgroundColor: rule.backgroundColor,
            bold: rule.bold,
            priority: 0,
          ),
        );
        if (found.length >= _maxSpansPerLine) break;
      }
      if (found.length >= _maxSpansPerLine) break;
    }
    return found.isEmpty
        ? null
        : List<TerminalLineHighlightSpan>.unmodifiable(found);
  }

  @override
  void dispose() {
    _cache.clear();
    super.dispose();
  }
}

class TerminalSearchSegment {
  const TerminalSearchSegment({
    required this.line,
    required this.lineIndex,
    required this.startCol,
    required this.endCol,
  });

  final BufferLine line;
  final int lineIndex;
  final int startCol;
  final int endCol;
}

class TerminalBufferSearchHit {
  const TerminalBufferSearchHit({
    required this.segments,
    required this.text,
  });

  final List<TerminalSearchSegment> segments;
  final String text;

  BufferLine get primaryLine => segments.first.line;
  int get primaryCol => segments.first.startCol;

  int get resolvedLineIndex {
    final line = segments.first.line;
    if (line.attached) return line.index;
    return segments.first.lineIndex;
  }
}

/// Manages incremental / time-sliced search across a terminal's scrollback
/// buffer (up to 10,000 lines) with match navigation and live-output updates.
class TerminalSearchController extends ChangeNotifier {
  TerminalSearchController(
    this.terminal, {
    Color matchBackground = const Color(0x66FFD54F),
    Color activeBackground = const Color(0xCCFF8F00),
    Color activeForeground = const Color(0xFF111111),
  })  : _matchBackground = matchBackground,
        _activeBackground = activeBackground,
        _activeForeground = activeForeground;

  static const int maxResults = 5000;
  static const int _chunkLines = 350;

  final Terminal terminal;

  Color _matchBackground;
  Color _activeBackground;
  Color _activeForeground;

  bool _isOpen = false;
  String _query = '';
  bool _caseSensitive = false;
  bool _useRegex = false;
  String? _error;
  bool _isSearching = false;
  List<TerminalBufferSearchHit> _matches = const [];
  int _currentIndex = -1;
  int _searchGeneration = 0;
  Timer? _debounceTimer;
  Timer? _outputThrottleTimer;
  final Map<BufferLine, List<TerminalLineHighlightSpan>> _spansByLine =
      Map<BufferLine, List<TerminalLineHighlightSpan>>.identity();

  bool get isOpen => _isOpen;
  String get query => _query;
  bool get caseSensitive => _caseSensitive;
  bool get useRegex => _useRegex;
  String? get error => _error;
  bool get isSearching => _isSearching;
  List<TerminalBufferSearchHit> get matches => _matches;
  int get matchCount => _matches.length;
  int get currentIndex => _currentIndex;

  int? get activeMatchLineIndex {
    if (_currentIndex < 0 || _currentIndex >= _matches.length) return null;
    return _matches[_currentIndex].resolvedLineIndex;
  }

  void updateColors({
    required Color matchBackground,
    required Color activeBackground,
    required Color activeForeground,
  }) {
    if (_matchBackground == matchBackground &&
        _activeBackground == activeBackground &&
        _activeForeground == activeForeground) {
      return;
    }
    _matchBackground = matchBackground;
    _activeBackground = activeBackground;
    _activeForeground = activeForeground;
    _rebuildSpans();
    notifyListeners();
  }

  void open() {
    if (_isOpen) return;
    _isOpen = true;
    notifyListeners();
    if (_query.isNotEmpty) {
      unawaited(searchNow());
    }
  }

  void close() {
    if (!_isOpen) return;
    _isOpen = false;
    _debounceTimer?.cancel();
    _outputThrottleTimer?.cancel();
    _searchGeneration++;
    _isSearching = false;
    _matches = const [];
    _currentIndex = -1;
    _error = null;
    _spansByLine.clear();
    notifyListeners();
  }

  void setQuery(String value, {bool immediate = false}) {
    if (_query == value && !immediate) return;
    _query = value;
    _debounceTimer?.cancel();
    if (value.isEmpty) {
      _searchGeneration++;
      _isSearching = false;
      _matches = const [];
      _currentIndex = -1;
      _error = null;
      _spansByLine.clear();
      notifyListeners();
      return;
    }
    if (immediate) {
      unawaited(searchNow());
      return;
    }
    _debounceTimer = Timer(const Duration(milliseconds: 110), () {
      unawaited(searchNow());
    });
  }

  void toggleCaseSensitive() {
    _caseSensitive = !_caseSensitive;
    notifyListeners();
    if (_query.isNotEmpty) unawaited(searchNow());
  }

  void toggleUseRegex() {
    _useRegex = !_useRegex;
    notifyListeners();
    if (_query.isNotEmpty) unawaited(searchNow());
  }

  void next() {
    if (_matches.isEmpty) return;
    _currentIndex = (_currentIndex + 1) % _matches.length;
    _rebuildSpans();
    notifyListeners();
  }

  void previous() {
    if (_matches.isEmpty) return;
    _currentIndex = (_currentIndex - 1 + _matches.length) % _matches.length;
    _rebuildSpans();
    notifyListeners();
  }

  void onTerminalOutput() {
    if (!_isOpen || _query.isEmpty) return;
    if (_outputThrottleTimer?.isActive == true) return;
    _outputThrottleTimer = Timer(const Duration(milliseconds: 350), () {
      if (_isOpen && _query.isNotEmpty) {
        unawaited(searchNow(preserveSelection: true));
      }
    });
  }

  List<TerminalLineHighlightSpan>? spansForLine(BufferLine line) =>
      _spansByLine[line];

  Future<void> searchNow({bool preserveSelection = false}) async {
    final generation = ++_searchGeneration;
    if (_query.isEmpty) {
      _isSearching = false;
      _matches = const [];
      _currentIndex = -1;
      _error = null;
      _spansByLine.clear();
      notifyListeners();
      return;
    }

    final RegExp expression;
    try {
      final pattern = _useRegex ? _query : RegExp.escape(_query);
      expression = RegExp(
        pattern,
        caseSensitive: _caseSensitive,
        unicode: true,
      );
    } on FormatException catch (err) {
      _isSearching = false;
      _error = err.message;
      _matches = const [];
      _currentIndex = -1;
      _spansByLine.clear();
      notifyListeners();
      return;
    }

    final previousLine = preserveSelection &&
            _currentIndex >= 0 &&
            _currentIndex < _matches.length
        ? _matches[_currentIndex].primaryLine
        : null;
    final previousCol = preserveSelection &&
            _currentIndex >= 0 &&
            _currentIndex < _matches.length
        ? _matches[_currentIndex].primaryCol
        : null;

    _error = null;
    _isSearching = true;
    notifyListeners();

    final buffer = terminal.buffer;
    final lines = buffer.lines;
    final viewWidth = buffer.viewWidth;
    final results = <TerminalBufferSearchHit>[];
    var lineIndex = 0;
    var processedSinceYield = 0;

    while (lineIndex < lines.length && results.length < maxResults) {
      if (generation != _searchGeneration) return;

      final logicalText = StringBuffer();
      final segLines = <BufferLine>[];
      final segLineIndices = <int>[];
      final segCharStarts = <int>[];
      final segCharEnds = <int>[];

      while (lineIndex < lines.length) {
        final line = lines[lineIndex];
        final nextIndex = lineIndex + 1;
        final continues =
            nextIndex < lines.length && lines[nextIndex].isWrapped;
        final rowEnd = continues ? viewWidth : line.getTrimmedLength(viewWidth);
        final hasCombining = line.hasCombiningCharacters;

        for (var col = 0; col < rowEnd; col++) {
          final codePoint = line.getCodePoint(col);
          final width = line.getWidth(col);
          final isWideSpacer =
              width == 0 && col > 0 && line.getWidth(col - 1) == 2;
          if (isWideSpacer) continue;

          final colSpan = width == 2 ? 2 : 1;
          final beforeLen = logicalText.length;
          logicalText.writeCharCode(codePoint == 0 ? 0x20 : codePoint);
          if (hasCombining) {
            final combining = line.getCombiningCharacters(col);
            if (combining != null) logicalText.write(combining);
          }
          final afterLen = logicalText.length;
          for (var u = beforeLen; u < afterLen; u++) {
            segLines.add(line);
            segLineIndices.add(lineIndex);
            segCharStarts.add(col);
            segCharEnds.add(col + colSpan);
          }
        }

        lineIndex = nextIndex;
        processedSinceYield++;
        if (!continues) break;
      }

      if (logicalText.isNotEmpty && segLines.isNotEmpty) {
        final text = logicalText.toString();
        for (final match in expression.allMatches(text)) {
          if (match.end <= match.start) continue;
          if (match.start >= segLines.length ||
              match.end - 1 >= segLines.length) {
            continue;
          }
          final segments = _buildSegments(
            segLines: segLines,
            segLineIndices: segLineIndices,
            segCharStarts: segCharStarts,
            segCharEnds: segCharEnds,
            startOffset: match.start,
            endOffset: match.end,
          );
          if (segments.isEmpty) continue;
          results.add(
            TerminalBufferSearchHit(
              segments: segments,
              text: text.substring(match.start, match.end),
            ),
          );
          if (results.length >= maxResults) break;
        }
      }

      if (processedSinceYield >= _chunkLines && lineIndex < lines.length) {
        processedSinceYield = 0;
        await Future<void>.delayed(Duration.zero);
        if (generation != _searchGeneration) return;
      }
    }

    if (generation != _searchGeneration) return;

    _isSearching = false;
    _matches = List<TerminalBufferSearchHit>.unmodifiable(results);
    if (results.isEmpty) {
      _currentIndex = -1;
    } else if (previousLine != null && previousCol != null) {
      final foundIdx = results.indexWhere(
        (hit) =>
            identical(hit.primaryLine, previousLine) &&
            hit.primaryCol == previousCol,
      );
      _currentIndex = foundIdx >= 0 ? foundIdx : results.length - 1;
    } else {
      // Start at the latest (bottom-most) match so users see recent output first.
      _currentIndex = results.length - 1;
    }
    _rebuildSpans();
    notifyListeners();
  }

  List<TerminalSearchSegment> _buildSegments({
    required List<BufferLine> segLines,
    required List<int> segLineIndices,
    required List<int> segCharStarts,
    required List<int> segCharEnds,
    required int startOffset,
    required int endOffset,
  }) {
    final segments = <TerminalSearchSegment>[];
    var currentLine = segLines[startOffset];
    var currentLineIndex = segLineIndices[startOffset];
    var segStartCol = segCharStarts[startOffset];
    var segEndCol = segCharEnds[startOffset];

    for (var offset = startOffset + 1; offset < endOffset; offset++) {
      final line = segLines[offset];
      if (identical(line, currentLine)) {
        final colEnd = segCharEnds[offset];
        if (colEnd > segEndCol) segEndCol = colEnd;
      } else {
        segments.add(
          TerminalSearchSegment(
            line: currentLine,
            lineIndex: currentLineIndex,
            startCol: segStartCol,
            endCol: segEndCol,
          ),
        );
        currentLine = line;
        currentLineIndex = segLineIndices[offset];
        segStartCol = segCharStarts[offset];
        segEndCol = segCharEnds[offset];
      }
    }
    segments.add(
      TerminalSearchSegment(
        line: currentLine,
        lineIndex: currentLineIndex,
        startCol: segStartCol,
        endCol: segEndCol,
      ),
    );
    return segments;
  }

  void _rebuildSpans() {
    _spansByLine.clear();
    for (var i = 0; i < _matches.length; i++) {
      final isCurrent = i == _currentIndex;
      final hit = _matches[i];
      for (final seg in hit.segments) {
        final list = _spansByLine.putIfAbsent(
          seg.line,
          () => <TerminalLineHighlightSpan>[],
        );
        list.add(
          TerminalLineHighlightSpan(
            start: seg.startCol,
            end: seg.endCol,
            backgroundColor: isCurrent ? _activeBackground : _matchBackground,
            foregroundColor: isCurrent ? _activeForeground : null,
            priority: isCurrent ? 2 : 1,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _outputThrottleTimer?.cancel();
    _searchGeneration++;
    _spansByLine.clear();
    super.dispose();
  }
}

/// Combines visible-line keyword highlighting (priority 0) with active buffer
/// search matches (priority 1 and 2).
class CompositeTerminalLineDecorator extends ChangeNotifier
    implements TerminalLineDecorator {
  CompositeTerminalLineDecorator({
    required this.keywordDecorator,
    required this.searchController,
  }) {
    keywordDecorator.addListener(_forward);
    searchController.addListener(_forward);
  }

  final TerminalKeywordDecorator keywordDecorator;
  final TerminalSearchController searchController;

  void _forward() => notifyListeners();

  @override
  List<TerminalLineHighlightSpan>? decorateLine(
    Buffer buffer,
    int lineIndex,
    BufferLine line,
  ) {
    final keywordSpans = keywordDecorator.decorateLine(buffer, lineIndex, line);
    final searchSpans = searchController.spansForLine(line);
    if (keywordSpans == null || keywordSpans.isEmpty) return searchSpans;
    if (searchSpans == null || searchSpans.isEmpty) return keywordSpans;
    return <TerminalLineHighlightSpan>[...keywordSpans, ...searchSpans];
  }

  @override
  void dispose() {
    keywordDecorator.removeListener(_forward);
    searchController.removeListener(_forward);
    super.dispose();
  }
}
