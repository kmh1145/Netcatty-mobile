import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'ssh_service.dart';
import 'remote_archive.dart';
import 'server_transfer_commands.dart';

class RemoteEntry {
  const RemoteEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    this.modifiedAt,
    this.unixMode,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final DateTime? modifiedAt;
  final int? unixMode;
}

int? parseUnixPermissions(String value) {
  final normalized = value.trim();
  if (!RegExp(r'^[0-7]{3,4}$').hasMatch(normalized)) return null;
  return int.parse(normalized, radix: 8);
}

String? formatUnixPermissions(int? mode) =>
    mode == null ? null : (mode & 0xfff).toRadixString(8).padLeft(3, '0');

String quoteSftpTerminalPath(String path) =>
    "'${path.replaceAll("'", "'\\''")}'";

typedef TransferProgressCallback = void Function(int transferredBytes);

class TransferCancelledException implements Exception {
  const TransferCancelledException();

  @override
  String toString() => '传输已取消';
}

class TransferCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;

  void throwIfCancelled() {
    if (_cancelled) throw const TransferCancelledException();
  }
}

abstract class FileTransferService {
  // A mounted phone source is mutable. Do not rebind it while operations run.
  int activeOperations = 0;
  String get id;
  String get displayName;
  String get rootPath;
  bool get isLocal;
  bool get supportsUnixPermissions => false;
  bool get supportsArchiveExtraction => false;
  bool get supportsServerTransfer => false;
  Future<String> canonicalPath(String path) async => path;
  Future<void> probeServerTransfer(FileTransferService target,
          TransferCancellationToken? cancellationToken) =>
      Future.error(UnsupportedError('Server-side transfer is unavailable'));
  Future<void> copyOnServer(RemoteEntry entry, FileTransferService target,
          String destination, TransferCancellationToken? cancellationToken) =>
      Future.error(UnsupportedError('Server-side transfer is unavailable'));
  Future<void> moveOnServer(String source, String destination,
          TransferCancellationToken? cancellationToken) =>
      Future.error(UnsupportedError('Server-side transfer is unavailable'));
  Future<void> extractArchive(String archive, String destination) =>
      Future<void>.error(UnsupportedError('Remote archives only'));
  Future<void> compressEntries(List<RemoteEntry> entries, String destination) =>
      Future<void>.error(UnsupportedError('Remote archives only'));

  String displayPath(String path);
  String joinPath(String path, String name);
  String parentPath(String path);
  Future<List<RemoteEntry>> list(String path);
  Stream<Uint8List> readStream(
    String path, {
    int startOffset = 0,
    TransferProgressCallback? onProgress,
  });
  Future<void> writeStream(
    String path,
    Stream<Uint8List> stream, {
    int startOffset = 0,
    bool truncate = true,
    TransferProgressCallback? onProgress,
  });
  Future<int?> fileSize(String path);
  Future<void> mkdir(String path);
  Future<void> ensureDirectory(String path);
  Future<void> rename(String from, String to);
  Future<void> delete(RemoteEntry entry);
  Future<void> setPermissions(String path, int mode) =>
      Future<void>.error(UnsupportedError('当前文件来源不支持修改权限'));

  /// Inspects an existing destination before overwrite so remote transfers can
  /// preserve symlinks and restore owner/mode bits best-effort.
  Future<({bool isSymlink, int? mode, int? uid, int? gid})?>
      inspectExistingTarget(String path) async => null;

  /// Restores captured ownership/mode attributes best-effort after overwriting.
  Future<void> restoreTargetAttributes(
    String path, {
    int? mode,
    int? uid,
    int? gid,
  }) async {}

  Future<Uint8List> readBytes(String path) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in readStream(path)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<String> readText(String path) async =>
      utf8.decode(await readBytes(path), allowMalformed: true);

  Future<void> writeBytes(String path, Uint8List data) =>
      writeStream(path, Stream.value(data));

  Future<void> writeText(String path, String content) =>
      writeBytes(path, Uint8List.fromList(utf8.encode(content)));
}

