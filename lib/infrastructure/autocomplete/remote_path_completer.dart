import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';

import 'command_spec_loader.dart';
import 'completion_engine.dart';
import 'shell_tokenizer.dart';

enum DirEntryType { file, directory, symlink }

class DirEntry {
  const DirEntry({required this.name, required this.type});

  final String name;
  final DirEntryType type;

  @override
  bool operator ==(Object other) =>
      other is DirEntry && name == other.name && type == other.type;

  @override
  int get hashCode => Object.hash(name, type);
}

typedef RemoteDirectoryLister = Future<List<DirEntry>> Function(
  String dirPath, {
  required bool foldersOnly,
  String? filterPrefix,
  int limit,
});

const Set<String> pathCommands = {
  'cd',
  'pushd',
  'ls',
  'll',
  'la',
  'dir',
  'tree',
  'exa',
  'eza',
  'lsd',
  'cat',
  'less',
  'more',
  'head',
  'tail',
  'bat',
  'tac',
  'nl',
  'tee',
  'vim',
  'vi',
  'nvim',
  'nano',
  'emacs',
  'code',
  'subl',
  'micro',
  'helix',
  'hx',
  'joe',
  'mcedit',
  'cp',
  'mv',
  'rm',
  'mkdir',
  'rmdir',
  'touch',
  'ln',
  'install',
  'shred',
  'chmod',
  'chown',
  'chgrp',
  'stat',
  'file',
  'lsattr',
  'chattr',
  'find',
  'rg',
  'grep',
  'egrep',
  'fgrep',
  'ag',
  'fd',
  'locate',
  'wc',
  'sort',
  'uniq',
  'cut',
  'awk',
  'sed',
  'tar',
  'zip',
  'unzip',
  'gzip',
  'gunzip',
  'bzip2',
  'bunzip2',
  'xz',
  'unxz',
  'zstd',
  '7z',
  'rar',
  'unrar',
  'scp',
  'rsync',
  'diff',
  'cmp',
  'patch',
  'source',
  '.',
  'bash',
  'sh',
  'zsh',
  'fish',
  'python',
  'python3',
  'node',
  'ruby',
  'perl',
  'php',
  'rustc',
  'gcc',
  'g++',
  'deno',
  'bun',
  'tsx',
  'ts-node',
  'du',
  'df',
  'chroot',
  'realpath',
  'readlink',
  'basename',
  'dirname',
  'md5sum',
  'sha256sum',
  'xxd',
  'hexdump',
  'xdg-open',
  'open',
  'start',
};

const Set<String> folderOnlyCommands = {'cd', 'mkdir', 'rmdir', 'pushd'};

String _stripWrappingQuotes(String value) {
  if (value.isEmpty) return value;
  var result = value;
  if (result.startsWith('"') || result.startsWith("'")) {
    result = result.substring(1);
  }
  if (result.endsWith('"') || result.endsWith("'")) {
    result = result.substring(0, result.length - 1);
  }
  return result;
}

String _getLeadingQuote(String value) =>
    value.startsWith('"') || value.startsWith("'") ? value[0] : '';

String _getTrailingMatchingQuote(String value, String quotePrefix) =>
    quotePrefix.isNotEmpty && value.endsWith(quotePrefix) ? quotePrefix : '';

