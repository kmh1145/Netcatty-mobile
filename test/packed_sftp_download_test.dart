import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ssh/file_selection.dart';
import 'package:netcatty_mobile/infrastructure/ssh/packed_sftp_download.dart';
import 'package:netcatty_mobile/infrastructure/ssh/sftp_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:xterm2/xterm.dart';

void main() {
  group('buildPackedDownloadCommand & sanitizeTarMemberPath', () {
    test('quotes paths and names safely for POSIX shells', () {
      final cmd = buildPackedDownloadCommand(
        "/var/log/app's dir",
        ['error.log', "sub'dir"],
      );
      expect(
        cmd,
        "tar -cf - -C '/var/log/app'\\''s dir' -- 'error.log' 'sub'\\''dir' | gzip -1",
      );
    });

    test('rejects invalid member names in command builder', () {
      expect(
        () => buildPackedDownloadCommand('/tmp', ['../escape']),
        throwsA(isA<PackedTarSecurityException>()),
      );
      expect(
        () => buildPackedDownloadCommand('/tmp', ['a/b']),
        throwsA(isA<PackedTarSecurityException>()),
      );
    });

    test('sanitizeTarMemberPath blocks traversal and absolute paths', () {
      expect(
        sanitizeTarMemberPath('./logs/2026/app.log'),
        ['logs', '2026', 'app.log'],
      );
      expect(
        () => sanitizeTarMemberPath('logs/../../etc/passwd'),
        throwsA(isA<PackedTarSecurityException>()),
      );
      expect(
        () => sanitizeTarMemberPath('/etc/passwd'),
        throwsA(isA<PackedTarSecurityException>()),
      );
      expect(
        () => sanitizeTarMemberPath(r'C:\Windows\system.ini'),
        throwsA(isA<PackedTarSecurityException>()),
      );
    });
  });

  group('shouldUsePackedDownload', () {
    test(
        'requires enabled flag, remote SftpService, local target, dir or multi',
        () {
      final remote = SftpService(_dummySession());
      final local = _MemoryLocalService();
      const singleFile = RemoteEntry(
        name: 'a.txt',
        path: '/a.txt',
        isDirectory: false,
        size: 10,
      );
      const dir = RemoteEntry(
        name: 'logs',
        path: '/logs',
        isDirectory: true,
        size: 0,
      );

      expect(
        shouldUsePackedDownload(
          FileSelection(remote, [dir]),
          local,
          enabled: true,
        ),
        isTrue,
      );
      expect(
        shouldUsePackedDownload(
          FileSelection(remote, [singleFile, dir]),
          local,
          enabled: true,
        ),
        isTrue,
      );
      expect(
        shouldUsePackedDownload(
          FileSelection(remote, [singleFile]),
          local,
          enabled: true,
        ),
        isFalse,
      );
      expect(
        shouldUsePackedDownload(
          FileSelection(remote, [dir]),
          local,
          enabled: false,
        ),
        isFalse,
      );
      expect(
        shouldUsePackedDownload(
          FileSelection(local, [dir]),
          remote,
          enabled: true,
        ),
        isFalse,
      );
    });
  });

  group('unpackTarGzipStream', () {
    test('extracts nested directories top-down (Android SAF compatible)',
        () async {
      final target = _MemoryLocalService(requireTopDownDirs: true);
      final tarGz = _buildTarGz([
        _TarEntryInput.dir('logs'),
        _TarEntryInput.dir('logs/2026'),
        _TarEntryInput.file('logs/2026/app.log', utf8.encode('hello log\n')),
        _TarEntryInput.file('notes.txt', utf8.encode('readme')),
      ]);

      await unpackTarGzipStream(
        Stream.fromIterable([
          Uint8List.fromList(tarGz.sublist(0, 17)),
          Uint8List.fromList(tarGz.sublist(17)),
        ]),
        target,
        '/local',
      );

      expect(
        utf8.decode(target.files['/local/logs/2026/app.log']!),
        'hello log\n',
      );
      expect(utf8.decode(target.files['/local/notes.txt']!), 'readme');
      expect(
          target.directories, containsAll(['/local/logs', '/local/logs/2026']));
    });

    test('supports GNU long names and PAX extended path headers', () async {
      final target = _MemoryLocalService();
      final longSegment = 'segment_${'x' * 115}';
      final tarGz = _buildTarGz([
        _TarEntryInput.gnuLongFile('$longSegment/deep.txt', utf8.encode('gnu')),
        _TarEntryInput.paxFile('pax_dir/$longSegment.log', utf8.encode('pax')),
      ]);

      await unpackTarGzipStream(
        Stream.value(Uint8List.fromList(tarGz)),
        target,
        '/out',
      );

      expect(
        utf8.decode(target.files['/out/$longSegment/deep.txt']!),
        'gnu',
      );
      expect(
        utf8.decode(target.files['/out/pax_dir/$longSegment.log']!),
        'pax',
      );
    });

    test('rejects path traversal and symlinks cleanly without leftovers',
        () async {
      final traversalTarget = _MemoryLocalService();
      final traversalCreated = <RemoteEntry>[];
      final badTraversal = _buildTarGz([
        _TarEntryInput.file('ok.txt', utf8.encode('ok')),
        _TarEntryInput.file('../evil.txt', utf8.encode('pwn')),
      ]);

      await expectLater(
        () => unpackTarGzipStream(
          Stream.value(Uint8List.fromList(badTraversal)),
          traversalTarget,
          '/dest',
          createdEntriesOut: traversalCreated,
        ),
        throwsA(isA<PackedTarSecurityException>()),
      );
      expect(traversalTarget.files.containsKey('/dest/../evil.txt'), isFalse);

      final symlinkTarget = _MemoryLocalService();
      final badSymlink = _buildTarGz([
        _TarEntryInput.symlink('link', '/etc/shadow'),
      ]);
      await expectLater(
        () => unpackTarGzipStream(
          Stream.value(Uint8List.fromList(badSymlink)),
          symlinkTarget,
          '/dest',
        ),
        throwsA(isA<PackedTarSecurityException>()),
      );
    });
  });

  group('tryPackedSftpDownload cancellation & fallback', () {
    test('cleans up partial local files on mid-stream cancellation', () async {
      final source = _MemoryLocalService(isLocalOverride: false)
        ..files['/remote/a.txt'] = utf8.encode('alpha')
        ..directories.add('/remote');
      final target = _MemoryLocalService();
      final token = TransferCancellationToken();
      final controller = StreamController<Uint8List>();

      final partialGz = _buildTarGz([
        _TarEntryInput.dir('bundle'),
        _TarEntryInput.file('bundle/first.txt', utf8.encode('12345')),
      ]);

      final future = tryPackedSftpDownload(
        FileSelection(source, const [
          RemoteEntry(
            name: 'bundle',
            path: '/remote/bundle',
            isDirectory: true,
            size: 0,
          ),
        ]),
        target,
        '/local',
        cancellationToken: token,
        probeRunner: () async => true,
        commandRunner: (_) async => _FakePackedProcess(controller.stream),
      );

      // Push part of the gzip stream so first entry begins writing, then cancel.
      controller
          .add(Uint8List.fromList(partialGz.sublist(0, partialGz.length ~/ 2)));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      token.cancel();
      await controller.close();

      await expectLater(future, throwsA(isA<TransferCancelledException>()));
      expect(target.files, isEmpty);
    });

    test('falls back to per-file transfer when tar/gzip is unavailable',
        () async {
      final source = _MemoryLocalService(isLocalOverride: false)
        ..directories.add('/srv/logs')
        ..files['/srv/logs/a.log'] = utf8.encode('line1')
        ..files['/srv/b.txt'] = utf8.encode('line2');
      final target = _MemoryLocalService();
      final statuses = <String>[];

      // Drive fallback through tryPackedSftpDownload == false -> transferSelection.
      final selection = FileSelection(source, const [
        RemoteEntry(
          name: 'logs',
          path: '/srv/logs',
          isDirectory: true,
          size: 0,
        ),
        RemoteEntry(
          name: 'b.txt',
          path: '/srv/b.txt',
          isDirectory: false,
          size: 5,
        ),
      ]);

      final usedPacked = await tryPackedSftpDownload(
        selection,
        target,
        '/phone',
        onStatus: statuses.add,
        probeRunner: () async => false,
      );
      expect(usedPacked, isFalse);
      expect(
        statuses.any((s) => s.contains('回退')),
        isTrue,
      );

      await transferSelection(
        selection,
        target,
        '/phone',
        packedDownloadEnabled: true,
        packedProbeRunner: () async => false,
      );
      expect(utf8.decode(target.files['/phone/logs/a.log']!), 'line1');
      expect(utf8.decode(target.files['/phone/b.txt']!), 'line2');
    });
  });
}

