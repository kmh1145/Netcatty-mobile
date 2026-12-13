import 'dart:math' as math;

import 'package:xterm2/xterm.dart';

import 'shell_tokenizer.dart';
import 'terminal_prompt_security.dart';

class PromptDetectionResult {
  const PromptDetectionResult({
    required this.isAtPrompt,
    required this.promptText,
    required this.userInput,
    required this.cursorOffset,
  });

  static const none = PromptDetectionResult(
    isAtPrompt: false,
    promptText: '',
    userInput: '',
    cursorOffset: 0,
  );

  final bool isAtPrompt;
  final String promptText;
  final String userInput;
  final int cursorOffset;

  PromptDetectionResult copyWith({
    bool? isAtPrompt,
    String? promptText,
    String? userInput,
    int? cursorOffset,
  }) =>
      PromptDetectionResult(
        isAtPrompt: isAtPrompt ?? this.isAtPrompt,
        promptText: promptText ?? this.promptText,
        userInput: userInput ?? this.userInput,
        cursorOffset: cursorOffset ?? this.cursorOffset,
      );
}

class AlignedPromptResult {
  const AlignedPromptResult({
    required this.prompt,
    required this.alignedTyped,
    this.allowExternalProviders = true,
  });

  final PromptDetectionResult prompt;
  final String? alignedTyped;
  final bool allowExternalProviders;
}

bool isPuaChar(String ch) {
  if (ch.isEmpty) return false;
  final code = ch.codeUnitAt(0);
  return code >= 0xE000 && code <= 0xF8FF;
}

final _themedMarkers =
    RegExp(r'[\u276F\u276E\u2192\u279C\u27A4\u27E9\u00BB\u203A]');
final _windowsPromptRe = RegExp(
  r'^(?:PS\s+(?:(?:Microsoft\.PowerShell\.Core\\)?FileSystem::)?'
  r'(?:[A-Za-z][\w.-]*:[\\/]|\\\\[^\\\s]+\\[^\\<>\r\n]+(?:\\|(?=>)))|'
  r'(?:[A-Za-z]:[\\/]|\\\\[^\\\s]+\\[^\\<>\r\n]+(?:\\|(?=>))))[^<>\r\n]*> ?',
  caseSensitive: false,
);

String _sliceLineBeforeCursor(String text, int cursorX) {
  if (cursorX <= 0) return '';
  final buffer = StringBuffer();
  var col = 0;
  for (final rune in text.runes) {
    if (col >= cursorX) break;
    final width = _runeCellWidth(rune);
    if (col + width > cursorX && width > 1) break;
    buffer.writeCharCode(rune);
    col += width;
  }
  return buffer.toString();
}

String _sliceLineAfterCursor(String text, int cursorX) {
  if (cursorX <= 0) return text;
  final buffer = StringBuffer();
  var col = 0;
  for (final rune in text.runes) {
    if (col >= cursorX) {
      buffer.writeCharCode(rune);
    }
    col += _runeCellWidth(rune);
  }
  return buffer.toString();
}

int _runeCellWidth(int rune) {
  if (rune < 32 || (rune >= 0x7f && rune < 0xa0)) return 0;
  if (rune >= 0x1100 &&
      (rune <= 0x115f ||
          rune == 0x2329 ||
          rune == 0x232a ||
          (rune >= 0x2e80 && rune <= 0xa4cf && rune != 0x303f) ||
          (rune >= 0xac00 && rune <= 0xd7a3) ||
          (rune >= 0xf900 && rune <= 0xfaff) ||
          (rune >= 0xfe10 && rune <= 0xfe19) ||
          (rune >= 0xfe30 && rune <= 0xfe6f) ||
          (rune >= 0xff00 && rune <= 0xff60) ||
          (rune >= 0xffe0 && rune <= 0xffe6) ||
          (rune >= 0x1f300 && rune <= 0x1faff) ||
          (rune >= 0x20000 && rune <= 0x3fffd))) {
    return 2;
  }
  return 1;
}

int stringCellWidth(String text) {
  var width = 0;
  for (final rune in text.runes) {
    width += _runeCellWidth(rune);
  }
  return width;
}

