/// Security and non-prompt classification helpers for terminal autocomplete.
///
/// Prevents autocomplete and command history recording on password / MFA /
/// sudo prompts and inside interactive REPLs, pagers, and editors.
library;

const int maxPromptSecurityTailChars = 2048;

final _oscControlPattern = RegExp(r'\x1b\][^\x07]*(?:\x07|\x1b\\)');
final _ansiControlPattern = RegExp(r'\x1b\[[0-?]*[ -/]*[@-~]');

final _sensitiveLabelPattern = RegExp(
  r'(?:'
  r'pass(?:word|phrase|code)|'
  r'one[\s-]?time(?:\s+(?:password|passcode|code|token))?|'
  r'\botp\b|'
  r'verification(?:\s+(?:code|token|passcode))?|'
  r'authentication\s+(?:code|token|passcode)|'
  r'security\s+(?:code|token|passcode|pin)|'
  r'\bpin\b|\btoken\b|'
  r'2fa|two[\s-]?factor|multi[\s-]?factor|\bmfa\b|second\s+factor|'
  r'secondary(?:\s+\w+){0,3}\s+passw(?:ord)?|'
  r'second(?:\s+\w+){0,3}\s+passw(?:ord)?|'
  r'additional(?:\s+\w+){0,3}\s+passw(?:ord)?|'
  r're[-\s]?enter\s+passw(?:ord)?|confirm\s+passw(?:ord)?|'
  r'\bedr\b|\bduo\b|'
  // CJK sensitive prompt keywords encoded as \u escapes.
  r'\u5bc6\u7801|\u53e3\u4ee4|\u52a8\u6001|\u4e00\u6b21\u6027|'
  r'\u9a8c\u8bc1\u7801|\u9a8c\u8bc1\u4fe1\u606f|\u4ee4\u724c|'
  r'\u53cc\u56e0\u7d20|\u591a\u56e0\u7d20|\u77ed\u4fe1\u9a8c\u8bc1|'
  r'\u624b\u673a\u9a8c\u8bc1|\u4e8c\u6b21|\u5b89\u5168\u5bc6\u7801|'
  r'\u6311\u6218\u7801'
  r')',
  caseSensitive: false,
);

final _sensitivePrefixEnglish = RegExp(
  r'(?:^|\s)(?:enter|input|provide|type|scan|please|your|current|new|old)\s*$',
  caseSensitive: false,
);

final _sensitivePrefixCjk = RegExp(
  r'(?:\u8f93\u5165|\u8bf7\u8f93\u5165|\u8bf7)\s*$',
);

final _sensitiveForSuffix = RegExp(
  r'^\s+(?:for|of)\s+[^\r\n]{1,96}$',
  caseSensitive: false,
);

final _sensitiveTerminatorSuffix = RegExp(
  r'^[^\r\n:\uFF1A>\u203A\u00BB]{0,96}[:\uFF1A>\u203A\u00BB]\s*[^\r\n]{0,1024}$',
);

final List<RegExp> nonPromptPatterns = [
  RegExp(r'^~$'),
  RegExp(r'^\s*--\s*More\s*--'),
  RegExp(r'^\s*\(END\)'),
  RegExp(r'^:\s*$'),
  RegExp(r'^\s*~\s*$'),
  RegExp(r'^>{1,3}\s'),
  RegExp(r'^\s{4}(?:->|[' "'" r'"`]>)\s'),
  RegExp(
    r'^(?:mysql|sqlite(?:3)?|redis(?:-cli)?|psql|mariadb)>\s',
    caseSensitive: false,
  ),
  RegExp(r'^SQL>\s', caseSensitive: false),
  RegExp(
    r'^(?:sftp|ftp|lftp|ghci|node|mongo|mongosh|deno|irb|pry|julia|scala|gdb|lldb|cqlsh|hive|spark-sql|jshell|ksql|trino|presto|duckdb)>\s',
    caseSensitive: false,
  ),
  RegExp(r'^irb\([^)]*\):\d+[:*]?\d*>\s', caseSensitive: false),
  RegExp(r'^pry\([^)]*\)>\s', caseSensitive: false),
  RegExp(r'^\[\d+\]\s+pry\([^)]*\)>\s', caseSensitive: false),
  RegExp(r'^lftp\s+\S+>\s', caseSensitive: false),
  RegExp(r'^\s{3}\.{3}>\s'),
  RegExp(r'^cqlsh(?::[\w.-]+)?>\s', caseSensitive: false),
  RegExp(r'^(?:hive|spark-sql)\s+\([^)]+\)>\s', caseSensitive: false),
  RegExp(r'^MariaDB\s+\[[^\]]+\]>\s', caseSensitive: false),
  RegExp(r'^[\w.-]+=[#>]\s'),
  RegExp(r'''^[\w.-]+[-'"][#>]\s'''),
  RegExp(
    r'^(?:[\w.-]+|\d{1,3}(?:\.\d{1,3}){3})(?::\d+)(?:\[\d+\])?>\s',
  ),
];

