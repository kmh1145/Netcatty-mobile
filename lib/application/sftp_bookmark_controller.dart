import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../domain/models/sftp_bookmark.dart';
import '../infrastructure/storage/sftp_bookmark_store.dart';
import '../infrastructure/storage/vault_repository.dart';

final sftpBookmarkStoreProvider = Provider<SftpBookmarkStore>(
  (ref) => SftpBookmarkStore(ref.watch(vaultRepositoryProvider).preferences),
);

final sftpBookmarkControllerProvider = StateNotifierProvider<
    SftpBookmarkController, Map<String, HostSftpBookmarks>>(
  (ref) => SftpBookmarkController(ref.watch(sftpBookmarkStoreProvider)),
);

class SftpBookmarkController
    extends StateNotifier<Map<String, HostSftpBookmarks>> {
  SftpBookmarkController(this._store) : super(_store.loadAll());

  final SftpBookmarkStore _store;

  HostSftpBookmarks forHost(String hostId) =>
      state[hostId] ?? const HostSftpBookmarks();

  List<SftpBookmark> bookmarksFor(String hostId) => forHost(hostId).bookmarks;

  List<String> recentPathsFor(String hostId) => forHost(hostId).recentPaths;

  SftpBookmark? findByPath(String hostId, String path) {
    final normalized = _normalizePath(path);
    for (final bookmark in bookmarksFor(hostId)) {
      if (_normalizePath(bookmark.path) == normalized) return bookmark;
    }
    return null;
  }

  bool isBookmarked(String hostId, String path) =>
      findByPath(hostId, path) != null;

  Future<SftpBookmark?> addBookmark(
    String hostId,
    String path, {
    String? name,
  }) async {
    final normalized = _normalizePath(path);
    if (hostId.isEmpty || normalized.isEmpty) return null;
    final current = forHost(hostId);
    final existing = findByPath(hostId, normalized);
    final trimmedName = name?.trim() ?? '';
    final effectiveName =
        trimmedName.isEmpty ? defaultBookmarkName(normalized) : trimmedName;

    if (existing != null) {
      final updated = existing.copyWith(name: effectiveName);
      final next = [
        for (final item in current.bookmarks)
          item.id == existing.id ? updated : item,
      ];
      await _saveHost(hostId, current.copyWith(bookmarks: next));
      return updated;
    }

    final created = SftpBookmark(
      id: const Uuid().v4(),
      name: effectiveName,
      path: normalized,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _saveHost(
      hostId,
      current.copyWith(bookmarks: [...current.bookmarks, created]),
    );
    return created;
  }

  Future<void> renameBookmark(
    String hostId,
    String bookmarkId,
    String newName,
  ) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    final current = forHost(hostId);
    final next = [
      for (final item in current.bookmarks)
        item.id == bookmarkId ? item.copyWith(name: trimmed) : item,
    ];
    await _saveHost(hostId, current.copyWith(bookmarks: next));
  }

  Future<void> removeBookmark(String hostId, String bookmarkId) async {
    final current = forHost(hostId);
    final next = current.bookmarks
        .where((item) => item.id != bookmarkId)
        .toList(growable: false);
    await _saveHost(hostId, current.copyWith(bookmarks: next));
  }

  Future<void> reorderBookmarks(
    String hostId,
    int oldIndex,
    int newIndex,
  ) async {
    final current = forHost(hostId);
    final list = [...current.bookmarks];
    if (oldIndex < 0 || oldIndex >= list.length) return;
    if (newIndex > oldIndex) newIndex--;
    if (newIndex < 0 || newIndex >= list.length) return;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    await _saveHost(hostId, current.copyWith(bookmarks: list));
  }

  Future<void> recordRecentPath(String hostId, String path) async {
    final normalized = _normalizePath(path);
    if (hostId.isEmpty || normalized.isEmpty) return;
    final current = forHost(hostId);
    if (current.recentPaths.isNotEmpty &&
        current.recentPaths.first == normalized) {
      return;
    }
    final next = <String>[
      normalized,
      for (final item in current.recentPaths)
        if (item != normalized) item,
    ].take(HostSftpBookmarks.maxRecentPaths).toList(growable: false);
    await _saveHost(hostId, current.copyWith(recentPaths: next));
  }

  Future<void> clearRecentPaths(String hostId) async {
    final current = forHost(hostId);
    if (current.recentPaths.isEmpty) return;
    await _saveHost(hostId, current.copyWith(recentPaths: const []));
  }

  Future<void> _saveHost(String hostId, HostSftpBookmarks nextHost) async {
    final next = Map<String, HostSftpBookmarks>.of(state);
    if (nextHost.bookmarks.isEmpty && nextHost.recentPaths.isEmpty) {
      next.remove(hostId);
    } else {
      next[hostId] = nextHost;
    }
    state = Map<String, HostSftpBookmarks>.unmodifiable(next);
    await _store.saveAll(state);
  }

  static String defaultBookmarkName(String path) {
    final normalized = _normalizePath(path);
    if (normalized == '/') return '/';
    final slash = normalized.lastIndexOf('/');
    if (slash < 0 || slash == normalized.length - 1) return normalized;
    return normalized.substring(slash + 1);
  }

  static String _normalizePath(String path) {
    final trimmed = path.trim();
    if (trimmed.length > 1 && trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }
}