abstract class MountableFileTransferService extends FileTransferService {
  bool get isMounted;
  String? get mountedDirectoryName;
  bool get usesAppDocuments => false;
  Future<bool> mount();
}

class SftpService extends FileTransferService {
  SftpService(this.session);

  final ActiveTerminalSession session;
  @override
  bool get supportsServerTransfer => true;

  @override
  Future<String> canonicalPath(String path) async =>
      (await _sftp).absolute(path);

  @override
  Future<void> probeServerTransfer(FileTransferService target,
      TransferCancellationToken? cancellationToken) async {
    if (target is! SftpService) throw UnsupportedError('Not an SSH target');
    if (sameTransferStorage(this, target)) {
      await _runFileCommand(
          'command -v cp >/dev/null && command -v mv >/dev/null',
          cancellationToken: cancellationToken,
          timeout: const Duration(seconds: 15));
    } else {
      // Never reinterpret the phone's private routes on a different machine.
      final host = target.session.host;
      if ((host.proxyProfileId?.isNotEmpty ?? false) ||
          host.hostChainIds.isNotEmpty ||
          (host.data['proxyConfig'] is Map &&
              (host.data['proxyConfig'] as Map).isNotEmpty)) {
        throw UnsupportedError(
            'Phone proxy/jump-host routes require phone relay');
      }
      final command =
          ServerTransferCommands.sftp(host.hostname, host.port, host.username);
      await _runFileCommand('exec $command',
          input: 'pwd\nbye\n',
          cancellationToken: cancellationToken,
          timeout: const Duration(seconds: 15));
      await target._runFileCommand('command -v mv >/dev/null',
          cancellationToken: cancellationToken,
          timeout: const Duration(seconds: 15));
    }
  }

  @override
  Future<void> copyOnServer(RemoteEntry entry, FileTransferService target,
      String destination, TransferCancellationToken? cancellationToken) async {
    if (sameTransferStorage(this, target)) {
      await _runFileCommand(
          ServerTransferCommands.copy(entry.path, destination),
          cancellationToken: cancellationToken);
    } else {
      if (target is! SftpService) throw UnsupportedError('Not an SSH target');
      final host = target.session.host;
      final command =
          ServerTransferCommands.sftp(host.hostname, host.port, host.username);
      await _runFileCommand('exec $command',
          input: ServerTransferCommands.upload(
              entry.path, destination, entry.isDirectory),
          cancellationToken: cancellationToken);
    }
  }

  @override
  Future<void> moveOnServer(String source, String destination,
          TransferCancellationToken? cancellationToken) =>
      _runFileCommand(ServerTransferCommands.move(source, destination),
          cancellationToken: cancellationToken);