String _decodeShellPathFragment(String value) {
  final sb = StringBuffer();
  var escaped = false;
  for (var i = 0; i < value.length; i++) {
    final ch = value[i];
    if (escaped) {
      sb.write(ch);
      escaped = false;
      continue;
    }
    if (ch == r'\') {
      escaped = true;
      continue;
    }
    sb.write(ch);
  }
  if (escaped) sb.write(r'\');
  return sb.toString();
}

({bool shouldComplete, bool foldersOnly}) shouldDoPathCompletion(
  CompletionContext ctx,
  List<CommandArgSpec>? resolvedArgs,
) {
  final currentWord = _stripWrappingQuotes(ctx.currentWord);

  if (currentWord.startsWith('/') ||
      currentWord.startsWith('./') ||
      currentWord.startsWith('../') ||
      currentWord.startsWith('~/') ||
      currentWord == '.' ||
      currentWord == '..' ||
      currentWord == '~') {
    return (
      shouldComplete: true,
      foldersOnly: folderOnlyCommands.contains(ctx.commandName),
    );
  }

  if (resolvedArgs != null) {
    for (final arg in resolvedArgs) {
      if (arg.templates.contains('filepaths') ||
          arg.templates.contains('folders')) {
        return (
          shouldComplete: true,
          foldersOnly: arg.templates.contains('folders') &&
              !arg.templates.contains('filepaths'),
        );
      }
    }
  }

  if (ctx.wordIndex >= 1 && pathCommands.contains(ctx.commandName)) {
    if (!currentWord.startsWith('-')) {
      return (
        shouldComplete: true,
        foldersOnly: folderOnlyCommands.contains(ctx.commandName),
      );
    }
  }

  return (shouldComplete: false, foldersOnly: false);
}

String normalizePosixLikePath(String input) {
  if (input.isEmpty) return '.';
  final hasLeadingSlash = input.startsWith('/');
  final hasTildeRoot = input == '~' || input.startsWith('~/');
  final hasTrailingSlash = input.length > 1 && input.endsWith('/');
  final fixedRootSegments = hasTildeRoot ? 1 : 0;
  final raw = hasLeadingSlash
      ? input.substring(1)
      : hasTildeRoot
          ? input.substring(2)
          : input;
  final segments = hasTildeRoot ? <String>['~'] : <String>[];

  for (final segment in raw.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (segments.length > fixedRootSegments && segments.last != '..') {
        segments.removeLast();
      } else if (!hasLeadingSlash || hasTildeRoot) {
        segments.add(segment);
      }
      continue;
    }
    segments.add(segment);
  }

  String result;
  if (hasLeadingSlash) {
    result = '/${segments.join('/')}';
    if (result == '/') return result;
  } else if (segments.isNotEmpty) {
    result = segments.join('/');
  } else if (hasTildeRoot) {
    result = '~';
  } else {
    result = '.';
  }

  if (hasTrailingSlash && result != '/' && result != '.' && result != '~') {
    result += '/';
  } else if (hasTrailingSlash && result == '~') {
    result = '~/';
  }
  return result;
}

String _resolveDirLookup(String pathToken, String? cwd) {
  if (pathToken.isEmpty) return (cwd != null && cwd.isNotEmpty) ? cwd : '.';
  if (pathToken.startsWith('/')) return normalizePosixLikePath(pathToken);
  if (pathToken == '~' || pathToken.startsWith('~/')) {
    return normalizePosixLikePath(pathToken);
  }
  if (cwd != null && cwd.isNotEmpty) {
    return normalizePosixLikePath('$cwd/$pathToken');
  }
  return normalizePosixLikePath(pathToken);
}

({
  String dirToList,
  String filterPrefix,
  String pathPrefix,
  String quoteSuffix,
}) resolvePathComponents(
  String currentWord,
  String? cwd,
) {
  final quotePrefix = _getLeadingQuote(currentWord);
  final quoteSuffix = _getTrailingMatchingQuote(currentWord, quotePrefix);
  final unquotedWord = _stripWrappingQuotes(currentWord);

  if (unquotedWord.isEmpty ||
      unquotedWord == '.' ||
      unquotedWord == '~' ||
      unquotedWord == '..') {
    final dir = unquotedWord == '~'
        ? '~'
        : unquotedWord == '..'
            ? _resolveDirLookup('../', cwd)
            : _resolveDirLookup('', cwd);
    final visiblePrefix =
        unquotedWord.isNotEmpty ? '$quotePrefix$unquotedWord/' : quotePrefix;
    return (
      dirToList: dir,
      filterPrefix: '',
      pathPrefix: visiblePrefix,
      quoteSuffix: quoteSuffix,
    );
  }

  final lastSlash = unquotedWord.lastIndexOf('/');
  if (lastSlash >= 0) {
    final dirPart = unquotedWord.substring(0, lastSlash + 1);
    final filterPart = unquotedWord.substring(lastSlash + 1);
    final decodedDirPart = _decodeShellPathFragment(dirPart);
    final decodedFilterPart = _decodeShellPathFragment(filterPart);
    return (
      dirToList: _resolveDirLookup(decodedDirPart, cwd),
      filterPrefix: decodedFilterPart,
      pathPrefix: '$quotePrefix$dirPart',
      quoteSuffix: quoteSuffix,
    );
  }

  return (
    dirToList: _resolveDirLookup('', cwd),
    filterPrefix: _decodeShellPathFragment(unquotedWord),
    pathPrefix: quotePrefix,
    quoteSuffix: quoteSuffix,
  );
}

