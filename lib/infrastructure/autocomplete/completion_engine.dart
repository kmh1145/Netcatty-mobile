import 'dart:async';

import '../../domain/models/host.dart';
import 'command_history_store.dart';
import 'command_spec_loader.dart';
import 'remote_path_completer.dart';
import 'shell_tokenizer.dart';
import 'snippet_completer.dart';

enum SuggestionSource {
  history,
  command,
  subcommand,
  option,
  arg,
  path,
  snippet,
}

class CompletionSuggestion {
  const CompletionSuggestion({
    required this.text,
    required this.displayText,
    this.description,
    required this.source,
    required this.score,
    this.frequency,
    this.historyMatch,
    this.fileType,
    this.snippet,
  });

  final String text;
  final String displayText;
  final String? description;
  final SuggestionSource source;
  final int score;
  final int? frequency;
  final String? historyMatch;
  final DirEntryType? fileType;
  final CommandSnippet? snippet;

  @override
  bool operator ==(Object other) =>
      other is CompletionSuggestion &&
      text == other.text &&
      displayText == other.displayText &&
      description == other.description &&
      source == other.source &&
      score == other.score &&
      frequency == other.frequency &&
      fileType == other.fileType;

  @override
  int get hashCode => Object.hash(
        text,
        displayText,
        description,
        source,
        score,
        frequency,
        fileType,
      );
}

class CompletionContext {
  const CompletionContext({
    required this.commandLine,
    required this.currentWord,
    required this.wordIndex,
    required this.tokens,
    required this.commandName,
  });

  final String commandLine;
  final String currentWord;
  final int wordIndex;
  final List<String> tokens;
  final String commandName;
}

class SubDirPanel {
  const SubDirPanel({
    required this.entries,
    required this.selectedIndex,
    required this.dirPath,
  });

  final List<DirEntry> entries;
  final int selectedIndex;
  final String dirPath;

  SubDirPanel copyWith({
    List<DirEntry>? entries,
    int? selectedIndex,
    String? dirPath,
  }) =>
      SubDirPanel(
        entries: entries ?? this.entries,
        selectedIndex: selectedIndex ?? this.selectedIndex,
        dirPath: dirPath ?? this.dirPath,
      );
}

sealed class GhostSuggestionDecision {
  const GhostSuggestionDecision();
}

class GhostKeep extends GhostSuggestionDecision {
  const GhostKeep();
}

class GhostShow extends GhostSuggestionDecision {
  const GhostShow(this.suggestion);
  final String suggestion;
}

class GhostHide extends GhostSuggestionDecision {
  const GhostHide();
}

GhostSuggestionDecision decideGhostSuggestion(
  String? activeSuggestion,
  String input,
  String? nextSuggestion,
) {
  if (activeSuggestion != null && activeSuggestion.startsWith(input)) {
    return const GhostKeep();
  }
  if (nextSuggestion != null && nextSuggestion.startsWith(input)) {
    return GhostShow(nextSuggestion);
  }
  return const GhostHide();
}

class _ResolvedSpecContext {
  const _ResolvedSpecContext({
    this.subcommands = const [],
    this.options = const [],
    this.fallbackOptions = const [],
    this.args = const [],
  });

  final List<CommandSubcommandSpec> subcommands;
  final List<CommandOptionSpec> options;
  final List<CommandOptionSpec> fallbackOptions;
  final List<CommandArgSpec> args;
}

class CompletionEngine {
  CompletionEngine({
    required CommandHistoryStore historyStore,
    CommandSpecLoader? specLoader,
    RemotePathCompleter? pathCompleter,
  })  : _historyStore = historyStore,
        _specLoader = specLoader ?? CommandSpecLoader.instance,
        _pathCompleter = pathCompleter ?? RemotePathCompleter();

  static const int defaultPathCompletionBudgetMs = 150;

  final CommandHistoryStore _historyStore;
  final CommandSpecLoader _specLoader;
  final RemotePathCompleter _pathCompleter;

  RemotePathCompleter get pathCompleter => _pathCompleter;

  static CompletionContext parseCommandLine(String input) {
    final tokens = tokenizeShellLike(input);
    final wordIndex = tokens.length - 1;
    final currentWord = tokens.isNotEmpty ? tokens[wordIndex] : '';
    final commandName = tokens.isNotEmpty
        ? CommandSpecLoader.normalizeCommandName(tokens[0])
        : '';
    return CompletionContext(
      commandLine: input,
      currentWord: currentWord,
      wordIndex: wordIndex,
      tokens: tokens,
      commandName: commandName,
    );
  }

