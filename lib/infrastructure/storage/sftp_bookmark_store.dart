import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/sftp_bookmark.dart';

/// Persists mobile-only SFTP directory bookmarks and recent paths locally in
/// [SharedPreferences], keyed by host ID so desktop Vault sync is untouched.
class SftpBookmarkStore {
  const SftpBookmarkStore(this._preferences);

  static const storageKey = 'netcatty_mobile_sftp_bookmarks_v1';

  final SharedPreferences _preferences;

  Map<String, HostSftpBookmarks> loadAll() {
    final raw = _preferences.getString(storageKey);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final result = <String, HostSftpBookmarks>{};
      for (final entry in decoded.entries) {
        final hostId = entry.key.toString();
        if (hostId.isEmpty || entry.value is! Map) continue;
        result[hostId] = HostSftpBookmarks.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
      return Map<String, HostSftpBookmarks>.unmodifiable(result);
    } on Object {
      return const {};
    }
  }

  Future<void> saveAll(Map<String, HostSftpBookmarks> data) async {
    final encoded = <String, dynamic>{
      for (final entry in data.entries)
        if (entry.value.bookmarks.isNotEmpty ||
            entry.value.recentPaths.isNotEmpty)
          entry.key: entry.value.toJson(),
    };
    await _preferences.setString(storageKey, jsonEncode(encoded));
  }
}