  Future<void> _runFileCommand(String command,
      {String input = '',
      TransferCancellationToken? cancellationToken,
      Duration? timeout}) async {
    cancellationToken?.throwIfCancelled();
    final ssh = session.sshClient;
    if (ssh == null) throw StateError('SSH session is disconnected');
    final interrupted = Completer<void>();
    SSHSession? process;
    var finished = false;
    void interrupt(Object error) {
      if (!finished && !interrupted.isCompleted) {
        interrupted.completeError(error);
      }
    }

    final cancelTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (cancellationToken?.isCancelled ?? false) {
        interrupt(const TransferCancelledException());
      }
    });
    final deadline = timeout == null
        ? null
        : Timer(
            timeout,
            () =>
                interrupt(TimeoutException('Server transfer probe timed out')));
    final output = StringBuffer();
    Future<void> drain(Stream<Uint8List> stream) async {
      await for (final text
          in const Utf8Decoder(allowMalformed: true).bind(stream)) {
        final remaining = 4096 - output.length;
        if (remaining > 0) {
          output.write(text.substring(0, text.length.clamp(0, remaining)));
        }
      }
    }

    Future<void> execute() async {
      final opened = await ssh.execute(command);
      if (finished) {
        opened.close();
        return;
      }
      process = opened;
      Future<void> sendInput() async {
        opened.stdin.add(Uint8List.fromList(utf8.encode(input)));
        await opened.stdin.close();
      }

      await Future.wait([
        drain(opened.stdout),
        drain(opened.stderr),
        sendInput(),
        opened.done,
      ]);
      if (opened.exitCode != 0) {
        throw StateError(output.isEmpty
            ? 'Server transfer command failed'
            : output.toString().trim());
      }
    }

    try {
      await Future.any([execute(), interrupted.future]);
      cancellationToken?.throwIfCancelled();
    } finally {
      finished = true;
      cancelTimer.cancel();
      deadline?.cancel();
      try {
        process?.kill(SSHSignal.TERM);
      } catch (_) {/* Best effort. */}
      process?.close();
    }
  }

  @override
  bool get supportsArchiveExtraction => true;

  @override
  Future<void> extractArchive(String archive, String destination) async {
    final command = RemoteArchive.command(archive, destination);
    await _archiveCommand(command);
  }

  @override
  Future<void> compressEntries(List<RemoteEntry> entries, String destination) =>
      _archiveCommand(RemoteArchive.compressCommand(
          entries.map((e) => e.path).toList(), destination));

  Future<void> _archiveCommand(String command) async {
    final ssh = session.sshClient;
    if (ssh == null) throw StateError('当前会话不支持 SFTP');
    final process = await ssh.execute(command);
    final output = StringBuffer();
    Future<void> drain(Stream<Uint8List> stream) async {
      await for (final text
          in const Utf8Decoder(allowMalformed: true).bind(stream)) {
        final remaining = 8192 - output.length;
        if (remaining > 0) {
          output.write(text.substring(0, text.length.clamp(0, remaining)));
        }
      }
    }

    try {
      await process.stdin.close();
      await Future.wait([drain(process.stdout), drain(process.stderr)]);
      await process.done;
      if (process.exitCode == 127) {
        throw StateError('服务器未安装所需解压工具，请安装后重试');
      }
      if (process.exitCode != 0) {
        throw StateError(output.toString().trim().isEmpty
            ? 'Archive extraction failed'
            : output.toString().trim());
      }
    } finally {
      process.close();
    }
  }

  SftpClient? _client;
  SSHClient? _clientOwner;
  Future<SftpClient>? _openingClient;

  @override
  String get id => 'ssh:${session.id}';
  @override
  String get displayName => session.host.label;
  @override
  String get rootPath => '/';
  @override
  bool get isLocal => false;
  @override
  bool get supportsUnixPermissions => true;

  void _invalidateClient(SftpClient? client) {
    if (client == null || identical(_client, client)) {
      _client = null;
      _clientOwner = null;
    }
    if (client != null) {
      unawaited(client.close().catchError((Object _) {}));
    }
  }

  Future<SftpClient> get _sftp {
    final ssh = session.sshClient;
    if (ssh == null) {
      return Future<SftpClient>.error(StateError('当前会话不支持 SFTP'));
    }
    final existing = _client;
    if (existing != null && identical(_clientOwner, ssh)) {
      return Future<SftpClient>.value(existing);
    }
    if (existing != null && !identical(_clientOwner, ssh)) {
      _invalidateClient(existing);
    }
    final inflight = _openingClient;
    if (inflight != null && identical(_clientOwner, ssh)) {
      return inflight;
    }
    _clientOwner = ssh;
    late final Future<SftpClient> openFuture;
    openFuture = ssh.sftp().then((client) {
      if (identical(_clientOwner, ssh)) {
        _client = client;
      } else {
        unawaited(client.close().catchError((Object _) {}));
      }
      return client;
    }).whenComplete(() {
      if (identical(_openingClient, openFuture)) {
        _openingClient = null;
      }
    });
    _openingClient = openFuture;
    return openFuture;
  }

  Future<T> _runWithSftp<T>(Future<T> Function(SftpClient sftp) action) async {
    final sftp = await _sftp;
    try {
      return await action(sftp);
    } on SftpStatusError {
      rethrow;
    } on SftpAbortError {
      _invalidateClient(sftp);
      rethrow;
    } on SftpError {
      _invalidateClient(sftp);
      rethrow;
    } on StateError {
      _invalidateClient(sftp);
      rethrow;
    }
  }

  @override
  Future<({bool isSymlink, int? mode, int? uid, int? gid})?>
      inspectExistingTarget(String path) async {
    return _runWithSftp((sftp) async {
      try {
        final lstat = await sftp.stat(path, followLink: false);
        if (lstat.mode?.type == SftpFileType.symbolicLink) {
          try {
            final target = await sftp.stat(path, followLink: true);
            return (
              isSymlink: true,
              mode: target.mode == null ? null : (target.mode!.value & 0xfff),
              uid: target.userID,
              gid: target.groupID,
            );
          } on SftpStatusError {
            return (
              isSymlink: true,
              mode: null,
              uid: null,
              gid: null,
            );
          }
        }
        return (
          isSymlink: false,
          mode: lstat.mode == null ? null : (lstat.mode!.value & 0xfff),
          uid: lstat.userID,
          gid: lstat.groupID,
        );
      } on SftpStatusError {
        return null;
      }
    });
  }

  @override
  Future<void> restoreTargetAttributes(
    String path, {
    int? mode,
    int? uid,
    int? gid,
  }) async {
    if (mode == null && uid == null && gid == null) return;
    final sftp = await _sftp;
    // Apply ownership first because POSIX chown clears suid/sgid bits.
    if (uid != null || gid != null) {
      try {
        await sftp.setStat(path, SftpFileAttrs(userID: uid, groupID: gid));
      } on Object {
        // Best-effort: non-root clients cannot chown to another user.
      }
    }
    if (mode != null) {
      try {
        await sftp.setStat(
          path,
          SftpFileAttrs(mode: SftpFileMode.value(mode & 0xfff)),
        );
      } on Object {
        // Best-effort: never fail an already committed upload.
      }
    }
  }

  @override
  String displayPath(String path) => path;

  @override
  String joinPath(String path, String name) => joinRemotePath(path, name);

  @override
  String parentPath(String path) {
    final parts = path.split('/')..removeWhere((value) => value.isEmpty);
    if (parts.isNotEmpty) parts.removeLast();
    return '/${parts.join('/')}';
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final entries = await _runWithSftp((sftp) => sftp.listdir(path));
    return entries
        .where((item) =>
            item.filename != '.' &&
            item.filename != '..' &&
            !item.filename.endsWith('.netcatty-part'))
        .map((item) {
      final fullPath = joinPath(path, item.filename);
      final modified = item.attr.modifyTime;
      return RemoteEntry(
        name: item.filename,
        path: fullPath,
        isDirectory: item.attr.mode?.type == SftpFileType.directory,
        size: item.attr.size ?? 0,
        unixMode: item.attr.mode?.value,
        modifiedAt: modified == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(modified * 1000),
      );
    }).toList()
      ..sort(compareFileTransferEntries);
  }

  @override
  Stream<Uint8List> readStream(
    String path, {
    int startOffset = 0,
    TransferProgressCallback? onProgress,
  }) async* {
    final file = await (await _sftp).open(path, mode: SftpFileOpenMode.read);
    try {
      yield* Platform.isIOS
          ? file.read(
              offset: startOffset,
              onProgress: onProgress,
              maxPendingRequests: 8,
            )
          : file.read(offset: startOffset, onProgress: onProgress);
    } finally {
      await file.close();
    }
  }

  @override
  Future<void> writeStream(
    String path,
    Stream<Uint8List> stream, {
    int startOffset = 0,
    bool truncate = true,
    TransferProgressCallback? onProgress,
  }) async {
    final mode = truncate
        ? SftpFileOpenMode.create |
            SftpFileOpenMode.write |
            SftpFileOpenMode.truncate
        : SftpFileOpenMode.create | SftpFileOpenMode.write;
    final file = await (await _sftp).open(path, mode: mode);
    var writeFailed = false;
    try {
      await _writeSftpStreamWithLimitedConcurrency(
        file,
        stream,
        startOffset: startOffset,
        onProgress: onProgress,
      );
    } catch (_) {
      writeFailed = true;
      rethrow;
    } finally {
      if (writeFailed) {
        try {
          await file.close();
        } catch (_) {/* Keep the original write/cancel error. */}
      } else {
        await file.close();
      }
    }
  }

  @override
  Future<int?> fileSize(String path) async {
    try {
      return await _runWithSftp((sftp) async => (await sftp.stat(path)).size);
    } on SftpStatusError {
      return null;
    }
  }

  @override
  Future<void> mkdir(String path) => _runWithSftp((sftp) => sftp.mkdir(path));

  @override
  Future<void> ensureDirectory(String path) async {
    try {
      await mkdir(path);
    } on SftpStatusError {
      final existing = await _runWithSftp((sftp) => sftp.stat(path));
      if (existing.mode?.type != SftpFileType.directory) rethrow;
    }
  }

  @override
  Future<void> rename(String from, String to) =>
      _runWithSftp((sftp) => sftp.rename(from, to));

  @override
  Future<void> setPermissions(String path, int mode) async {
    if (mode < 0 || mode > 0xfff) {
      throw StateError('Unix 权限必须在 0000 到 7777 之间');
    }
    await _runWithSftp(
      (sftp) => sftp.setStat(
        path,
        SftpFileAttrs(mode: SftpFileMode.value(mode)),
      ),
    );
  }

  /// Retained for callers that copy within this SSH session.
  Future<int> copyEntry(RemoteEntry entry, String targetDirectory) =>
      transferEntry(this, entry, this, targetDirectory);

  @override
  Future<void> delete(RemoteEntry entry) async => entry.isDirectory
      ? _deleteDirectory(entry.path)
      : (await _sftp).remove(entry.path);

  Future<void> _deleteDirectory(String path) async {
    for (final child in await list(path)) {
      await delete(child);
    }
    await (await _sftp).rmdir(path);
  }
}