  Future<List<CompletionSuggestion>> getCompletions(
    String input, {
    String? hostId,
    String? hostGroup,
    String os = 'linux',
    int maxResults = 50,
    String? sessionId,
    RemoteDirectoryLister? directoryLister,
    bool skipPathCompletion = false,
    String? cwd,
    List<CommandSnippet> snippets = const [],
    bool showSnippets = true,
    String historyScope = 'host',
    String locale = 'zh-CN',
    int pathBudgetMs = defaultPathCompletionBudgetMs,
    void Function(List<CompletionSuggestion> latePathSuggestions)?
        onLatePathSuggestions,
  }) async {
    if (input.trim().isEmpty) return const [];

    final ctx = parseCommandLine(input);
    final specResult = ctx.commandName.isNotEmpty && ctx.wordIndex >= 0
        ? await _getSpecSuggestions(ctx, os: os, locale: locale)
        : (
            suggestions: const <CompletionSuggestion>[],
            pathArgs: const <CommandArgSpec>[]
          );

    final suggestions = <CompletionSuggestion>[];
    final seenTexts = <String>{};

    final pathCheck = ctx.commandName.isNotEmpty && ctx.wordIndex >= 1
        ? shouldDoPathCompletion(ctx, specResult.pathArgs)
        : (shouldComplete: false, foldersOnly: false);
    final preferPathSuggestions = pathCheck.shouldComplete;
    final resultLimit = preferPathSuggestions
        ? (maxResults < 24 ? 24 : maxResults)
        : maxResults;
    final historyHostId = historyScope == 'global' ? null : hostId;

    // 1. Prefix history matches
    final historyMatches = _historyStore.queryHistory(
      input,
      hostId: historyHostId,
      limit: preferPathSuggestions ? 0 : 5,
    );
    for (final entry in historyMatches) {
      final s = CompletionSuggestion(
        text: entry.command,
        displayText: entry.command,
        source: SuggestionSource.history,
        score: 1000 + entry.frequency,
        frequency: entry.frequency,
      );
      suggestions.add(s);
      seenTexts.add(s.text);
    }

    // 2. Recent command history when completing paths
    if (preferPathSuggestions && ctx.commandName.isNotEmpty) {
      final recentHistory = _historyStore.queryRecentHistoryByCommand(
        commandName: ctx.commandName,
        excludeCommand: input,
        argumentPrefix: _normalizeHistoryPathPrefix(ctx.currentWord),
        hostId: historyHostId,
        limit: 5,
      );
      for (var i = 0; i < recentHistory.length; i++) {
        final entry = recentHistory[i];
        if (seenTexts.contains(entry.command)) continue;
        final s = CompletionSuggestion(
          text: entry.command,
          displayText: entry.command,
          source: SuggestionSource.history,
          score: 720 - i,
          frequency: entry.frequency,
          historyMatch: 'path-argument',
        );
        suggestions.add(s);
        seenTexts.add(s.text);
      }
    }

    // 3. Remote path suggestions with soft budget
    final canQueryPaths = !skipPathCompletion &&
        sessionId != null &&
        directoryLister != null &&
        pathCheck.shouldComplete;
    final pathEntries = canQueryPaths
        ? await _getPathSuggestionsWithinBudget(
            _pathCompleter.getPathSuggestions(
              ctx,
              sessionId: sessionId,
              lister: directoryLister,
              cwd: cwd,
              foldersOnly: pathCheck.foldersOnly,
            ),
            budgetMs: pathBudgetMs,
            onLateResult: (lateEntries) {
              if (onLatePathSuggestions == null) return;
              final lateBuilt =
                  buildPathCompletionSuggestions(ctx, lateEntries, cwd);
              if (lateBuilt.isNotEmpty) {
                onLatePathSuggestions(lateBuilt);
              }
            },
          )
        : const <DirEntry>[];

    // 4. Command spec suggestions
    for (final s in specResult.suggestions) {
      suggestions.add(s);
      seenTexts.add(s.text);
    }

    // 5. Path completion suggestions
    for (final s in buildPathCompletionSuggestions(ctx, pathEntries, cwd)) {
      suggestions.add(s);
      seenTexts.add(s.text);
    }

    // 6. Fuzzy history fallback at command position
    if (ctx.wordIndex == 0 &&
        !preferPathSuggestions &&
        suggestions.length < 3 &&
        input.length >= 2) {
      final fuzzyMatches = _historyStore.fuzzyQueryHistory(
        input,
        hostId: historyHostId,
        limit: 5,
      );
      for (final entry in fuzzyMatches) {
        if (seenTexts.contains(entry.command)) continue;
        final s = CompletionSuggestion(
          text: entry.command,
          displayText: entry.command,
          source: SuggestionSource.history,
          score: 500 + entry.frequency,
          frequency: entry.frequency,
        );
        suggestions.add(s);
        seenTexts.add(s.text);
      }
    }

    // 7. Custom snippets
    if (showSnippets && snippets.isNotEmpty) {
      final atCommandPosition = ctx.wordIndex == 0;
      final argumentNeedle = _normalizeHistoryPathPrefix(ctx.currentWord);
      final snippetArgMatch = !atCommandPosition &&
          !preferPathSuggestions &&
          argumentNeedle.trim().length >= 2;
      if (atCommandPosition || snippetArgMatch) {
        suggestions.addAll(
          getSnippetSuggestions(
            atCommandPosition ? input : argumentNeedle,
            snippets,
            hostId: hostId,
            hostGroup: hostGroup,
            prefixOnly: !atCommandPosition,
          ),
        );
      }
    }

    suggestions.sort((a, b) => b.score.compareTo(a.score));

    final unique = <CompletionSuggestion>[];
    final finalSeen = <String>{};
    for (final s in suggestions) {
      if (!finalSeen.add(s.text)) continue;
      unique.add(s);
      if (unique.length >= resultLimit) break;
    }
    return unique;
  }