List<DirEntry> sortPathEntries(List<DirEntry> entries) {
  final copy = [...entries];
  copy.sort((left, right) {
    final leftRank = _entryRank(left.type);
    final rightRank = _entryRank(right.type);
    if (leftRank != rightRank) return leftRank.compareTo(rightRank);
    return left.name.toLowerCase().compareTo(right.name.toLowerCase());
  });
  return copy;
}

int _entryRank(DirEntryType type) => switch (type) {
      DirEntryType.directory => 0,
      DirEntryType.symlink => 1,
      DirEntryType.file => 2,
    };

class _CachedDirEntries {
  const _CachedDirEntries(this.entries, this.timestamp);
  final List<DirEntry> entries;
  final DateTime timestamp;
}

class RemotePathCompleter {
  RemotePathCompleter({
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static const cacheTtl = Duration(seconds: 5);
  static const maxFullCacheSize = 30;
  static const maxFilteredCacheSize = 60;

  final DateTime Function() _now;
  final _fullDirCache = <String, _CachedDirEntries>{};
  final _filteredDirCache = <String, _CachedDirEntries>{};
  final _inFlight = <String, Future<List<DirEntry>>>{};

  void clearCache() {
    _fullDirCache.clear();
    _filteredDirCache.clear();
  }

  Future<List<DirEntry>> getPathSuggestions(
    CompletionContext ctx, {
    required String sessionId,
    required RemoteDirectoryLister? lister,
    String? cwd,
    bool foldersOnly = false,
  }) async {
    if (lister == null) return const [];
    final resolved = resolvePathComponents(ctx.currentWord, cwd);
    final entries = await listDirectoryEntries(
      resolved.dirToList,
      sessionId: sessionId,
      lister: lister,
      foldersOnly: foldersOnly,
      filterPrefix: resolved.filterPrefix,
      limit: 100,
    );
    return sortPathEntries(entries);
  }

  Future<List<DirEntry>> listDirectoryEntries(
    String dirPath, {
    required String sessionId,
    required RemoteDirectoryLister? lister,
    bool foldersOnly = false,
    String filterPrefix = '',
    int limit = 100,
  }) async {
    if (lister == null) return const [];
    final normalizedPrefix = filterPrefix.toLowerCase();
    final maxEntries = limit.clamp(1, 200);
    final baseKey = '$sessionId:$dirPath:$foldersOnly';
    final fullKey = '$baseKey:all';
    final filteredKey = '$baseKey:prefix:$normalizedPrefix:$maxEntries';
    final bypassCache =
        !dirPath.startsWith('/') && dirPath != '~' && !dirPath.startsWith('~/');
    final requestKey = normalizedPrefix.isNotEmpty ? filteredKey : fullKey;

    if (!bypassCache) {
      final fullCached = _fullDirCache[fullKey];
      if (_isFresh(fullCached)) {
        return _filterEntries(
            fullCached!.entries, normalizedPrefix, maxEntries);
      }
      if (normalizedPrefix.isNotEmpty) {
        final filteredCached = _filteredDirCache[filteredKey];
        if (_isFresh(filteredCached)) {
          return filteredCached!.entries;
        }
      }
      final existingFull = _inFlight[fullKey];
      if (existingFull != null) {
        return _filterEntries(await existingFull, normalizedPrefix, maxEntries);
      }
      final existing = _inFlight[requestKey];
      if (existing != null) return existing;
    }

    final future = () async {
      try {
        final entries = await lister(
          dirPath,
          foldersOnly: foldersOnly,
          filterPrefix: normalizedPrefix.isNotEmpty ? normalizedPrefix : null,
          limit: maxEntries,
        );
        if (!bypassCache && entries.isNotEmpty) {
          final ts = _now();
          if (normalizedPrefix.isNotEmpty) {
            _filteredDirCache[requestKey] = _CachedDirEntries(entries, ts);
            _evictOldest(_filteredDirCache, maxFilteredCacheSize);
          } else {
            _fullDirCache[requestKey] = _CachedDirEntries(entries, ts);
            _evictOldest(_fullDirCache, maxFullCacheSize);
          }
        }
        return entries;
      } catch (_) {
        return const <DirEntry>[];
      } finally {
        if (!bypassCache) {
          _inFlight.remove(requestKey);
        }
      }
    }();

    if (!bypassCache) {
      _inFlight[requestKey] = future;
    }
    return future;
  }

  bool _isFresh(_CachedDirEntries? entry) =>
      entry != null && _now().difference(entry.timestamp) < cacheTtl;

  static List<DirEntry> _filterEntries(
    List<DirEntry> entries,
    String prefix,
    int limit,
  ) {
    if (prefix.isEmpty) {
      return entries.length <= limit ? entries : entries.sublist(0, limit);
    }
    final filtered = <DirEntry>[];
    for (final entry in entries) {
      if (entry.name.toLowerCase().startsWith(prefix)) {
        filtered.add(entry);
        if (filtered.length >= limit) break;
      }
    }
    return filtered;
  }

  static void _evictOldest(
    Map<String, _CachedDirEntries> cache,
    int maxSize,
  ) {
    while (cache.length > maxSize) {
      cache.remove(cache.keys.first);
    }
  }
}

/// Lists remote POSIX directory entries over an active [SSHClient].
RemoteDirectoryLister createSshDirectoryLister(SSHClient client) {
  return (
    String dirPath, {
    required bool foldersOnly,
    String? filterPrefix,
    int limit = 100,
  }) async {
    final targetExpr = _shellDirExpression(dirPath);
    final cmd = 'LC_ALL=C sh -c '
        '${shellEscape('target=$targetExpr; '
            '[ -d "\$target" ] || exit 0; '
            'ls -1Ap "\$target" 2>/dev/null | head -n $limit')}';
    try {
      final session =
          await client.execute(cmd).timeout(const Duration(milliseconds: 2500));
      final stdout = await utf8.decoder
          .bind(session.stdout)
          .join()
          .timeout(const Duration(milliseconds: 2500));
      await session.done.timeout(const Duration(milliseconds: 500));
      return parseLsDirectoryOutput(
        stdout,
        foldersOnly: foldersOnly,
        filterPrefix: filterPrefix,
        limit: limit,
      );
    } catch (_) {
      return const [];
    }
  };
}

