import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/vault_repository.dart';
import 'shell_tokenizer.dart';

final commandHistoryStoreProvider = Provider<CommandHistoryStore>((ref) {
  final repo = ref.watch(vaultRepositoryProvider);
  final store = CommandHistoryStore(preferences: repo.preferences);
  ref.onDispose(store.dispose);
  return store;
});

class HistoryEntry {
  HistoryEntry({
    required this.command,
    required this.hostId,
    this.os = 'linux',
    required this.frequency,
    required this.lastUsedAt,
    required this.createdAt,
  });

  factory HistoryEntry.fromJson(Map<String, dynamic> json) => HistoryEntry(
        command: json['command']?.toString() ?? '',
        hostId: json['hostId']?.toString() ?? '',
        os: json['os']?.toString() ?? 'linux',
        frequency: (json['frequency'] as num?)?.toInt() ?? 1,
        lastUsedAt: (json['lastUsedAt'] as num?)?.toInt() ?? 0,
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      );

  final String command;
  final String hostId;
  final String os;
  int frequency;
  int lastUsedAt;
  final int createdAt;

  Map<String, dynamic> toJson() => {
        'command': command,
        'hostId': hostId,
        'os': os,
        'frequency': frequency,
        'lastUsedAt': lastUsedAt,
        'createdAt': createdAt,
      };
}

class CommandHistoryStore {
  CommandHistoryStore({
    SharedPreferences? preferences,
    int Function()? nowMillis,
  })  : _preferences = preferences,
        _nowMillis = nowMillis ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const storageKey = 'netcatty_mobile_command_history_v1';
  static const maxEntries = 3000;
  static const maxEntriesPerHost = 1000;

  final SharedPreferences? _preferences;
  final int Function() _nowMillis;
  final _clearedController = StreamController<void>.broadcast();

  List<HistoryEntry>? _entries;
  Timer? _saveTimer;

  Stream<void> get onCleared => _clearedController.stream;