  List<CompletionSuggestion> buildPathCompletionSuggestions(
    CompletionContext ctx,
    List<DirEntry> entries,
    String? cwd,
  ) {
    if (entries.isEmpty) return const [];
    final resolved = resolvePathComponents(ctx.currentWord, cwd);
    final isQuoted =
        ctx.currentWord.startsWith('"') || ctx.currentWord.startsWith("'");
    final unsafeChars = RegExp(r'''[\\$'"|!<>;#~` ]''');
    final out = <CompletionSuggestion>[];
    for (final entry in entries) {
      final insertName = isQuoted || !unsafeChars.hasMatch(entry.name)
          ? entry.name
          : shellEscape(entry.name);
      final suffix = entry.type == DirEntryType.directory ? '/' : '';
      final fullPath =
          '${resolved.pathPrefix}$insertName$suffix${resolved.quoteSuffix}';
      out.add(
        CompletionSuggestion(
          text: rebuildCommand(ctx.tokens, ctx.wordIndex, fullPath),
          displayText: '${entry.name}$suffix',
          source: SuggestionSource.path,
          score: 750,
          fileType: entry.type,
        ),
      );
    }
    return out;
  }

  Future<List<DirEntry>> _getPathSuggestionsWithinBudget(
    Future<List<DirEntry>> pathFuture, {
    required int budgetMs,
    void Function(List<DirEntry>)? onLateResult,
  }) async {
    if (budgetMs < 0) return pathFuture;
    final completer = Completer<List<DirEntry>>();
    var settled = false;
    final timer = Timer(Duration(milliseconds: budgetMs), () {
      if (settled) return;
      settled = true;
      completer.complete(const []);
    });

    unawaited(
      pathFuture.then(
        (entries) {
          timer.cancel();
          if (!settled) {
            settled = true;
            completer.complete(entries);
          } else if (entries.isNotEmpty) {
            onLateResult?.call(entries);
          }
        },
        onError: (_) {
          timer.cancel();
          if (!settled) {
            settled = true;
            completer.complete(const []);
          }
        },
      ),
    );
    return completer.future;
  }