String? _getWrappedCursorPrefix(Terminal terminal) {
  final buffer = terminal.buffer;
  final cursorY = buffer.absoluteCursorY;
  final cursorX = buffer.cursorX;
  final lines = buffer.lines;
  if (cursorY < 0 || cursorY >= lines.length) return null;
  final line = lines[cursorY];
  if (!line.isWrapped) return null;

  var promptRow = cursorY - 1;
  while (promptRow >= 0) {
    if (!lines[promptRow].isWrapped) break;
    promptRow--;
  }
  if (promptRow < 0) return null;

  final sb = StringBuffer();
  for (var row = promptRow; row < cursorY && sb.length < 2048; row++) {
    sb.write(lines[row].getText());
  }
  sb.write(_sliceLineBeforeCursor(line.getText(), cursorX));
  return sb.toString();
}

String? _getCursorLinePrefix(Terminal terminal) {
  final buffer = terminal.buffer;
  final cursorY = buffer.absoluteCursorY;
  final lines = buffer.lines;
  if (cursorY < 0 || cursorY >= lines.length) return null;
  return _sliceLineBeforeCursor(lines[cursorY].getText(), buffer.cursorX);
}

/// Returns true if the cursor currently has trailing non-whitespace text on
/// the same line (cursor is mid-line rather than at the end of input).
bool hasTextAfterCursor(Terminal terminal) {
  final buffer = terminal.buffer;
  final cursorY = buffer.absoluteCursorY;
  final lines = buffer.lines;
  if (cursorY < 0 || cursorY >= lines.length) return false;
  final after = _sliceLineAfterCursor(lines[cursorY].getText(), buffer.cursorX)
      .trimRight();
  return after.isNotEmpty;
}

bool _isThemedPromptText(String promptText) {
  for (var i = 0; i < promptText.length; i++) {
    if (isPuaChar(promptText[i])) return true;
  }
  return _themedMarkers.hasMatch(promptText);
}

bool _isPromptPathDecoration(String trimmed) =>
    trimmed == '~' ||
    trimmed.startsWith('~/') ||
    trimmed.startsWith('/') ||
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(trimmed) ||
    trimmed.contains('\\');

bool _isPromptBareDirectoryText(String trimmed) =>
    !trimmed.startsWith('./') &&
    !trimmed.startsWith('../') &&
    RegExp(r'^[\w.-]+$').hasMatch(trimmed);

bool _isPromptStatusToken(String token) =>
    RegExp(r'^git:\([^)]*\)$').hasMatch(token) ||
    RegExp(r'^[+$#%>!?*]$').hasMatch(token) ||
    token == '\u2717' ||
    token == '\u2714';

bool _isPromptStatusText(String trimmed) {
  final parts = trimmed.split(RegExp(r'\s+'));
  if (parts.length < 2) return false;
  final first = parts.first;
  if (!_isPromptBareDirectoryText(first) && !_isPromptPathDecoration(first)) {
    return false;
  }
  return parts.skip(1).every(_isPromptStatusToken);
}

bool _startsWithCommonShellCommand(String text) {
  final match = RegExp(r'^[\w.-]+(?=\s|$)').firstMatch(text.trimLeft());
  final cmd = match?.group(0);
  return cmd != null && commonShellCommands.contains(cmd);
}

bool _isEmbeddedPromptMarkerAt(String lineText, int markerIndex) {
  if (markerIndex <= 0) return false;
  final marker = lineText[markerIndex];
  if (marker != '#' && marker != '%' && marker != '>' && marker != r'$') {
    return false;
  }
  final prev = lineText[markerIndex - 1];
  return !RegExp(r'[\s~:\])}]').hasMatch(prev);
}

int _getBoundaryMarkerIndex(String lineText, int boundary) {
  if (boundary <= 0) return -1;
  return lineText[boundary - 1] == ' ' ? boundary - 2 : boundary - 1;
}

bool _isEmbeddedPromptMarker(String lineText, int boundary) =>
    _isEmbeddedPromptMarkerAt(
        lineText, _getBoundaryMarkerIndex(lineText, boundary));