  List<HistoryEntry> _load() {
    if (_entries != null) return _entries!;
    final raw = _preferences?.getString(storageKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['entries'] is List) {
          _entries = (decoded['entries'] as List)
              .whereType<Map>()
              .map(
                (item) => HistoryEntry.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .where((entry) => entry.command.isNotEmpty)
              .toList();
          return _entries!;
        }
      } catch (_) {
        // Reset corrupted history store.
      }
    }
    _entries = <HistoryEntry>[];
    return _entries!;
  }

  void _scheduleSave() {
    if (_preferences == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      _saveTimer = null;
      unawaited(flush());
    });
  }

  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final prefs = _preferences;
    if (prefs == null) return;
    final entries = _load();
    await prefs.setString(
      storageKey,
      jsonEncode({
        'version': 1,
        'entries': entries.map((e) => e.toJson()).toList(growable: false),
      }),
    );
  }

  double _scoreEntryAt(HistoryEntry entry, int nowMs) {
    final ageMs = math.max(0, nowMs - entry.lastUsedAt);
    final ageHours = ageMs / (1000 * 60 * 60);
    final recencyScore = math.pow(0.5, ageHours / 24).toDouble();
    return entry.frequency * recencyScore;
  }

  void recordCommand(
    String command, {
    required String hostId,
    String os = 'linux',
  }) {
    final trimmed = command.trim();
    if (trimmed.isEmpty || trimmed.length > 2000) return;

    final entries = _load();
    final now = _nowMillis();
    final idx = entries.indexWhere(
      (entry) => entry.command == trimmed && entry.hostId == hostId,
    );
    if (idx >= 0) {
      entries[idx].frequency += 1;
      entries[idx].lastUsedAt = now;
    } else {
      entries.add(
        HistoryEntry(
          command: trimmed,
          hostId: hostId,
          os: os,
          frequency: 1,
          lastUsedAt: now,
          createdAt: now,
        ),
      );
    }

    final hostEntries =
        entries.where((entry) => entry.hostId == hostId).toList();
    if (hostEntries.length > maxEntriesPerHost) {
      hostEntries.sort(
        (a, b) => _scoreEntryAt(a, now).compareTo(_scoreEntryAt(b, now)),
      );
      final toRemove = hostEntries
          .take(hostEntries.length - maxEntriesPerHost)
          .map((e) => e.command)
          .toSet();
      entries.removeWhere(
        (entry) => entry.hostId == hostId && toRemove.contains(entry.command),
      );
    }

    if (entries.length > maxEntries) {
      entries.sort(
        (a, b) => _scoreEntryAt(b, now).compareTo(_scoreEntryAt(a, now)),
      );
      entries.removeRange(maxEntries, entries.length);
    }

    _scheduleSave();
  }

  List<HistoryEntry> queryHistory(
    String prefix, {
    String? hostId,
    int limit = 20,
  }) {
    if (limit <= 0) return const [];
    final entries = _load();
    final lowerPrefix = prefix.toLowerCase();
    final now = _nowMillis();

    final best = <_RankedHistory>[];
    for (final entry in entries) {
      if (hostId != null && entry.hostId != hostId) continue;
      if (!entry.command.toLowerCase().startsWith(lowerPrefix)) continue;
      if (entry.command == prefix) continue;
      _retainMatch(best, entry, _scoreEntryAt(entry, now), limit);
    }
    return best.map((item) => item.entry).toList(growable: false);
  }

  List<HistoryEntry> queryRecentHistoryByCommand({
    required String commandName,
    String? excludeCommand,
    String argumentPrefix = '',
    String? hostId,
    int limit = 3,
  }) {
    if (commandName.isEmpty || limit <= 0) return const [];
    final entries = _load();
    final trimmedCommandName = commandName.trim().toLowerCase();
    final commandPrefix = '$trimmedCommandName ';
    final normalizedArgPrefix = _normalizeArgumentToken(argumentPrefix);

    final best = <_RankedHistory>[];
    for (final entry in entries) {
      if (hostId != null && entry.hostId != hostId) continue;
      final lowerCommand = entry.command.toLowerCase();
      if (lowerCommand != trimmedCommandName &&
          !lowerCommand.startsWith(commandPrefix)) {
        continue;
      }
      if (excludeCommand != null && entry.command == excludeCommand) continue;
      if (normalizedArgPrefix.isNotEmpty) {
        final tokens = tokenizeShellLike(entry.command);
        final currentToken = tokens.isEmpty ? '' : tokens.last;
        if (!_normalizeArgumentToken(currentToken)
            .startsWith(normalizedArgPrefix)) {
          continue;
        }
      }
      _retainMatch(best, entry, entry.lastUsedAt.toDouble(), limit);
    }
    return best.map((item) => item.entry).toList(growable: false);
  }

  List<HistoryEntry> fuzzyQueryHistory(
    String query, {
    String? hostId,
    int limit = 10,
  }) {
    if (limit <= 0 || query.isEmpty) return const [];
    final entries = _load();
    final lowerQuery = query.toLowerCase();
    final now = _nowMillis();

    final best = <_RankedHistory>[];
    for (final entry in entries) {
      if (hostId != null && entry.hostId != hostId) continue;
      if (entry.command == query) continue;
      final score = _fuzzyScore(lowerQuery, entry.command.toLowerCase());
      if (score > 0) {
        _retainMatch(best, entry, score * _scoreEntryAt(entry, now), limit);
      }
    }
    return best.map((item) => item.entry).toList(growable: false);
  }

  Future<void> clearAll() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    _entries = <HistoryEntry>[];
    await _preferences?.remove(storageKey);
    if (!_clearedController.isClosed) {
      _clearedController.add(null);
    }
  }

  Future<void> clearForHost(String hostId) async {
    final entries = _load();
    entries.removeWhere((entry) => entry.hostId == hostId);
    await flush();
  }

  void dispose() {
    _saveTimer?.cancel();
    _saveTimer = null;
    unawaited(_clearedController.close());
  }

  void _retainMatch(
    List<_RankedHistory> best,
    HistoryEntry entry,
    double score,
    int limit,
  ) {
    if (best.length >= limit && score <= best.last.score) return;
    final duplicate = best.indexWhere((c) => c.entry.command == entry.command);
    if (duplicate >= 0) {
      if (score <= best[duplicate].score) return;
      best.removeAt(duplicate);
    }
    final insertAt = best.indexWhere((c) => score > c.score);
    if (best.length >= limit) best.removeLast();
    best.insert(
      insertAt < 0 ? best.length : insertAt,
      _RankedHistory(entry, score),
    );
  }

  static String _normalizeArgumentToken(String token) {
    var result = token.trim();
    if (result.startsWith("'") || result.startsWith('"')) {
      result = result.substring(1);
    }
    if (result.endsWith("'") || result.endsWith('"')) {
      result = result.substring(0, result.length - 1);
    }
    return result.replaceAll(r'\ ', ' ').toLowerCase();
  }

  static double _fuzzyScore(String query, String target) {
    if (query.isEmpty || query.length > target.length) return 0;
    var score = 0.0;
    var searchFrom = 0;
    var prevMatchIdx = -2;
    for (var qi = 0; qi < query.length; qi++) {
      final idx = target.indexOf(query[qi], searchFrom);
      if (idx < 0) return 0;
      if (idx == 0) score += 10;
      if (idx == prevMatchIdx + 1) score += 5;
      if (idx == 0 ||
          target[idx - 1] == ' ' ||
          target[idx - 1] == '/' ||
          target[idx - 1] == '-' ||
          target[idx - 1] == '_') {
        score += 3;
      }
      score += 1;
      prevMatchIdx = idx;
      searchFrom = idx + 1;
    }
    return score;
  }
}

class _RankedHistory {
  const _RankedHistory(this.entry, this.score);
  final HistoryEntry entry;
  final double score;
}
