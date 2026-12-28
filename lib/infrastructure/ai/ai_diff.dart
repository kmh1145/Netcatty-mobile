import 'dart:math' as math;

enum AiDiffLineKind { hunkHeader, context, added, removed }

class AiDiffLine {
  const AiDiffLine({
    required this.kind,
    required this.text,
    this.oldLine,
    this.newLine,
  });

  final AiDiffLineKind kind;
  final String text;
  final int? oldLine;
  final int? newLine;
}

class AiDiffResult {
  const AiDiffResult({
    required this.lines,
    required this.additions,
    required this.deletions,
  });

  final List<AiDiffLine> lines;
  final int additions;
  final int deletions;

  bool get identical => additions == 0 && deletions == 0;

  String toUnifiedText({String path = 'file'}) {
    if (identical) return '--- a/$path\n+++ b/$path\n(no changes)';
    final out = StringBuffer('--- a/$path\n+++ b/$path\n');
    for (final line in lines) {
      switch (line.kind) {
        case AiDiffLineKind.hunkHeader:
          out.writeln(line.text);
        case AiDiffLineKind.context:
          out.writeln(' ${line.text}');
        case AiDiffLineKind.added:
          out.writeln('+${line.text}');
        case AiDiffLineKind.removed:
          out.writeln('-${line.text}');
      }
    }
    return out.toString().trimRight();
  }
}

/// Computes a compact unified line diff between [before] and [after].
///
/// Caps DP table size for very large files by falling back to a prefix/suffix
/// trim + replacement hunk so mobile UI stays fast and responsive.
AiDiffResult computeUnifiedDiff(
  String before,
  String after, {
  int contextLines = 3,
}) {
  if (before == after) {
    return const AiDiffResult(lines: [], additions: 0, deletions: 0);
  }
  final oldLines = _splitLines(before);
  final newLines = _splitLines(after);

  // Trim shared prefix and suffix first to keep the LCS table small.
  var prefix = 0;
  final minLen = math.min(oldLines.length, newLines.length);
  while (prefix < minLen && oldLines[prefix] == newLines[prefix]) {
    prefix++;
  }
  var oldEnd = oldLines.length;
  var newEnd = newLines.length;
  while (oldEnd > prefix &&
      newEnd > prefix &&
      oldLines[oldEnd - 1] == newLines[newEnd - 1]) {
    oldEnd--;
    newEnd--;
  }

  final raw = <AiDiffLine>[];
  for (var i = 0; i < prefix; i++) {
    raw.add(AiDiffLine(
      kind: AiDiffLineKind.context,
      text: oldLines[i],
      oldLine: i + 1,
      newLine: i + 1,
    ));
  }

  final midOld = oldLines.sublist(prefix, oldEnd);
  final midNew = newLines.sublist(prefix, newEnd);
  var additions = 0;
  var deletions = 0;

  if (midOld.length * midNew.length <= 250000) {
    final ops = _lcsDiff(midOld, midNew, prefix + 1, prefix + 1);
    for (final op in ops) {
      if (op.kind == AiDiffLineKind.added) additions++;
      if (op.kind == AiDiffLineKind.removed) deletions++;
      raw.add(op);
    }
  } else {
    for (var i = 0; i < midOld.length; i++) {
      deletions++;
      raw.add(AiDiffLine(
        kind: AiDiffLineKind.removed,
        text: midOld[i],
        oldLine: prefix + i + 1,
      ));
    }
    for (var i = 0; i < midNew.length; i++) {
      additions++;
      raw.add(AiDiffLine(
        kind: AiDiffLineKind.added,
        text: midNew[i],
        newLine: prefix + i + 1,
      ));
    }
  }

  final suffixLen = oldLines.length - oldEnd;
  for (var i = 0; i < suffixLen; i++) {
    raw.add(AiDiffLine(
      kind: AiDiffLineKind.context,
      text: oldLines[oldEnd + i],
      oldLine: oldEnd + i + 1,
      newLine: newEnd + i + 1,
    ));
  }

  // Filter down to hunks around changed lines.
  final changedIndices = <int>[
    for (var i = 0; i < raw.length; i++)
      if (raw[i].kind != AiDiffLineKind.context) i,
  ];
  if (changedIndices.isEmpty) {
    return const AiDiffResult(lines: [], additions: 0, deletions: 0);
  }

  final hunks = <(int start, int end)>[];
  var curStart = math.max(0, changedIndices.first - contextLines);
  var curEnd = math.min(raw.length - 1, changedIndices.first + contextLines);
  for (final idx in changedIndices.skip(1)) {
    final nextStart = math.max(0, idx - contextLines);
    final nextEnd = math.min(raw.length - 1, idx + contextLines);
    if (nextStart <= curEnd + 1) {
      curEnd = math.max(curEnd, nextEnd);
    } else {
      hunks.add((curStart, curEnd));
      curStart = nextStart;
      curEnd = nextEnd;
    }
  }
  hunks.add((curStart, curEnd));

  final result = <AiDiffLine>[];
  for (final (start, end) in hunks) {
    final slice = raw.sublist(start, end + 1);
    final oldCount = slice.where((l) => l.oldLine != null).length;
    final newCount = slice.where((l) => l.newLine != null).length;
    final firstOld =
        slice.map((l) => l.oldLine).whereType<int>().firstOrNull ?? 1;
    final firstNew =
        slice.map((l) => l.newLine).whereType<int>().firstOrNull ?? 1;
    result.add(AiDiffLine(
      kind: AiDiffLineKind.hunkHeader,
      text: '@@ -$firstOld,$oldCount +$firstNew,$newCount @@',
    ));
    result.addAll(slice);
  }
  return AiDiffResult(
    lines: List.unmodifiable(result),
    additions: additions,
    deletions: deletions,
  );
}

List<String> _splitLines(String text) {
  if (text.isEmpty) return const [];
  final normalized = text.replaceAll('\r\n', '\n');
  final lines = normalized.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  return lines;
}

List<AiDiffLine> _lcsDiff(
  List<String> a,
  List<String> b,
  int oldStart,
  int newStart,
) {
  final n = a.length;
  final m = b.length;
  final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      if (a[i] == b[j]) {
        dp[i][j] = dp[i + 1][j + 1] + 1;
      } else {
        dp[i][j] = math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
  }
  final out = <AiDiffLine>[];
  var i = 0;
  var j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      out.add(AiDiffLine(
        kind: AiDiffLineKind.context,
        text: a[i],
        oldLine: oldStart + i,
        newLine: newStart + j,
      ));
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      out.add(AiDiffLine(
        kind: AiDiffLineKind.removed,
        text: a[i],
        oldLine: oldStart + i,
      ));
      i++;
    } else {
      out.add(AiDiffLine(
        kind: AiDiffLineKind.added,
        text: b[j],
        newLine: newStart + j,
      ));
      j++;
    }
  }
  while (i < n) {
    out.add(AiDiffLine(
      kind: AiDiffLineKind.removed,
      text: a[i],
      oldLine: oldStart + i,
    ));
    i++;
  }
  while (j < m) {
    out.add(AiDiffLine(
      kind: AiDiffLineKind.added,
      text: b[j],
      newLine: newStart + j,
    ));
    j++;
  }
  return out;
}