class LocalFileTransferService extends MountableFileTransferService {
  LocalFileTransferService._(
    this.rootPath, {
    this.isMounted = false,
    this.usesAppDocuments = false,
  });

  /// Creates a local transfer service anchored at an explicit directory.
  LocalFileTransferService.forDirectory(
    this.rootPath, {
    this.isMounted = true,
    this.usesAppDocuments = false,
  });

  static Future<LocalFileTransferService> create() async {
    final documents = await getApplicationDocumentsDirectory();
    if (Platform.isIOS) {
      await documents.create(recursive: true);
      return LocalFileTransferService._(
        documents.path,
        isMounted: true,
        usesAppDocuments: true,
      );
    }
    final root = Directory(
      '${documents.path}${Platform.pathSeparator}Netcatty',
    );
    await root.create(recursive: true);
    return LocalFileTransferService._(root.path);
  }

  @override
  String rootPath;
  @override
  bool isMounted;
  @override
  final bool usesAppDocuments;
  @override
  String? get mountedDirectoryName {
    if (!isMounted) return null;
    if (usesAppDocuments) return 'Netcatty';
    return Uri.file(rootPath)
        .pathSegments
        .where((value) => value.isNotEmpty)
        .last;
  }

  @override
  String get id => 'local';
  @override
  String get displayName => usesAppDocuments
      ? '文件：Netcatty'
      : isMounted
          ? '手机：${mountedDirectoryName ?? '已选目录'}'
          : '手机目录（未挂载）';
  @override
  bool get isLocal => true;