bool _isSpacedPromptSegment(String lineText, int boundary) {
  final markerIndex = _getBoundaryMarkerIndex(lineText, boundary);
  if (markerIndex <= 0 || markerIndex + 1 >= lineText.length) return false;
  return lineText[markerIndex - 1] == ' ' && lineText[markerIndex + 1] == ' ';
}

bool _isSpecificShellPromptCandidate(
  String promptText, {
  bool allowGreaterThanTerminator = false,
}) {
  if (isProgramInputPromptText(promptText)) return true;
  final trimmed = promptText.trim();
  if (!allowGreaterThanTerminator &&
      (trimmed.endsWith('>') || trimmed.endsWith('\u203A'))) {
    return false;
  }
  return trimmed.length >= 6 && RegExp(r'[@:\\/~\])]').hasMatch(trimmed);
}

bool _isLikelyNoSpaceShellPromptText(String promptText) {
  final trimmed = promptText.trim();
  if (RegExp(r'^root[#%\$]$').hasMatch(trimmed)) return true;
  if (trimmed.length < 3) return false;
  final marker = trimmed[trimmed.length - 1];
  if (!promptChars.contains(marker) && !isPuaChar(marker)) return false;
  final prev = trimmed[trimmed.length - 2];
  return RegExp(r'[~:/\\\])]').hasMatch(prev);
}

bool _hasSwallowedCommandAfterPrompt(String promptText, int promptBoundary) {
  final candidate = promptText.substring(0, promptBoundary).trimRight();
  final finalIndex = candidate.length - 1;
  if (finalIndex < 0) return false;
  final finalChar = candidate[finalIndex];
  for (var i = 0; i < finalIndex; i++) {
    final ch = candidate[i];
    if (!promptChars.contains(ch) && !isPuaChar(ch)) continue;
    final nextChar = candidate[i + 1];
    if (nextChar == ' ') continue;
    final earlierPrompt = candidate.substring(0, i + 1);
    if (_isLikelyNoSpaceShellPromptText(earlierPrompt)) return true;
    if (_isEmbeddedPromptMarkerAt(candidate, i)) continue;
    if (!_isSpecificShellPromptCandidate(earlierPrompt)) continue;
    if (promptChars.contains(nextChar) || isPuaChar(nextChar)) return true;
    if (_startsWithCommonShellCommand(candidate.substring(i + 1))) return true;
    if (finalChar != r'$') return true;
  }
  return false;
}

bool _canSupersedeThemedPromptBoundary(
  String lineText,
  int previousBoundary,
  int markerIndex,
) {
  if (!_isThemedPromptText(lineText.substring(0, previousBoundary))) {
    return false;
  }
  final rawBetween = lineText.substring(previousBoundary, markerIndex);
  final between = rawBetween.trim();
  return between.isEmpty ||
      _isPromptPathDecoration(between) ||
      _isPromptStatusText(between) ||
      (RegExp(r'^\s').hasMatch(rawBetween) &&
          _isPromptBareDirectoryText(between));
}

bool _canPromptMarkerSupersedePreviousBoundary(String ch) =>
    ch == r'$' || ch == '#' || ch == '%' || ch == '>' || ch == '\u203A';

int _findWindowsPathPromptBoundary(String lineText) {
  final match = _windowsPromptRe.firstMatch(lineText);
  return match?.group(0)?.length ?? -1;
}

int _findProgramInputPromptBoundary(String lineText) {
  final scanLimit = math.min(lineText.trimRight().length, 200);
  var last = -1;
  for (var i = 0; i < scanLimit; i++) {
    final ch = lineText[i];
    if (ch != ':' && ch != '\uFF1A') continue;
    final next = i + 1 < lineText.length ? lineText[i + 1] : null;
    if (next != null && next != ' ') continue;
    final boundary = next == ' ' ? i + 2 : i + 1;
    if (_colonLabelTextCheck(lineText.substring(0, boundary))) {
      last = boundary;
    }
  }
  return last;
}