ActiveTerminalSession _dummySession() => ActiveTerminalSession(
      id: 'sess-1',
      host: HostProfile.create(
        id: 'h1',
        label: 'Test',
        hostname: '10.0.0.1',
        port: 22,
        username: 'root',
      ),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );

class _FakePackedProcess implements PackedDownloadProcess {
  _FakePackedProcess(this.stdout);

  @override
  final Stream<Uint8List> stdout;
  @override
  final Stream<Uint8List> stderr = const Stream.empty();

  @override
  Future<int?> get exitCode async => 0;

  @override
  void kill() {}

  @override
  void close() {}
}

class _MemoryLocalService extends FileTransferService {
  _MemoryLocalService({
    this.isLocalOverride = true,
    this.requireTopDownDirs = false,
  });

  final bool isLocalOverride;
  final bool requireTopDownDirs;
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Set<String> directories = <String>{'/'};

  @override
  String get id => isLocalOverride ? 'local' : 'remote-fake';

  @override
  String get displayName => id;

  @override
  String get rootPath => '/';

  @override
  bool get isLocal => isLocalOverride;

  @override
  String displayPath(String path) => path;

  @override
  String joinPath(String path, String name) =>
      path == '/' ? '/$name' : '$path/$name';

  @override
  String parentPath(String path) {
    final parts = path.split('/')..removeWhere((v) => v.isEmpty);
    if (parts.isNotEmpty) parts.removeLast();
    return '/${parts.join('/')}';
  }