  @override
  Future<bool> mount() async {
    if (usesAppDocuments) {
      await Directory(rootPath).create(recursive: true);
      isMounted = true;
      return true;
    }
    final selected = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择要挂载到 SFTP 的手机目录',
    );
    if (selected == null || selected.isEmpty) return false;
    rootPath = selected;
    isMounted = true;
    return true;
  }

  @override
  String displayPath(String path) {
    if (!isMounted) return '尚未选择手机目录';
    if (path == rootPath) return '/';
    final relative = path.substring(rootPath.length).replaceAll('\\', '/');
    return relative.startsWith('/') ? relative : '/$relative';
  }

  @override
  String joinPath(String path, String name) =>
      '$path${Platform.pathSeparator}$name';

  @override
  String parentPath(String path) {
    if (path == rootPath) return rootPath;
    final parent = Directory(path).parent.path;
    return parent.length < rootPath.length ? rootPath : parent;
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    if (!isMounted) return const [];
    final directory = Directory(path);
    if (!await directory.exists()) throw StateError('手机目录不存在');
    final result = <RemoteEntry>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity.path.endsWith('.netcatty-part')) continue;
      final stat = await entity.stat();
      result.add(
        RemoteEntry(
          name: entity.uri.pathSegments.where((value) => value.isNotEmpty).last,
          path: entity.path,
          isDirectory: stat.type == FileSystemEntityType.directory,
          size: stat.type == FileSystemEntityType.file ? stat.size : 0,
          modifiedAt: stat.modified,
        ),
      );
    }
    return result..sort(compareFileTransferEntries);
  }

  @override
  Stream<Uint8List> readStream(
    String path, {
    int startOffset = 0,
    TransferProgressCallback? onProgress,
  }) {
    final stream = asUint8ListStream(File(path).openRead(startOffset));
    return onProgress == null
        ? stream
        : trackTransferProgress(stream, onProgress);
  }

  @override
  Future<void> writeStream(
    String path,
    Stream<Uint8List> stream, {
    int startOffset = 0,
    bool truncate = true,
    TransferProgressCallback? onProgress,
  }) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    if (!truncate && await file.exists()) {
      final length = await file.length();
      if (length != startOffset) throw StateError('续传文件长度已变化');
    }
    final sink = file.openWrite(
      mode: truncate ? FileMode.writeOnly : FileMode.writeOnlyAppend,
    );
    try {
      await sink.addStream(
        onProgress == null ? stream : trackTransferProgress(stream, onProgress),
      );
    } finally {
      await sink.close();
    }
  }

  @override
  Future<int?> fileSize(String path) async {
    final file = File(path);
    return await file.exists() ? file.length() : null;
  }

  @override
  Future<void> mkdir(String path) => Directory(path).create();

  @override
  Future<void> ensureDirectory(String path) =>
      Directory(path).create(recursive: true);

  @override
  Future<void> rename(String from, String to) async {
    final type = await FileSystemEntity.type(from, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(from).rename(to);
    } else {
      await File(from).rename(to);
    }
  }

  @override
  Future<void> delete(RemoteEntry entry) => entry.isDirectory
      ? Directory(entry.path).delete(recursive: true)
      : File(entry.path).delete();
}

