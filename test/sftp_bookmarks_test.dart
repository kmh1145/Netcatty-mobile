import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/sftp_bookmark_controller.dart';
import 'package:netcatty_mobile/domain/models/sftp_bookmark.dart';
import 'package:netcatty_mobile/infrastructure/ssh/sftp_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/sftp_bookmark_store.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/sftp_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDirectoryService extends MountableFileTransferService {
  _FakeDirectoryService(this._dirs);

  final Map<String, List<RemoteEntry>> _dirs;

  @override
  String get id => 'local';
  @override
  String get displayName => '手机存储';
  @override
  bool get isLocal => true;
  @override
  String get rootPath => '/';
  @override
  bool get isMounted => true;
  @override
  String? get mountedDirectoryName => 'Mock';
  @override
  bool get usesAppDocuments => true;
  @override
  Future<bool> mount() async => true;
  @override
  String displayPath(String path) => path;
  @override
  String joinPath(String parent, String child) =>
      parent == '/' ? '/$child' : '$parent/$child';
  @override
  String parentPath(String path) {
    if (path == '/' || path.isEmpty) return '/';
    final idx = path.lastIndexOf('/');
    return idx <= 0 ? '/' : path.substring(0, idx);
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final entries = _dirs[path];
    if (entries == null) {
      throw StateError('No such directory: $path');
    }
    return entries;
  }

  @override
  Stream<Uint8List> readStream(
    String path, {
    int startOffset = 0,
    TransferProgressCallback? onProgress,
  }) =>
      const Stream.empty();

  @override
  Future<void> writeStream(
    String path,
    Stream<Uint8List> data, {
    int startOffset = 0,
    bool truncate = true,
    TransferProgressCallback? onProgress,
  }) async {}

  @override
  Future<int?> fileSize(String path) async => 0;
  @override
  Future<void> mkdir(String path) async {}
  @override
  Future<void> ensureDirectory(String path) async {}
  @override
  Future<void> rename(String from, String to) async {}
  @override
  Future<void> delete(RemoteEntry entry) async {}
}

void main() {
  group('SftpBookmarkController', () {
    test('manages per-host bookmarks, rename, reorder, and 8-item MRU recent',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final ctrl = SftpBookmarkController(SftpBookmarkStore(prefs));

      final b1 = await ctrl.addBookmark('host-a', '/var/log', name: 'Logs');
      final b2 = await ctrl.addBookmark('host-a', '/etc/nginx');
      await ctrl.addBookmark('host-b', '/home/user');

      expect(b1?.name, 'Logs');
      expect(b2?.name, 'nginx');
      expect(ctrl.bookmarksFor('host-a').length, 2);
      expect(ctrl.bookmarksFor('host-b').length, 1);

      await ctrl.renameBookmark('host-a', b2!.id, 'Nginx Conf');
      expect(ctrl.bookmarksFor('host-a')[1].name, 'Nginx Conf');

      await ctrl.reorderBookmarks('host-a', 1, 0);
      expect(ctrl.bookmarksFor('host-a').first.name, 'Nginx Conf');

      // MRU recent paths capped at 8.
      for (var i = 0; i < 12; i++) {
        await ctrl.recordRecentPath('host-a', '/path/$i');
      }
      final recent = ctrl.recentPathsFor('host-a');
      expect(recent.length, HostSftpBookmarks.maxRecentPaths);
      expect(recent.first, '/path/11');

      // Persists locally in SharedPreferences without touching Vault key.
      expect(
        prefs.getString('netcatty_mobile_sftp_bookmarks_v1'),
        isNotNull,
      );
      expect(prefs.getString('netcatty_mobile_vault_v1'), isNull);

      final reloaded = SftpBookmarkController(SftpBookmarkStore(prefs));
      expect(reloaded.bookmarksFor('host-a').first.name, 'Nginx Conf');

      await ctrl.removeBookmark('host-a', b1!.id);
      expect(ctrl.bookmarksFor('host-a').length, 1);
    });
  });

  group('SFTP bookmark UI', () {
    testWidgets('bookmarks folder and handles deleted bookmark gracefully',
        (tester) async {
      final dirs = <String, List<RemoteEntry>>{
        '/': [
          const RemoteEntry(
            name: 'logs',
            path: '/logs',
            isDirectory: true,
            size: 0,
          ),
        ],
        '/logs': [
          const RemoteEntry(
            name: 'app.log',
            path: '/logs/app.log',
            isDirectory: false,
            size: 12,
          ),
        ],
      };
      SharedPreferences.setMockInitialValues({
        'netcatty_mobile_sftp_bookmarks_v1': jsonEncode({
          'local': {
            'bookmarks': [
              {
                'id': 'missing-1',
                'name': 'Missing Dir',
                'path': '/does/not/exist',
                'createdAt': 1,
              },
            ],
            'recentPaths': <String>[],
          },
        }),
      });
      final repo = await VaultRepository.open();
      final service = _FakeDirectoryService(dirs);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [vaultRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            home: Scaffold(
              body: SftpScreen(localService: Future.value(service)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to single-pane mode so we have one clear path bar.
      await tester.tap(find.byKey(const ValueKey('sftp-pane-mode-toggle')));
      await tester.pumpAndSettle();

      // Navigate into /logs and bookmark it.
      await tester.tap(find.text('logs'));
      await tester.pumpAndSettle();
      expect(find.text('app.log'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('sftp-bookmark-star-当前')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sftp-bookmark-save')));
      await tester.pumpAndSettle();

      // Open bookmarks sheet and tap the missing bookmark -> stays on /logs with SnackBar.
      await tester.tap(find.byKey(const ValueKey('sftp-path-bookmarks-当前')));
      await tester.pumpAndSettle();
      expect(find.text('logs'), findsOneWidget);
      await tester.tap(find.text('Missing Dir'));
      await tester.pumpAndSettle();

      expect(find.text('app.log'), findsOneWidget);
      expect(find.textContaining('目录不存在或无法访问'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