  @override
  Future<void> ensureDirectory(String path) async {
    if (requireTopDownDirs) {
      final parent = parentPath(path);
      if (parent != '/' &&
          parent != '/local' &&
          !directories.contains(parent)) {
        throw StateError('Parent missing for SAF single-level ensure: $parent');
      }
    }
    directories.add(path);
  }

  @override
  Future<void> mkdir(String path) async => directories.add(path);

  @override
  Future<int?> fileSize(String path) async => files[path]?.length;

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final prefix = path == '/' ? '/' : '$path/';
    final children = <String, RemoteEntry>{};
    for (final dir in directories) {
      if (dir == path || !dir.startsWith(prefix)) continue;
      final rest = dir.substring(prefix.length);
      if (rest.isEmpty || rest.contains('/')) continue;
      children[dir] = RemoteEntry(
        name: rest,
        path: dir,
        isDirectory: true,
        size: 0,
      );
    }
    for (final entry in files.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      final rest = entry.key.substring(prefix.length);
      if (rest.isEmpty || rest.contains('/')) continue;
      children[entry.key] = RemoteEntry(
        name: rest,
        path: entry.key,
        isDirectory: false,
        size: entry.value.length,
      );
    }
    return children.values.toList();
  }

  @override
  Stream<Uint8List> readStream(
    String path, {
    int startOffset = 0,
    TransferProgressCallback? onProgress,
  }) async* {
    final bytes = files[path] ?? Uint8List(0);
    final slice = Uint8List.sublistView(bytes, startOffset);
    onProgress?.call(slice.length);
    yield slice;
  }

  @override
  Future<void> writeStream(
    String path,
    Stream<Uint8List> stream, {
    int startOffset = 0,
    bool truncate = true,
    TransferProgressCallback? onProgress,
  }) async {
    final builder = BytesBuilder(copy: false);
    if (!truncate && files.containsKey(path)) {
      builder.add(files[path]!);
    }
    var count = 0;
    await for (final chunk in stream) {
      builder.add(chunk);
      count += chunk.length;
      onProgress?.call(count);
    }
    files[path] = builder.takeBytes();
  }

  @override
  Future<void> rename(String from, String to) async {
    final data = files.remove(from);
    if (data != null) files[to] = data;
  }

  @override
  Future<void> delete(RemoteEntry entry) async {
    if (entry.isDirectory) {
      directories.removeWhere(
        (d) => d == entry.path || d.startsWith('${entry.path}/'),
      );
      files.removeWhere((p, _) => p.startsWith('${entry.path}/'));
    } else {
      files.remove(entry.path);
    }
  }
}