Future<int> calculateTransferSize(
  FileTransferService source,
  RemoteEntry entry, {
  TransferCancellationToken? cancellationToken,
}) async {
  cancellationToken?.throwIfCancelled();
  if (!entry.isDirectory) return entry.size;
  var total = 0;
  for (final child in await source.list(entry.path)) {
    cancellationToken?.throwIfCancelled();
    total += await calculateTransferSize(
      source,
      child,
      cancellationToken: cancellationToken,
    );
  }
  return total;
}

/// Multiple tabs or duplicate profiles can point at the same endpoint.
bool sameTransferStorage(FileTransferService a, FileTransferService b) {
  if (a.id == b.id) return true;
  if (a is! SftpService || b is! SftpService) return false;
  final left = a.session.host;
  final right = b.session.host;
  return left.hostname.isNotEmpty &&
      left.hostname == right.hostname &&
      left.port == right.port &&
      left.username == right.username &&
      jsonEncode(left.data['hostChain']) ==
          jsonEncode(right.data['hostChain']) &&
      left.proxyProfileId == right.proxyProfileId &&
      jsonEncode(left.data['proxyConfig']) ==
          jsonEncode(right.data['proxyConfig']);
}

Future<int> transferEntry(
  FileTransferService source,
  RemoteEntry entry,
  FileTransferService target,
  String targetDirectory, {
  TransferProgressCallback? onProgress,
  TransferCancellationToken? cancellationToken,
  bool resume = true,
}) async {
  cancellationToken?.throwIfCancelled();
  final targetPath = target.joinPath(targetDirectory, entry.name);
  final separator = source.isLocal ? Platform.pathSeparator : '/';
  if (sameTransferStorage(source, target) &&
      (targetPath == entry.path ||
          targetPath.startsWith('${entry.path}$separator'))) {
    throw StateError('不能把文件或目录复制到自身');
  }

  var transferred = 0;

  Future<void> copy(RemoteEntry current, String directory) async {
    cancellationToken?.throwIfCancelled();
    final currentTargetPath = target.joinPath(directory, current.name);
    if (current.isDirectory) {
      await target.ensureDirectory(currentTargetPath);
      for (final child in await source.list(current.path)) {
        cancellationToken?.throwIfCancelled();
        await copy(child, currentTargetPath);
      }
      return;
    }

    final existing = await target.inspectExistingTarget(currentTargetPath);
    if (existing?.isSymlink == true) {
      var fileProgress = 0;
      await target.writeStream(
        currentTargetPath,
        cancelOnDemand(
          source.readStream(current.path, startOffset: 0),
          cancellationToken,
        ),
        startOffset: 0,
        truncate: true,
        onProgress: (value) {
          fileProgress = value;
          onProgress?.call(transferred + value);
        },
      );
      cancellationToken?.throwIfCancelled();
      await target.restoreTargetAttributes(
        currentTargetPath,
        mode: existing!.mode,
        uid: existing.uid,
        gid: existing.gid,
      );
      transferred += fileProgress;
      return;
    }

    final partialPath = target.joinPath(
      directory,
      '.${current.name}.netcatty-part',
    );
    var resumeOffset = resume ? await target.fileSize(partialPath) ?? 0 : 0;
    if (resumeOffset < 0 || resumeOffset > current.size) {
      resumeOffset = 0;
    }
    final baseline = transferred + resumeOffset;
    if (resumeOffset > 0) onProgress?.call(baseline);
    var fileProgress = 0;
    await target.writeStream(
      partialPath,
      cancelOnDemand(
        source.readStream(current.path, startOffset: resumeOffset),
        cancellationToken,
      ),
      startOffset: resumeOffset,
      truncate: resumeOffset == 0,
      onProgress: (value) {
        fileProgress = value;
        onProgress?.call(baseline + value);
      },
    );
    cancellationToken?.throwIfCancelled();
    await target.rename(partialPath, currentTargetPath);
    if (existing != null) {
      await target.restoreTargetAttributes(
        currentTargetPath,
        mode: existing.mode,
        uid: existing.uid,
        gid: existing.gid,
      );
    }
    transferred = baseline + fileProgress;
  }

  await copy(entry, targetDirectory);
  return transferred;
}