String _shellDirExpression(String dirPath) {
  if (dirPath == '~' || dirPath == '~/') {
    return r'"$HOME"';
  }
  if (dirPath.startsWith('~/')) {
    final rest = dirPath.substring(2);
    return '"\$HOME/"${shellEscape(rest)}';
  }
  return shellEscape(dirPath.isEmpty ? '.' : dirPath);
}

List<DirEntry> parseLsDirectoryOutput(
  String stdout, {
  bool foldersOnly = false,
  String? filterPrefix,
  int limit = 100,
}) {
  final lowerPrefix = (filterPrefix ?? '').toLowerCase();
  final entries = <DirEntry>[];
  for (final rawLine in const LineSplitter().convert(stdout)) {
    final line = rawLine.trimRight();
    if (line.isEmpty ||
        line == '.' ||
        line == '..' ||
        line == './' ||
        line == '../') {
      continue;
    }
    DirEntryType type;
    String name;
    if (line.endsWith('/')) {
      type = DirEntryType.directory;
      name = line.substring(0, line.length - 1);
    } else if (line.endsWith('@')) {
      type = DirEntryType.symlink;
      name = line.substring(0, line.length - 1);
    } else {
      type = DirEntryType.file;
      name = line;
    }
    if (name.isEmpty) continue;
    if (foldersOnly &&
        type != DirEntryType.directory &&
        type != DirEntryType.symlink) {
      continue;
    }
    if (lowerPrefix.isNotEmpty && !name.toLowerCase().startsWith(lowerPrefix)) {
      continue;
    }
    entries.add(DirEntry(name: name, type: type));
    if (entries.length >= limit) break;
  }
  return entries;
}