  Future<
      ({
        List<CompletionSuggestion> suggestions,
        List<CommandArgSpec> pathArgs
      })> _getSpecSuggestions(
    CompletionContext ctx, {
    required String os,
    required String locale,
  }) async {
    final spec = await _specLoader.loadSpec(ctx.commandName, os);
    if (spec == null) {
      if (ctx.wordIndex == 0 && ctx.currentWord.isNotEmpty) {
        final commands =
            await _getCommandNameSuggestions(ctx.currentWord, os, locale);
        return (suggestions: commands, pathArgs: const <CommandArgSpec>[]);
      }
      return (
        suggestions: const <CompletionSuggestion>[],
        pathArgs: const <CommandArgSpec>[]
      );
    }

    final suggestions = <CompletionSuggestion>[];
    if (ctx.wordIndex == 0) {
      final typedLower = ctx.currentWord.toLowerCase();
      final isExact = spec.names.any((n) => n.toLowerCase() == typedLower);
      if (!isExact) {
        return (suggestions: suggestions, pathArgs: const <CommandArgSpec>[]);
      }
      for (final sub in spec.subcommands) {
        suggestions.add(
          CompletionSuggestion(
            text: '${ctx.currentWord} ${sub.names.first}',
            displayText: sub.names.first,
            description: sub.desc?.resolve(locale),
            source: SuggestionSource.subcommand,
            score: 800,
          ),
        );
        if (suggestions.length >= 10) break;
      }
      return (suggestions: suggestions, pathArgs: const <CommandArgSpec>[]);
    }

    final resolved =
        _resolveSpecContext(spec, ctx.tokens.sublist(1, ctx.wordIndex));
    final currentToken = ctx.currentWord;

    if (currentToken.isNotEmpty && resolved.subcommands.isNotEmpty) {
      final exactSub = resolved.subcommands
          .where((s) => s.names.contains(currentToken))
          .firstOrNull;
      if (exactSub != null) {
        final childResolved = _resolveSpecContext(
          spec,
          ctx.tokens.sublist(1, ctx.wordIndex + 1),
        );
        for (final sub in childResolved.subcommands) {
          suggestions.add(
            CompletionSuggestion(
              text: '${ctx.commandLine} ${sub.names.first}',
              displayText: sub.names.first,
              description: sub.desc?.resolve(locale),
              source: SuggestionSource.subcommand,
              score: 800,
            ),
          );
          if (suggestions.length >= 10) break;
        }
        _appendOptionPreviewSuggestions(
          suggestions,
          ctx.commandLine,
          childResolved.options.isNotEmpty
              ? childResolved.options
              : childResolved.fallbackOptions,
          15,
          locale,
        );
        return (suggestions: suggestions, pathArgs: const <CommandArgSpec>[]);
      }
    }

    for (final sub in resolved.subcommands) {
      for (final name in sub.names) {
        if (name.startsWith(currentToken) && name != currentToken) {
          suggestions.add(
            CompletionSuggestion(
              text: rebuildCommand(ctx.tokens, ctx.wordIndex, name),
              displayText: name,
              description: sub.desc?.resolve(locale),
              source: SuggestionSource.subcommand,
              score: 800,
            ),
          );
        }
      }
    }

    final hasDirectOptions = _appendOptionSuggestions(
      suggestions,
      ctx,
      currentToken,
      resolved.options,
      locale,
    );
    if (!hasDirectOptions) {
      _appendOptionSuggestions(
        suggestions,
        ctx,
        currentToken,
        resolved.fallbackOptions,
        locale,
      );
    }

    final hasAttached = _appendAttachedOptionalArgSuggestions(
      suggestions,
      ctx,
      resolved.options,
      locale,
    );
    if (!hasAttached) {
      _appendAttachedOptionalArgSuggestions(
        suggestions,
        ctx,
        resolved.fallbackOptions,
        locale,
      );
    }

    for (final arg in resolved.args) {
      for (final sug in arg.suggestions) {
        final sugName = sug.names.first;
        if (sugName.startsWith(currentToken) && sugName != currentToken) {
          suggestions.add(
            CompletionSuggestion(
              text: rebuildCommand(ctx.tokens, ctx.wordIndex, sugName),
              displayText: sugName,
              description: sug.desc?.resolve(locale),
              source: SuggestionSource.arg,
              score: 600,
            ),
          );
        }
      }
    }

    return (suggestions: suggestions, pathArgs: resolved.args);
  }

  Future<List<CompletionSuggestion>> _getCommandNameSuggestions(
    String prefix,
    String os,
    String locale,
  ) async {
    final specs = await _specLoader.getAvailableSpecs(os);
    final lower = prefix.toLowerCase();
    final out = <CompletionSuggestion>[];
    for (final spec in specs) {
      final name = spec.names.first;
      if (name.contains('/')) continue;
      if (name.toLowerCase().startsWith(lower) && name.toLowerCase() != lower) {
        out.add(
          CompletionSuggestion(
            text: name,
            displayText: name,
            description: spec.desc?.resolve(locale),
            source: SuggestionSource.command,
            score: 600,
          ),
        );
        if (out.length >= 15) break;
      }
    }
    return out;
  }