Stream<Uint8List> cancelOnDemand(
  Stream<Uint8List> source,
  TransferCancellationToken? token,
) async* {
  await for (final chunk in source) {
    token?.throwIfCancelled();
    yield chunk;
  }
  token?.throwIfCancelled();
}

Future<int> writeStreamAtomically(
  FileTransferService target,
  String finalPath,
  Stream<Uint8List> source, {
  required int totalBytes,
  TransferProgressCallback? onProgress,
  TransferCancellationToken? cancellationToken,
}) async {
  final existing = await target.inspectExistingTarget(finalPath);
  if (existing?.isSymlink == true) {
    var written = 0;
    await target.writeStream(
      finalPath,
      cancelOnDemand(source, cancellationToken),
      startOffset: 0,
      truncate: true,
      onProgress: (value) {
        written = value;
        onProgress?.call(value);
      },
    );
    cancellationToken?.throwIfCancelled();
    await target.restoreTargetAttributes(
      finalPath,
      mode: existing!.mode,
      uid: existing.uid,
      gid: existing.gid,
    );
    return written;
  }
  final partialPath = '$finalPath.netcatty-part';
  var resumeOffset = await target.fileSize(partialPath) ?? 0;
  if (resumeOffset < 0 || resumeOffset > totalBytes) resumeOffset = 0;
  if (resumeOffset > 0) onProgress?.call(resumeOffset);
  var written = 0;
  await target.writeStream(
    partialPath,
    cancelOnDemand(
      _skipBytes(source, resumeOffset),
      cancellationToken,
    ),
    startOffset: resumeOffset,
    truncate: resumeOffset == 0,
    onProgress: (value) {
      written = value;
      onProgress?.call(resumeOffset + value);
    },
  );
  cancellationToken?.throwIfCancelled();
  await target.rename(partialPath, finalPath);
  if (existing != null) {
    await target.restoreTargetAttributes(
      finalPath,
      mode: existing.mode,
      uid: existing.uid,
      gid: existing.gid,
    );
  }
  return resumeOffset + written;
}