bool _colonLabelTextCheck(String text) {
  if (isProgramInputPromptText(text)) return true;
  if (text.isEmpty || text.length > 80) return false;
  if (isSensitiveTerminalChallenge(text)) return false;
  final trimmedEnd = text.trimRight();
  if (trimmedEnd.isEmpty) return false;
  final marker = trimmedEnd[trimmedEnd.length - 1];
  if (marker != ':' && marker != '\uFF1A') return false;
  final label = trimmedEnd.substring(0, trimmedEnd.length - 1).trim();
  return RegExp(r"^[\p{L}\p{N}][\p{L}\p{N} ._'()-]{0,59}$", unicode: true)
          .hasMatch(label) &&
      !_startsWithCommonShellCommand(label);
}

int findPromptBoundary(String lineText) {
  final windowsBoundary = _findWindowsPathPromptBoundary(lineText);
  if (windowsBoundary >= 0) return windowsBoundary;

  final lineLen = lineText.trimRight().length;
  final scanLimit = math.min(lineLen, 200);
  var lastStandardBoundary = -1;
  var lastPuaBoundary = -1;
  final ambiguousScanLimit =
      math.min(scanLimit, math.max(40, (lineLen * 0.6).floor()));

  for (var i = 0; i < scanLimit; i++) {
    final ch = lineText[i];
    final isStandard = promptChars.contains(ch);
    final isPua = !isStandard && isPuaChar(ch);
    if (!isStandard && !isPua) continue;

    if ((ch == '>' || ch == '\u203A') && i >= ambiguousScanLimit) continue;
    if ((ch == '>' || ch == '\u203A') &&
        lastStandardBoundary >= 0 &&
        RegExp(r'\s').hasMatch(lineText.substring(0, i).trim()) &&
        !_isEmbeddedPromptMarker(lineText, lastStandardBoundary) &&
        !_canSupersedeThemedPromptBoundary(lineText, lastStandardBoundary, i)) {
      continue;
    }

    final nextChar = i + 1 < lineText.length ? lineText[i + 1] : null;
    if (nextChar != null && nextChar != ' ') {
      if (ch == '>' &&
          i > 1 &&
          (lineText[i - 1] == '\\' ||
              lineText[i - 1] == '/' ||
              RegExp(r'^[A-Za-z]:').hasMatch(lineText))) {
        // Windows path prompt
      } else {
        continue;
      }
    }

    if (ch == r'$') {
      final prefixBeforeDollar = lineText.substring(0, i);
      final prev = i > 0 ? lineText[i - 1] : '';
      final isRootOrSlashPathPrompt = prev == '/' &&
          !prefixBeforeDollar.contains('://') &&
          (prefixBeforeDollar == '/' ||
              RegExp(r'(?:^|\s)[\w.@-]+:\/(?:[^\s]*\/)?$')
                  .hasMatch(prefixBeforeDollar));
      if (i > 0) {
        if (prev == '=' ||
            prev == ':' ||
            (prev == '/' && !isRootOrSlashPathPrompt)) {
          continue;
        }
      }
      final seenSpaceBeforeDollar = prefixBeforeDollar.contains(' ');
      if (seenSpaceBeforeDollar) {
        if (i > 0 &&
            (prev == ']' ||
                prev == ')' ||
                prev == ' ' ||
                prev == '~' ||
                isRootOrSlashPathPrompt)) {
          // Likely bracketed/host prompt ending
        } else {
          continue;
        }
      }
    }

    final boundary = nextChar == ' ' ? i + 2 : i + 1;
    final candidatePromptText = lineText.substring(0, boundary);
    if (isStandard &&
        _hasSwallowedCommandAfterPrompt(candidatePromptText, boundary)) {
      continue;
    }
    if (isStandard && lastStandardBoundary >= 0) {
      final themedSupersede = _canSupersedeThemedPromptBoundary(
        lineText,
        lastStandardBoundary,
        _getBoundaryMarkerIndex(lineText, boundary),
      );
      final canSupersede = _canPromptMarkerSupersedePreviousBoundary(ch) &&
          (_isEmbeddedPromptMarker(lineText, lastStandardBoundary) ||
              _isSpacedPromptSegment(lineText, lastStandardBoundary) ||
              themedSupersede) &&
          (themedSupersede ||
              _isSpecificShellPromptCandidate(
                candidatePromptText,
                allowGreaterThanTerminator: ch == '>' || ch == '\u203A',
              ));
      if (!canSupersede) continue;
    }

    if (isStandard) {
      lastStandardBoundary = boundary;
    } else {
      lastPuaBoundary = boundary;
    }
  }

  if (lastStandardBoundary >= 0) return lastStandardBoundary;
  if (lastPuaBoundary >= 0) return lastPuaBoundary;
  return _findProgramInputPromptBoundary(lineText);
}