  _ResolvedSpecContext _resolveSpecContext(
    CommandSubcommandSpec spec,
    List<String> consumedTokens,
  ) {
    var current = spec;
    var inheritedOptions = <CommandOptionSpec>[];
    var skipNext = false;
    List<CommandArgSpec>? lastOptionArgs;

    for (final token in consumedTokens) {
      if (skipNext) {
        skipNext = false;
        lastOptionArgs = null;
        continue;
      }

      if (token.startsWith('-')) {
        final combined = [...current.options, ...inheritedOptions];
        final opt = combined
            .where((candidate) => candidate.names.contains(token))
            .firstOrNull;
        if (opt != null && opt.args.isNotEmpty && !opt.args.first.isOptional) {
          skipNext = true;
          lastOptionArgs = opt.args;
        }
        continue;
      }

      final matchingSub =
          current.subcommands.where((s) => s.names.contains(token)).firstOrNull;
      if (matchingSub != null) {
        inheritedOptions = _mergeOptions(inheritedOptions, current.options);
        current = matchingSub;
        continue;
      }

      break;
    }

    if (skipNext && lastOptionArgs != null) {
      return _ResolvedSpecContext(
        fallbackOptions: inheritedOptions,
        args: lastOptionArgs,
      );
    }

    return _ResolvedSpecContext(
      subcommands: current.subcommands,
      options: current.options,
      fallbackOptions: inheritedOptions,
      args: current.args,
    );
  }

  List<CommandOptionSpec> _mergeOptions(
    List<CommandOptionSpec> left,
    List<CommandOptionSpec> right,
  ) {
    final merged = <CommandOptionSpec>[];
    final seen = <String>{};
    for (final opt in [...left, ...right]) {
      final sorted = [...opt.names]..sort();
      final key = sorted.join('\x00');
      if (seen.add(key)) merged.add(opt);
    }
    return merged;
  }

  bool _appendOptionSuggestions(
    List<CompletionSuggestion> suggestions,
    CompletionContext ctx,
    String currentToken,
    List<CommandOptionSpec> options,
    String locale,
  ) {
    if (options.isEmpty) return false;
    var added = false;
    for (final opt in options) {
      for (final name in opt.names) {
        if (name.startsWith(currentToken) && name != currentToken) {
          suggestions.add(
            CompletionSuggestion(
              text: rebuildCommand(ctx.tokens, ctx.wordIndex, name),
              displayText: name,
              description: opt.desc?.resolve(locale),
              source: SuggestionSource.option,
              score: 700,
            ),
          );
          added = true;
        }
      }
    }
    return added;
  }

  void _appendOptionPreviewSuggestions(
    List<CompletionSuggestion> suggestions,
    String commandLine,
    List<CommandOptionSpec> options,
    int limit,
    String locale,
  ) {
    if (options.isEmpty || suggestions.length >= limit) return;
    for (final opt in options) {
      suggestions.add(
        CompletionSuggestion(
          text: '$commandLine ${opt.names.first}',
          displayText: opt.names.first,
          description: opt.desc?.resolve(locale),
          source: SuggestionSource.option,
          score: 700,
        ),
      );
      if (suggestions.length >= limit) break;
    }
  }

  bool _appendAttachedOptionalArgSuggestions(
    List<CompletionSuggestion> suggestions,
    CompletionContext ctx,
    List<CommandOptionSpec> options,
    String locale,
  ) {
    final currentToken = ctx.currentWord;
    if (options.isEmpty || currentToken.isEmpty) return false;
    if (options.any(
      (opt) => opt.names.any((name) => name.startsWith(currentToken)),
    )) {
      return false;
    }
    var added = false;
    for (final opt in options) {
      if (!opt.optionalArgAttached || opt.args.isEmpty) continue;
      final arg = opt.args.first;
      if (!arg.isOptional || arg.suggestions.isEmpty) continue;
      for (final name in opt.names) {
        final isShort = RegExp(r'^-[a-zA-Z0-9]$').hasMatch(name);
        final isLong = name.startsWith('--') && name.length > 2;
        if (!isShort && !isLong) continue;
        final prefix = isLong ? '$name=' : name;
        if (!currentToken.startsWith(prefix)) continue;
        final typedVal = currentToken.substring(prefix.length);
        if (isShort && typedVal.isEmpty) continue;
        for (final sug in arg.suggestions) {
          final val = sug.names.first;
          if (!val.startsWith(typedVal) || val == typedVal) continue;
          suggestions.add(
            CompletionSuggestion(
              text: rebuildCommand(ctx.tokens, ctx.wordIndex, '$prefix$val'),
              displayText: val,
              description: sug.desc?.resolve(locale),
              source: SuggestionSource.arg,
              score: 600,
            ),
          );
          added = true;
        }
      }
    }
    return added;
  }

  static String _normalizeHistoryPathPrefix(String token) {
    var result = token.trim();
    if (result.startsWith("'") || result.startsWith('"')) {
      result = result.substring(1);
    }
    if (result.endsWith("'") || result.endsWith('"')) {
      result = result.substring(0, result.length - 1);
    }
    return result.replaceAll(r'\ ', ' ');
  }
}