Stream<Uint8List> _skipBytes(Stream<Uint8List> source, int count) async* {
  var remaining = count;
  await for (final chunk in source) {
    if (remaining >= chunk.length) {
      remaining -= chunk.length;
      continue;
    }
    if (remaining > 0) {
      yield Uint8List.sublistView(chunk, remaining);
      remaining = 0;
    } else {
      yield chunk;
    }
  }
  if (remaining > 0) throw StateError('源文件长度不足，无法继续传输');
}

Stream<Uint8List> asUint8ListStream(Stream<List<int>> source) => source.map(
      (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
    );

Stream<Uint8List> trackTransferProgress(
  Stream<Uint8List> source,
  TransferProgressCallback onProgress,
) async* {
  var transferred = 0;
  await for (final chunk in source) {
    yield chunk;
    transferred += chunk.length;
    onProgress(transferred);
  }
}

@visibleForTesting
Future<void> writeSftpStreamWithLimitedConcurrency(
  Future<void> Function(Uint8List chunk, int offset) writeChunk,
  Stream<Uint8List> stream, {
  int startOffset = 0,
  TransferProgressCallback? onProgress,
  int maxPendingWrites = 8,
}) async {
  const maxChunkSize = 16 * 1024;
  var offset = startOffset;
  var acknowledged = 0;
  var batch = <Future<int>>[];

  Future<void> flushBatch() async {
    if (batch.isEmpty) return;
    final currentBatch = batch;
    batch = <Future<int>>[];
    final completed = await Future.wait(currentBatch);
    acknowledged += completed.fold(0, (total, value) => total + value);
    onProgress?.call(acknowledged);
  }

  try {
    await for (final chunk in _splitByteChunks(stream, maxChunkSize)) {
      final writeOffset = offset;
      offset += chunk.length;
      final writeFuture =
          writeChunk(chunk, writeOffset).then((_) => chunk.length);
      // Mark handled immediately so an early failure does not escape as an
      // unhandled zone error before flushBatch()/catch observes it.
      unawaited(
        writeFuture.then<void>((_) {}, onError: (Object _, StackTrace __) {}),
      );
      batch.add(writeFuture);
      if (batch.length >= maxPendingWrites) await flushBatch();
    }
    await flushBatch();
  } catch (_) {
    if (batch.isNotEmpty) {
      await Future.wait(
        batch.map(
          (f) => f.then<void>((_) {}, onError: (Object _, StackTrace __) {}),
        ),
      );
    }
    rethrow;
  }
}

Future<void> _writeSftpStreamWithLimitedConcurrency(
  SftpFile file,
  Stream<Uint8List> stream, {
  int startOffset = 0,
  TransferProgressCallback? onProgress,
  int maxPendingWrites = 8,
}) =>
    writeSftpStreamWithLimitedConcurrency(
      (chunk, offset) => file.writeBytes(chunk, offset: offset),
      stream,
      startOffset: startOffset,
      onProgress: onProgress,
      maxPendingWrites: maxPendingWrites,
    );

Stream<Uint8List> _splitByteChunks(
  Stream<Uint8List> source,
  int maxChunkSize,
) async* {
  await for (final chunk in source) {
    if (chunk.length <= maxChunkSize) {
      yield chunk;
      continue;
    }
    for (var offset = 0; offset < chunk.length; offset += maxChunkSize) {
      final end = (offset + maxChunkSize).clamp(0, chunk.length);
      yield Uint8List.sublistView(chunk, offset, end);
    }
  }
}

String joinRemotePath(String path, String name) =>
    path == '/' ? '/$name' : '$path/$name';

int compareFileTransferEntries(RemoteEntry a, RemoteEntry b) {
  if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}
