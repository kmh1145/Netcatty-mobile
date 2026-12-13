/// Shell-like command line tokenization and escaping helpers.
List<String> tokenizeShellLike(String input) {
  final tokens = <String>[];
  final current = StringBuffer();
  var inSingleQuote = false;
  var inDoubleQuote = false;
  var escaped = false;

  for (var i = 0; i < input.length; i++) {
    final ch = input[i];

    if (escaped) {
      current.write(ch);
      escaped = false;
      continue;
    }

    if (ch == r'\') {
      escaped = true;
      current.write(ch);
      continue;
    }

    if (ch == "'" && !inDoubleQuote) {
      inSingleQuote = !inSingleQuote;
      current.write(ch);
      continue;
    }

    if (ch == '"' && !inSingleQuote) {
      inDoubleQuote = !inDoubleQuote;
      current.write(ch);
      continue;
    }

    if (ch == ' ' && !inSingleQuote && !inDoubleQuote) {
      if (current.isNotEmpty) {
        tokens.add(current.toString());
        current.clear();
      }
      continue;
    }

    current.write(ch);
  }

  // Always include the trailing token (empty when input ends with a space).
  tokens.add(current.toString());
  return tokens;
}

final _unsafeShellChars = RegExp(r'''[\\$'"|!<>;#~` ]''');

/// Wraps [name] in single quotes when it contains shell metacharacters.
String shellEscape(String name) {
  if (name.isEmpty) return name;
  if (_unsafeShellChars.hasMatch(name)) {
    return "'${name.replaceAll("'", "'\\''")}'";
  }
  return name;
}

/// Replaces token at [wordIndex] with [replacement] and joins with spaces.
String rebuildCommand(
  List<String> tokens,
  int wordIndex,
  String replacement,
) {
  final next = [...tokens];
  if (wordIndex >= 0 && wordIndex < next.length) {
    next[wordIndex] = replacement;
  } else {
    next.add(replacement);
  }
  return next.join(' ');
}