PromptDetectionResult detectPromptFromLine(String logicalLineBeforeCursor) {
  if (logicalLineBeforeCursor.isEmpty) return PromptDetectionResult.none;
  if (isSensitiveTerminalChallenge(logicalLineBeforeCursor) ||
      isNonPromptLine(logicalLineBeforeCursor)) {
    return PromptDetectionResult.none;
  }
  final boundary = findPromptBoundary(logicalLineBeforeCursor);
  if (boundary < 0) return PromptDetectionResult.none;
  final promptText = logicalLineBeforeCursor.substring(0, boundary);
  final userInput = logicalLineBeforeCursor.substring(boundary);
  return PromptDetectionResult(
    isAtPrompt: true,
    promptText: promptText,
    userInput: userInput,
    cursorOffset: userInput.length,
  );
}

PromptDetectionResult detectPrompt(Terminal terminal) {
  if (terminal.isUsingAltBuffer) return PromptDetectionResult.none;
  final prefix =
      _getWrappedCursorPrefix(terminal) ?? _getCursorLinePrefix(terminal);
  if (prefix == null) return PromptDetectionResult.none;
  return detectPromptFromLine(prefix);
}

bool _endsWithStandardShellPrompt(String promptText) {
  final trimmed = promptText.trimRight();
  if (trimmed.isEmpty) return false;
  final ch = trimmed[trimmed.length - 1];
  return ch == r'$' || ch == '#' || ch == '%';
}

bool _endsWithHostStyleGreaterThanPrompt(String promptText) {
  final trimmed = promptText.trimRight();
  if (!trimmed.endsWith('>')) return false;
  final name = trimmed.substring(0, trimmed.length - 1).trim();
  return RegExp(r'^[\w.-]+$').hasMatch(name) &&
      !RegExp(r'^(?:test|admin|local|config)$', caseSensitive: false)
          .hasMatch(name);
}

bool _endsWithWindowsPathGreaterThanPrompt(String promptText) {
  final trimmed = promptText.trimRight();
  if (!trimmed.endsWith('>')) return false;
  final before = trimmed.substring(0, trimmed.length - 1).trimRight();
  return RegExp(r'^[A-Za-z]:[\\/]').hasMatch(before) ||
      RegExp(r'^PS\s+[A-Za-z]:[\\/]', caseSensitive: false).hasMatch(before);
}

bool _allowsShortPromptEcho(String promptText) =>
    _endsWithStandardShellPrompt(promptText) ||
    _endsWithHostStyleGreaterThanPrompt(promptText) ||
    _endsWithWindowsPathGreaterThanPrompt(promptText);

bool _isReliableTypedPrefix(
  String echoedInput,
  String typedBuffer, {
  bool allowShortEcho = false,
}) {
  if (!typedBuffer.startsWith(echoedInput)) return false;
  if (allowShortEcho &&
      typedBuffer.trim().length <= 2 &&
      echoedInput.trim().isNotEmpty) {
    return true;
  }
  return echoedInput.length >= math.max(4, typedBuffer.length - 2) ||
      (echoedInput.endsWith(' ') && echoedInput.trim().length >= 2) ||
      (echoedInput.contains(' ') && echoedInput.length >= 4);
}

PromptDetectionResult _reconcilePromptWithTypedInput(
  PromptDetectionResult prompt,
  String typedInput,
) {
  if (!prompt.isAtPrompt || typedInput.isEmpty) return prompt;
  if (prompt.userInput == typedInput) return prompt;
  if (prompt.userInput.length > typedInput.length &&
      prompt.userInput.endsWith(typedInput)) {
    final extra = prompt.userInput
        .substring(0, prompt.userInput.length - typedInput.length);
    if (_isThemedPromptText(prompt.promptText) &&
        !_startsWithCommonShellCommand(extra)) {
      return PromptDetectionResult(
        isAtPrompt: true,
        promptText: prompt.promptText + extra,
        userInput: typedInput,
        cursorOffset: typedInput.length,
      );
    }
  }
  return prompt;
}