class _TarEntryInput {
  _TarEntryInput._({
    required this.name,
    required this.typeFlag,
    required this.data,
    this.useGnuLong = false,
    this.usePax = false,
  });

  factory _TarEntryInput.dir(String name) => _TarEntryInput._(
        name: name,
        typeFlag: '5',
        data: Uint8List(0),
      );

  factory _TarEntryInput.file(String name, List<int> data) => _TarEntryInput._(
        name: name,
        typeFlag: '0',
        data: Uint8List.fromList(data),
      );

  factory _TarEntryInput.gnuLongFile(String name, List<int> data) =>
      _TarEntryInput._(
        name: name,
        typeFlag: '0',
        data: Uint8List.fromList(data),
        useGnuLong: true,
      );

  factory _TarEntryInput.paxFile(String name, List<int> data) =>
      _TarEntryInput._(
        name: name,
        typeFlag: '0',
        data: Uint8List.fromList(data),
        usePax: true,
      );

  factory _TarEntryInput.symlink(String name, String target) =>
      _TarEntryInput._(
        name: name,
        typeFlag: '2',
        data: Uint8List.fromList(utf8.encode(target)),
      );

  final String name;
  final String typeFlag;
  final Uint8List data;
  final bool useGnuLong;
  final bool usePax;
}

List<int> _buildTarGz(List<_TarEntryInput> entries) {
  final out = BytesBuilder(copy: false);
  for (final entry in entries) {
    if (entry.useGnuLong) {
      final pathBytes = Uint8List.fromList([...utf8.encode(entry.name), 0]);
      out.add(_tarHeader('././@LongLink', 'L', pathBytes.length));
      out.add(pathBytes);
      out.add(_padTo512(pathBytes.length));
    } else if (entry.usePax) {
      final paxBody = _encodePaxRecord('path', entry.name);
      out.add(_tarHeader('PaxHeader/item', 'x', paxBody.length));
      out.add(paxBody);
      out.add(_padTo512(paxBody.length));
    }

    final headerName =
        (entry.useGnuLong || entry.usePax) ? 'short' : entry.name;
    out.add(_tarHeader(headerName, entry.typeFlag, entry.data.length));
    if (entry.data.isNotEmpty) {
      out.add(entry.data);
      out.add(_padTo512(entry.data.length));
    }
  }
  out.add(Uint8List(1024));
  return gzip.encode(out.takeBytes());
}

Uint8List _encodePaxRecord(String key, String value) {
  final suffix = ' $key=$value\n';
  final suffixBytes = utf8.encode(suffix);
  var totalLen = suffixBytes.length + 1;
  while (true) {
    final lenDigits = totalLen.toString().length;
    if (lenDigits + suffixBytes.length == totalLen) break;
    totalLen = lenDigits + suffixBytes.length;
  }
  return Uint8List.fromList([...ascii.encode('$totalLen'), ...suffixBytes]);
}

Uint8List _tarHeader(String name, String typeFlag, int size) {
  final block = Uint8List(512);
  final nameBytes = utf8.encode(name);
  block.setRange(0, nameBytes.length.clamp(0, 100), nameBytes);
  _writeOctal(block, 100, 8, typeFlag == '5' ? 0755 : 0644);
  _writeOctal(block, 108, 8, 0);
  _writeOctal(block, 116, 8, 0);
  _writeOctal(block, 124, 12, size);
  _writeOctal(block, 136, 12, 0);
  for (var i = 148; i < 156; i++) {
    block[i] = 0x20;
  }
  block[156] = typeFlag.codeUnitAt(0);
  block.setRange(257, 263, ascii.encode('ustar\u0000'));
  block.setRange(263, 265, ascii.encode('00'));
  var sum = 0;
  for (final b in block) {
    sum += b;
  }
  final chk = sum.toRadixString(8).padLeft(6, '0');
  block.setRange(148, 154, ascii.encode(chk));
  block[154] = 0;
  block[155] = 0x20;
  return block;
}

void _writeOctal(Uint8List block, int start, int length, int value) {
  final text = value.toRadixString(8).padLeft(length - 1, '0');
  block.setRange(start, start + length - 1, ascii.encode(text));
  block[start + length - 1] = 0;
}

Uint8List _padTo512(int length) {
  final rem = (512 - (length % 512)) % 512;
  return Uint8List(rem);
}