const Set<String> commonShellCommands = {
  'alias',
  'awk',
  'az',
  'brew',
  'bun',
  'bundle',
  'cargo',
  'cat',
  'cd',
  'chmod',
  'chown',
  'code',
  'composer',
  'cp',
  'curl',
  'docker',
  'echo',
  'emacs',
  'env',
  'export',
  'find',
  'gcloud',
  'gh',
  'git',
  'go',
  'gradle',
  'grep',
  'helm',
  'java',
  'javac',
  'kubectl',
  'less',
  'ls',
  'make',
  'mkdir',
  'mvn',
  'mv',
  'nano',
  'node',
  'npm',
  'npx',
  'nvim',
  'php',
  'pip',
  'pip3',
  'pnpm',
  'printf',
  'python',
  'python3',
  'rails',
  'rm',
  'rsync',
  'ruby',
  'rustc',
  'scp',
  'screen',
  'sed',
  'ssh',
  'sudo',
  'tail',
  'tar',
  'terraform',
  'tmux',
  'touch',
  'uv',
  'vi',
  'vim',
  'yarn',
};

const Set<String> promptChars = {
  r'$',
  '#',
  '%',
  '>',
  '\u276F', // ❯
  '\u276E', // ❮
  '\u2192', // →
  '\u279C', // ➜
  '\u27A4', // ➤
  '\u27E9', // ⟩
  '\u00BB', // »
  '\u203A', // ›
};

String stripTerminalControlSequences(String value) => value
    .replaceAll(_oscControlPattern, '')
    .replaceAll(_ansiControlPattern, '');

String _lastLogicalLine(String value) {
  final plain = stripTerminalControlSequences(value);
  final lastNl = plain.lastIndexOf('\n');
  final lastCr = plain.lastIndexOf('\r');
  final boundary = lastNl > lastCr ? lastNl : lastCr;
  final tail = boundary >= 0 ? plain.substring(boundary + 1) : plain;
  if (tail.length <= maxPromptSecurityTailChars) return tail;
  return tail.substring(tail.length - maxPromptSecurityTailChars);
}

bool isSensitiveTerminalChallenge(String value) {
  final line = _lastLogicalLine(value).trim();
  if (line.isEmpty) return false;
  final match = _sensitiveLabelPattern.firstMatch(line);
  if (match == null) return false;
  final prefix = line.substring(0, match.start).trim();
  final suffix = line.substring(match.end);
  if (suffix.trim().isEmpty) {
    return prefix.isEmpty ||
        _sensitivePrefixEnglish.hasMatch(prefix) ||
        _sensitivePrefixCjk.hasMatch(prefix);
  }
  if (_sensitiveForSuffix.hasMatch(suffix)) return true;
  return _sensitiveTerminatorSuffix.hasMatch(suffix);
}

bool isNonPromptLine(String lineText) =>
    nonPromptPatterns.any((pattern) => pattern.hasMatch(lineText));

final _programInputLabel = RegExp(
  r"^[\p{L}\p{N}][\p{L}\p{N} ._'()-]{0,59}$",
  unicode: true,
);

final _ordinaryInputLabel = RegExp(
  r'^(?:e-?mail(?: address)?|user(?: ?name| ?id)?|login(?: name)?|(?:full )?name|account(?: name)?|'
  r'\u90ae\u7bb1|\u7535\u5b50\u90ae\u7bb1|\u7535\u5b50\u90ae\u4ef6|'
  r'\u7528\u6237\u540d|\u7528\u6237|\u59d3\u540d|\u8d26\u53f7|\u5e10\u6237|\u767b\u5f55\u540d)$',
);

final _sensitiveColonWord = RegExp(
  r'\b(?:secret|passphrase|password|pin)\b',
  caseSensitive: false,
);

String? _colonLabelText(String promptText) {
  if (promptText.isEmpty || promptText.length > 80) return null;
  if (isSensitiveTerminalChallenge(promptText)) return null;
  if (_sensitiveColonWord.hasMatch(promptText)) return null;
  final trimmedEnd = promptText.trimRight();
  if (trimmedEnd.isEmpty) return null;
  final marker = trimmedEnd[trimmedEnd.length - 1];
  if (marker != ':' && marker != '\uFF1A') return null;
  final label = trimmedEnd.substring(0, trimmedEnd.length - 1).trim();
  if (!_programInputLabel.hasMatch(label)) return null;
  final firstWord =
      RegExp(r'^[\w.-]+(?=\s|$)').firstMatch(label.trimLeft())?.group(0);
  if (firstWord != null && commonShellCommands.contains(firstWord)) {
    return null;
  }
  return label;
}

bool isProgramInputPromptText(String promptText) {
  final label = _colonLabelText(promptText);
  if (label == null) return false;
  final normalized = label
      .replaceAll(RegExp(r'\s+'), ' ')
      .toLowerCase()
      .replaceFirst(
        RegExp(r'^(?:please\s+)?(?:enter|input|type)\s+(?:your\s+)?'),
        '',
      )
      .replaceFirst(RegExp(r'^your\s+'), '')
      .replaceFirst(RegExp(r'^(?:\u8bf7\u8f93\u5165|\u8bf7|\u8f93\u5165)'), '')
      .trim();
  return _ordinaryInputLabel.hasMatch(normalized);
}

bool shouldBlockAutocompleteForSensitivePrompt({
  required bool sensitiveInputActive,
  required String promptText,
}) {
  if (sensitiveInputActive) {
    if (isProgramInputPromptText(promptText)) return false;
    return true;
  }
  return isSensitiveTerminalChallenge(promptText);
}