AlignedPromptResult getAlignedPrompt(
  Terminal? terminal,
  String typedBuffer,
  bool typedReliable,
) {
  if (terminal == null) {
    return const AlignedPromptResult(
      prompt: PromptDetectionResult.none,
      alignedTyped: null,
    );
  }
  final raw = detectPrompt(terminal);
  if (!typedReliable || typedBuffer.isEmpty) {
    return AlignedPromptResult(prompt: raw, alignedTyped: null);
  }

  if (raw.isAtPrompt) {
    if (raw.userInput == typedBuffer) {
      return AlignedPromptResult(prompt: raw, alignedTyped: typedBuffer);
    }
    if (raw.userInput.length > typedBuffer.length &&
        raw.userInput.endsWith(typedBuffer)) {
      final reconciled = _reconcilePromptWithTypedInput(raw, typedBuffer);
      if (!identical(reconciled, raw)) {
        return AlignedPromptResult(
            prompt: reconciled, alignedTyped: typedBuffer);
      }
      return AlignedPromptResult(prompt: raw, alignedTyped: null);
    }
    if (raw.userInput.isNotEmpty &&
        typedBuffer.length > raw.userInput.length &&
        _isReliableTypedPrefix(
          raw.userInput,
          typedBuffer,
          allowShortEcho: _allowsShortPromptEcho(raw.promptText),
        )) {
      return AlignedPromptResult(
        prompt: raw.copyWith(
          userInput: typedBuffer,
          cursorOffset: typedBuffer.length,
        ),
        alignedTyped: typedBuffer,
      );
    }
    if (raw.userInput.trim().isEmpty &&
        (_allowsShortPromptEcho(raw.promptText) ||
            _isThemedPromptText(raw.promptText))) {
      return AlignedPromptResult(
        prompt: raw.copyWith(
          userInput: typedBuffer,
          cursorOffset: typedBuffer.length,
        ),
        alignedTyped: null,
        allowExternalProviders: false,
      );
    }
  }

  return AlignedPromptResult(prompt: raw, alignedTyped: null);
}

String? resolveAutocompleteQueryInput(
  PromptDetectionResult prompt,
  String typedBuffer,
  bool typedBufferReliable,
) {
  if (!prompt.isAtPrompt) return null;
  if (typedBufferReliable &&
      (typedBuffer.startsWith(prompt.userInput) ||
          prompt.userInput.startsWith(typedBuffer))) {
    return typedBuffer;
  }
  return prompt.userInput;
}

bool isWindowsShellLineInput(String os, [String? promptText]) {
  if (os == 'windows') return true;
  return promptText != null &&
      RegExp(r'(?:^|\s)[A-Za-z]:\\').hasMatch(promptText);
}

String computeLivePreviewWrite({
  required String currentLine,
  required String candidate,
  required String os,
  String? promptText,
}) {
  if (candidate == currentLine) return '';
  if (candidate.startsWith(currentLine)) {
    return candidate.substring(currentLine.length);
  }
  final clear = isWindowsShellLineInput(os, promptText)
      ? '\b' * currentLine.length
      : '\x15';
  return '$clear$candidate';
}

String? computeAutocompleteAcceptWrite({
  required PromptDetectionResult prompt,
  required String typedBuffer,
  required bool typedBufferReliable,
  required String candidate,
  required String os,
  bool execute = false,
  bool allowLineReplacement = true,
}) {
  final currentLine = resolveAutocompleteQueryInput(
    prompt,
    typedBuffer,
    typedBufferReliable,
  );
  if (currentLine == null) return null;
  if (!candidate.startsWith(currentLine) && !allowLineReplacement) {
    return null;
  }
  final body = computeLivePreviewWrite(
    currentLine: currentLine,
    candidate: candidate,
    os: os,
    promptText: prompt.promptText,
  );
  if (!execute) return body;
  return body.isNotEmpty ? '$body\r' : '\r';
}

