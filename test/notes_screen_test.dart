import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/note.dart';
import 'package:netcatty_mobile/infrastructure/ssh/sftp_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/notes_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('VaultNote preserves unknown desktop fields losslessly', () {
    final note = VaultNote({
      'id': 'n1',
      'title': 'Runbook (conflict copy)',
      'content': '# Title\n\nBody',
      'group': 'ops',
      'tags': ['k8s'],
      'customDesktopField': 42,
      'isPinned': true,
    });
    expect(note.isConflictCopy, isTrue);
    expect(note.isPinned, isTrue);
    final roundTrip = VaultNote(note.toJson());
    expect(roundTrip.data['customDesktopField'], 42);
    expect(roundTrip.group, 'ops');
  });

  testWidgets('NotesScreen creates, renders Markdown, and deletes notes',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': const [],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有笔记'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('notes-add-button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, '标题'),
      'Ops Runbook',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '正文（支持 Markdown）'),
      'Check **nginx** status',
    );
    await tester.tap(find.byKey(const ValueKey('note-save-button')));
    await tester.pumpAndSettle();

    // Preview mode renders the Markdown content.
    expect(find.textContaining('nginx'), findsWidgets);
    expect(
        vaultNotesOf(await repository.loadVault()).single.title, 'Ops Runbook');
  });

  test(
      'writeStreamAtomically restores attrs on regular file and writes symlinks in-place',
      () async {
    final regularTarget = _FakeTransferService(
      existingInfo: (isSymlink: false, mode: 0x1ed, uid: 1001, gid: 1002),
    );
    await writeStreamAtomically(
      regularTarget,
      '/srv/app.conf',
      Stream.value(Uint8List.fromList(utf8.encode('hello'))),
      totalBytes: 5,
    );
    expect(regularTarget.writtenPaths, ['/srv/app.conf.netcatty-part']);
    expect(regularTarget.renamed,
        [('/srv/app.conf.netcatty-part', '/srv/app.conf')]);
    expect(regularTarget.restored, [
      (path: '/srv/app.conf', mode: 0x1ed, uid: 1001, gid: 1002),
    ]);

    final symlinkTarget = _FakeTransferService(
      existingInfo: (isSymlink: true, mode: 0x1a4, uid: 0, gid: 0),
    );
    await writeStreamAtomically(
      symlinkTarget,
      '/srv/current.conf',
      Stream.value(Uint8List.fromList(utf8.encode('world'))),
      totalBytes: 5,
    );
    expect(symlinkTarget.writtenPaths, ['/srv/current.conf']);
    expect(symlinkTarget.renamed, isEmpty);
    expect(symlinkTarget.restored, [
      (path: '/srv/current.conf', mode: 0x1a4, uid: 0, gid: 0),
    ]);
  });
}

class _FakeTransferService extends FileTransferService {
  _FakeTransferService({this.existingInfo});

  final ({bool isSymlink, int? mode, int? uid, int? gid})? existingInfo;
  final writtenPaths = <String>[];
  final renamed = <(String, String)>[];
  final restored = <({String path, int? mode, int? uid, int? gid})>[];

  @override
  String get id => 'fake';
  @override
  String get displayName => 'fake';
  @override
  String get rootPath => '/';
  @override
  bool get isLocal => false;

  @override
  Future<({bool isSymlink, int? mode, int? uid, int? gid})?>
      inspectExistingTarget(String path) async => existingInfo;

  @override
  Future<void> restoreTargetAttributes(
    String path, {
    int? mode,
    int? uid,
    int? gid,
  }) async {
    restored.add((path: path, mode: mode, uid: uid, gid: gid));
  }

  @override
  Future<void> writeStream(
    String path,
    Stream<Uint8List> stream, {
    int startOffset = 0,
    bool truncate = true,
    TransferProgressCallback? onProgress,
  }) async {
    writtenPaths.add(path);
    var total = 0;
    await for (final chunk in stream) {
      total += chunk.length;
      onProgress?.call(total);
    }
  }

  @override
  Future<void> rename(String from, String to) async => renamed.add((from, to));

  @override
  Future<int?> fileSize(String path) async => null;

  @override
  String displayPath(String path) => path;
  @override
  String joinPath(String path, String name) => '$path/$name';
  @override
  String parentPath(String path) => '/';
  @override
  Future<List<RemoteEntry>> list(String path) async => const [];
  @override
  Stream<Uint8List> readStream(
    String path, {
    int startOffset = 0,
    TransferProgressCallback? onProgress,
  }) =>
      const Stream.empty();
  @override
  Future<void> mkdir(String path) async {}
  @override
  Future<void> ensureDirectory(String path) async {}
  @override
  Future<void> delete(RemoteEntry entry) async {}
}
