class SnippetParameter {
  const SnippetParameter({required this.name, this.defaultValue});

  final String name;
  final String? defaultValue;
}

class _SnippetToken {
  const _SnippetToken(this.start, this.end, this.paramIndex);
  final int start;
  final int end;
  final int paramIndex;
}

/// Port of upstream `crates/netcatty-domain/src/snippet_parameters.rs`.
///
/// Recognizes `{{name}}` and `{{name:default}}` placeholders while leaving
/// embedded Go template actions (`{{.Names}}`, `{{range ...}}`, `{{end}}`)
/// untouched.
class SnippetTemplate {
  const SnippetTemplate._({
    required this.command,
    required this.parameters,
    required List<_SnippetToken> tokens,
  }) : _tokens = tokens;

  final String command;
  final List<SnippetParameter> parameters;
  final List<_SnippetToken> _tokens;

  static final _tokenRe = RegExp(r'\{\{([^}:]+)(?::([^}]*))?\}\}');
  static final _fieldRe = RegExp(
    r'(?:^|[\s(])(?:\.[A-Za-z_]|\.(?:$|[\s),|])|\$[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_])',
  );
  static final _bindRe = RegExp(r'(\$[A-Za-z_][A-Za-z0-9_]*)\s*(?:,|:?=)');
  static final _refRe = RegExp(r'\$[A-Za-z_][A-Za-z0-9_]*');

  static SnippetTemplate parse(String command) {
    final parameters = <SnippetParameter>[];
    final tokens = <_SnippetToken>[];
    var blockDepth = 0;
    final variables = <String>{};

    for (final match in _tokenRe.allMatches(command)) {
      final raw = match.group(0)!;
      final inner = raw.substring(2, raw.length - 2).trim();
      final action = inner
          .replaceFirst(RegExp(r'^-+'), '')
          .replaceFirst(RegExp(r'-+$'), '')
          .trim();
      final first = action.isEmpty ? '' : action.split(RegExp(r'\s+')).first;
      final isReference = _fieldRe.hasMatch(action) ||
          _refRe.allMatches(action).any((m) {
            final prev = m.start > 0 ? action.codeUnitAt(m.start - 1) : -1;
            final isIdentPrev = (prev >= 0x41 && prev <= 0x5a) ||
                (prev >= 0x61 && prev <= 0x7a) ||
                (prev >= 0x30 && prev <= 0x39) ||
                prev == 0x5f;
            return !isIdentPrev && variables.contains(m.group(0));
          });
      final isBlockStart =
          (first == 'if' || first == 'range' || first == 'with') && isReference;
      final insideControl = blockDepth > 0 &&
          (action == 'break' ||
              action == 'continue' ||
              action == 'else' ||
              action == 'end' ||
              ((first == 'if' ||
                      first == 'range' ||
                      first == 'with' ||
                      first == 'break' ||
                      first == 'continue' ||
                      first == 'else' ||
                      first == 'end') &&
                  action.startsWith('$first ')));
      if (isReference || insideControl) {
        for (final bind in _bindRe.allMatches(action)) {
          variables.add(bind.group(1)!);
        }
        if (isBlockStart) {
          blockDepth++;
        } else if (action == 'end' && blockDepth > 0) {
          blockDepth--;
        }
        continue;
      }

      final name = (match.group(1) ?? '').trim();
      if (name.isEmpty) continue;
      final defaultValue = match.group(2);
      var index = parameters.indexWhere((p) => p.name == name);
      if (index < 0) {
        index = parameters.length;
        parameters
            .add(SnippetParameter(name: name, defaultValue: defaultValue));
      }
      tokens.add(_SnippetToken(match.start, match.end, index));
    }

    return SnippetTemplate._(
      command: command,
      parameters: List.unmodifiable(parameters),
      tokens: List.unmodifiable(tokens),
    );
  }

  ({String text, bool isComplete}) render(Map<String, String> values) {
    final buffer = StringBuffer();
    var previous = 0;
    var isComplete = true;
    for (final token in _tokens) {
      final def = parameters[token.paramIndex];
      buffer.write(command.substring(previous, token.start));
      final provided = values[def.name];
      if (provided != null && provided.trim().isNotEmpty) {
        buffer.write(provided);
      } else if (def.defaultValue != null) {
        buffer.write(def.defaultValue);
      } else {
        isComplete = false;
        buffer.write('{{${def.name}}}');
      }
      previous = token.end;
    }
    buffer.write(command.substring(previous));
    return (text: buffer.toString(), isComplete: isComplete);
  }
}