String computeSnippetAcceptClearSequence({
  required String? line,
  required String os,
  required String promptText,
  String? snippetLabel,
}) {
  final value = line ?? '';
  if (value.isEmpty) return '';

  String? matchedLabelSuffix;
  if (snippetLabel != null && snippetLabel.isNotEmpty) {
    final label = snippetLabel.toLowerCase();
    for (var start = 0; start < value.length; start++) {
      if (start > 0 && !RegExp(r'\s').hasMatch(value[start - 1])) continue;
      final suffix = value.substring(start);
      if (label.startsWith(suffix.toLowerCase())) {
        matchedLabelSuffix = suffix;
        break;
      }
    }
  }

  final tokens = tokenizeShellLike(value);
  final currentWord = tokens.isEmpty ? '' : tokens.last;
  final wordIndex = tokens.length - 1;
  final replaceWord = matchedLabelSuffix != null
      ? matchedLabelSuffix != value
      : currentWord.isNotEmpty &&
          value.endsWith(currentWord) &&
          (wordIndex > 0 || isProgramInputPromptText(promptText));
  if (replaceWord) {
    final eraseChar = isWindowsShellLineInput(os, promptText) ? '\b' : '\x7f';
    final count = (matchedLabelSuffix ?? currentWord).runes.length;
    return eraseChar * count;
  }
  return isWindowsShellLineInput(os, promptText) ? '\b' * value.length : '\x15';
}

String? getCommandToRecordOnEnter(
  PromptDetectionResult livePrompt,
  String? alignedTyped,
  String typedBuffer,
  bool typedBufferReliable,
) {
  if (!livePrompt.isAtPrompt) return null;
  if (isProgramInputPromptText(livePrompt.promptText)) return null;
  final aligned = alignedTyped?.trim();
  if (aligned != null && aligned.isNotEmpty) return aligned;

  final reliableTyped = typedBufferReliable ? typedBuffer.trim() : '';
  final liveCommand = livePrompt.userInput.trim();
  if (liveCommand.isEmpty && reliableTyped.isNotEmpty) {
    return isNonPromptLine('${livePrompt.promptText}$reliableTyped')
        ? null
        : reliableTyped;
  }
  if (liveCommand.isEmpty) return null;

  if (typedBufferReliable &&
      typedBuffer.trim().isNotEmpty &&
      typedBuffer.length > livePrompt.userInput.length &&
      typedBuffer.startsWith(livePrompt.userInput)) {
    return null;
  }
  return liveCommand;
}

String? extractPosixCwdFromPrompt(String promptText) {
  final trimmed =
      promptText.trimRight().replaceFirst(RegExp(r'[#$%>]\s*$'), '');
  if (trimmed.isEmpty) return null;

  final patterns = [
    RegExp(r':(\/[^\s\]]*|~(?:\/[^\s\]]*)?)$'),
    RegExp(r'\s(\/[^\s\]]*|~(?:\/[^\s\]]*)?)\]$'),
    RegExp(r'(^|[\s:])(\/[^\s\]]*|~(?:\/[^\s\]]*)?)$'),
  ];
  for (final pattern in patterns) {
    final match = pattern.firstMatch(trimmed);
    if (match == null) continue;
    final candidate = match.group(match.groupCount);
    if (candidate != null &&
        (candidate == '/' ||
            candidate.startsWith('/') ||
            candidate == '~' ||
            candidate.startsWith('~/'))) {
      return candidate;
    }
  }
  return null;
}

String? resolveAutocompleteCwd({
  required String promptText,
  required String currentWord,
  required String? fallbackCwd,
  required String os,
}) {
  if (os == 'windows') return fallbackCwd;
  final normalizedWord =
      currentWord.trim().replaceFirst(RegExp(r'''^['"]'''), '');
  if (normalizedWord.startsWith('/') || normalizedWord.startsWith('~/')) {
    return fallbackCwd;
  }
  final promptCwd = extractPosixCwdFromPrompt(promptText);
  if (promptCwd == null) return fallbackCwd;
  if (promptCwd.startsWith('/') ||
      promptCwd == '~' ||
      promptCwd.startsWith('~/')) {
    return promptCwd;
  }
  return fallbackCwd;
}
