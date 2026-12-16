import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'file_selection.dart';
import 'sftp_service.dart';

/// Raised when a streamed archive contains unsafe paths (traversal) or links.
class PackedTarSecurityException implements Exception {
  PackedTarSecurityException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Abstracted remote process handle for tar+gzip streaming (testable without SSH).
abstract class PackedDownloadProcess {
  Stream<Uint8List> get stdout;
  Stream<Uint8List> get stderr;
  Future<int?> get exitCode;
  void kill();
  void close();
}

typedef PackedCommandRunner = Future<PackedDownloadProcess> Function(
  String command,
);

typedef PackedProbeRunner = Future<bool> Function();

class _SshPackedDownloadProcess implements PackedDownloadProcess {
  _SshPackedDownloadProcess(this._session);

  final SSHSession _session;

  @override
  Stream<Uint8List> get stdout => _session.stdout;

  @override
  Stream<Uint8List> get stderr => _session.stderr;

  @override
  Future<int?> get exitCode async {
    await _session.done;
    return _session.exitCode;
  }

  @override
  void kill() {
    try {
      _session.kill(SSHSignal.TERM);
    } catch (_) {/* Best effort. */}
  }

  @override
  void close() {
    try {
      _session.close();
    } catch (_) {/* Best effort. */}
  }
}

final Map<String, bool> _tarGzipProbeCache = <String, bool>{};

/// Returns whether packed tar+gzip streaming should be attempted for [selection].
bool shouldUsePackedDownload(
  FileSelection selection,
  FileTransferService target, {
  required bool enabled,
}) {
  if (!enabled) return false;
  if (selection.source is! SftpService) return false;
  if (!target.isLocal) return false;
  if (selection.entries.isEmpty) return false;
  return selection.entries.length > 1 ||
      selection.entries.any((entry) => entry.isDirectory);
}

/// Builds a strictly quoted POSIX command that streams `tar | gzip` to stdout
/// without creating any temporary files on the remote host.
String buildPackedDownloadCommand(String baseDir, List<String> names) {
  if (names.isEmpty) {
    throw ArgumentError.value(names, 'names', 'must not be empty');
  }
  for (final name in names) {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\') ||
        name.contains('\u0000')) {
      throw PackedTarSecurityException('非法文件名：$name');
    }
  }
  final quotedBase = quoteSftpTerminalPath(baseDir);
  final quotedNames = names.map(quoteSftpTerminalPath).join(' ');
  return 'tar -cf - -C $quotedBase -- $quotedNames | gzip -1';
}

/// Validates and splits a tar member path into safe relative path segments.
///
/// Rejects absolute paths, Windows drive letters, NUL bytes, backslashes, and
/// any `..` traversal segment.
List<String> sanitizeTarMemberPath(String rawPath) {
  if (rawPath.contains('\u0000') || rawPath.contains('\\')) {
    throw PackedTarSecurityException('压缩流包含非法路径字符：$rawPath');
  }
  if (rawPath.startsWith('/') || RegExp(r'^[a-zA-Z]:').hasMatch(rawPath)) {
    throw PackedTarSecurityException('压缩流包含绝对路径：$rawPath');
  }
  final segments = <String>[];
  for (final part in rawPath.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      throw PackedTarSecurityException('检测到路径穿越风险：$rawPath');
    }
    segments.add(part);
  }
  return segments;
}

/// Probes whether the remote host has both `tar` and `gzip` available.
Future<bool> probeRemoteTarGzip(
  SftpService source, {
  TransferCancellationToken? cancellationToken,
}) async {
  cancellationToken?.throwIfCancelled();
  final cached = _tarGzipProbeCache[source.session.id];
  if (cached != null) return cached;
  final ssh = source.session.sshClient;
  if (ssh == null) return false;
  SSHSession? proc;
  try {
    proc = await ssh.execute(
      'command -v tar >/dev/null 2>&1 && command -v gzip >/dev/null 2>&1',
    );
    await proc.stdin.close();
    await Future.wait([
      proc.stdout.drain<void>(),
      proc.stderr.drain<void>(),
      proc.done,
    ]).timeout(const Duration(seconds: 10));
    final ok = proc.exitCode == 0;
    _tarGzipProbeCache[source.session.id] = ok;
    return ok;
  } catch (_) {
    return false;
  } finally {
    try {
      proc?.close();
    } catch (_) {/* Best effort. */}
  }
}

/// Attempts a packed `tar | gzip` streaming download of [selection] into [directory].
///
/// Returns `true` if packed transfer succeeded, `false` if remote tools are
/// unsupported or failed and the caller should gracefully fall back to per-file
/// SFTP. Security violations (`PackedTarSecurityException`) and explicit user
/// cancellations (`TransferCancelledException`) are always rethrown cleanly after
/// cleaning up any partial local artifacts.
Future<bool> tryPackedSftpDownload(
  FileSelection selection,
  FileTransferService target,
  String directory, {
  TransferCancellationToken? cancellationToken,
  TransferProgressCallback? onProgress,
  void Function(String)? onStatus,
  void Function(RemoteEntry)? onCompleted,
  PackedCommandRunner? commandRunner,
  PackedProbeRunner? probeRunner,
}) async {
  cancellationToken?.throwIfCancelled();
  final source = selection.source;
  PackedProbeRunner? effectiveProbe = probeRunner;
  PackedCommandRunner? effectiveRunner = commandRunner;

  if (effectiveProbe == null) {
    if (source is! SftpService) return false;
    effectiveProbe =
        () => probeRemoteTarGzip(source, cancellationToken: cancellationToken);
  }

  onStatus?.call('正在检测远端打包流式传输支持…');
  final supported = await effectiveProbe();
  cancellationToken?.throwIfCancelled();
  if (!supported) {
    onStatus?.call('远端不支持打包流式传输，回退逐文件下载…');
    return false;
  }

  if (effectiveRunner == null) {
    if (source is! SftpService) return false;
    final ssh = source.session.sshClient;
    if (ssh == null) return false;
    effectiveRunner = (command) async =>
        _SshPackedDownloadProcess(await ssh.execute(command));
  }

  // Group entries by their parent directory so `-C <parent>` emits clean names.
  final grouped = <String, List<RemoteEntry>>{};
  for (final entry in selection.entries) {
    final parent = source.parentPath(entry.path);
    grouped.putIfAbsent(parent, () => <RemoteEntry>[]).add(entry);
  }

  final createdEntries = <RemoteEntry>[];
  var baseBytes = 0;

  try {
    for (final group in grouped.entries) {
      cancellationToken?.throwIfCancelled();
      final baseDir = group.key;
      final groupEntries = group.value;
      final names = groupEntries.map((e) => e.name).toList(growable: false);
      final command = buildPackedDownloadCommand(baseDir, names);

      onStatus?.call('正在打包流式传输并解压…');
      final process = await effectiveRunner(command);
      var processDone = false;
      final stderrBuffer = StringBuffer();
      final stderrSub = const Utf8Decoder(allowMalformed: true)
          .bind(process.stderr)
          .listen((text) {
        final left = 2048 - stderrBuffer.length;
        if (left > 0) {
          stderrBuffer.write(
            text.length <= left ? text : text.substring(0, left),
          );
        }
      });

      final cancelWatcher = Timer.periodic(
        const Duration(milliseconds: 150),
        (_) {
          if ((cancellationToken?.isCancelled ?? false) && !processDone) {
            process.kill();
            process.close();
          }
        },
      );

      var compressedGroupBytes = 0;
      final trackedStdout = process.stdout.map((chunk) {
        cancellationToken?.throwIfCancelled();
        compressedGroupBytes += chunk.length;
        onProgress?.call(baseBytes + compressedGroupBytes);
        return chunk;
      });

      try {
        await unpackTarGzipStream(
          trackedStdout,
          target,
          directory,
          cancellationToken: cancellationToken,
          createdEntriesOut: createdEntries,
        );
        await stderrSub.asFuture<void>().catchError((_) {});
        final code = await process.exitCode;
        cancellationToken?.throwIfCancelled();
        if (code != null && code != 0) {
          final errText = stderrBuffer.toString().trim();
          throw StateError(
            errText.isEmpty ? 'tar exited with status $code' : errText,
          );
        }
        baseBytes += compressedGroupBytes;
        for (final entry in groupEntries) {
          onCompleted?.call(entry);
        }
      } finally {
        processDone = true;
        cancelWatcher.cancel();
        await stderrSub.cancel();
        process.kill();
        process.close();
      }
    }
    return true;
  } on TransferCancelledException {
    await _cleanupCreatedEntries(target, createdEntries);
    rethrow;
  } on PackedTarSecurityException {
    await _cleanupCreatedEntries(target, createdEntries);
    rethrow;
  } catch (_) {
    await _cleanupCreatedEntries(target, createdEntries);
    onStatus?.call('打包传输失败，已回退至逐文件下载');
    return false;
  }
}

/// Streams a compressed `.tar.gz` byte stream into [target] under [targetDirectory].
Future<void> unpackTarGzipStream(
  Stream<Uint8List> gzipStream,
  FileTransferService target,
  String targetDirectory, {
  TransferCancellationToken? cancellationToken,
  List<RemoteEntry>? createdEntriesOut,
}) async {
  final decompressed = gzip.decoder.bind(
    cancelOnDemand(gzipStream, cancellationToken),
  );
  final reader = _ChunkReader(decompressed);
  final ensuredDirs = <String>{};
  final createdEntries = createdEntriesOut ?? <RemoteEntry>[];

  Future<void> ensureDirChain(List<String> dirSegments) async {
    var current = targetDirectory;
    for (final segment in dirSegments) {
      cancellationToken?.throwIfCancelled();
      current = target.joinPath(current, segment);
      if (ensuredDirs.add(current)) {
        await target.ensureDirectory(current);
        createdEntries.add(
          RemoteEntry(
            name: segment,
            path: current,
            isDirectory: true,
            size: 0,
          ),
        );
      }
    }
  }

  String? pendingLongName;
  String? pendingPaxPath;
  int? pendingPaxSize;

  try {
    while (true) {
      cancellationToken?.throwIfCancelled();
      final headerBlock = await reader.readExact(512);
      if (headerBlock == null) break;
      final header = _TarHeader.tryParse(headerBlock);
      if (header == null) {
        // Zero EOF block.
        break;
      }

      if (header.typeFlag == 'L') {
        final rawBytes = await reader.readExact(header.size);
        if (rawBytes == null || rawBytes.length < header.size) {
          throw const FormatException('Unexpected EOF in GNU long name');
        }
        await reader.skip((512 - (header.size % 512)) % 512);
        pendingLongName = _decodeNullTerminated(rawBytes);
        continue;
      }

      if (header.typeFlag == 'K') {
        if (header.size > 0) {
          await reader.skip(header.size);
          await reader.skip((512 - (header.size % 512)) % 512);
        }
        continue;
      }

      if (header.typeFlag == 'x' || header.typeFlag == 'g') {
        final rawBytes = await reader.readExact(header.size);
        if (rawBytes == null || rawBytes.length < header.size) {
          throw const FormatException('Unexpected EOF in PAX header');
        }
        await reader.skip((512 - (header.size % 512)) % 512);
        if (header.typeFlag == 'x') {
          final pax = _parsePaxRecords(rawBytes);
          pendingPaxPath = pax['path'] ?? pendingPaxPath;
          final sizeStr = pax['size'];
          if (sizeStr != null) {
            pendingPaxSize = int.tryParse(sizeStr) ?? pendingPaxSize;
          }
        }
        continue;
      }

      final rawPath = pendingPaxPath ?? pendingLongName ?? header.fullName;
      final entrySize = pendingPaxSize ?? header.size;
      pendingPaxPath = null;
      pendingPaxSize = null;
      pendingLongName = null;

      final segments = sanitizeTarMemberPath(rawPath);

      if (header.typeFlag == '1' ||
          header.typeFlag == '2' ||
          header.typeFlag == '3' ||
          header.typeFlag == '4' ||
          header.typeFlag == '6') {
        throw PackedTarSecurityException('检测到不允许的链接或特殊文件：$rawPath');
      }

      if (header.typeFlag == '5') {
        if (segments.isNotEmpty) {
          await ensureDirChain(segments);
        }
        if (entrySize > 0) {
          await reader.skip(entrySize);
          await reader.skip((512 - (entrySize % 512)) % 512);
        }
        continue;
      }

      if (header.typeFlag == '0') {
        if (segments.isEmpty) {
          throw PackedTarSecurityException('压缩流文件条目缺少有效文件名：$rawPath');
        }
        if (segments.length > 1) {
          await ensureDirChain(segments.sublist(0, segments.length - 1));
        }
        var destPath = targetDirectory;
        for (final segment in segments) {
          destPath = target.joinPath(destPath, segment);
        }
        final entryRecord = RemoteEntry(
          name: segments.last,
          path: destPath,
          isDirectory: false,
          size: entrySize,
        );
        createdEntries.add(entryRecord);
        await target.writeStream(
          destPath,
          cancelOnDemand(reader.readStream(entrySize), cancellationToken),
        );
        await reader.skip((512 - (entrySize % 512)) % 512);
        continue;
      }

      // Skip unknown metadata types cleanly if their payload size is valid.
      if (entrySize > 0) {
        await reader.skip(entrySize);
        await reader.skip((512 - (entrySize % 512)) % 512);
      }
    }
  } finally {
    await reader.close();
  }
}

Future<void> _cleanupCreatedEntries(
  FileTransferService target,
  List<RemoteEntry> createdEntries,
) async {
  // Delete files before directories (reverse creation order).
  for (var i = createdEntries.length - 1; i >= 0; i--) {
    try {
      await target.delete(createdEntries[i]);
    } catch (_) {/* Best effort cleanup. */}
  }
}

class _TarHeader {
  const _TarHeader({
    required this.fullName,
    required this.size,
    required this.typeFlag,
  });

  final String fullName;
  final int size;
  final String typeFlag;

  static _TarHeader? tryParse(Uint8List block) {
    if (block.length != 512) {
      throw const FormatException('Invalid tar block length');
    }
    var allZero = true;
    for (final b in block) {
      if (b != 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) return null;

    final expectedChecksum = _parseOctal(block, 148, 8);
    var unsignedSum = 0;
    for (var i = 0; i < 512; i++) {
      unsignedSum += (i >= 148 && i < 156) ? 0x20 : block[i];
    }
    if (unsignedSum != expectedChecksum) {
      throw FormatException(
        'Invalid tar header checksum ($unsignedSum != $expectedChecksum)',
      );
    }

    final name = _decodeNullTerminated(block.sublist(0, 100));
    final magic = ascii.decode(block.sublist(257, 263), allowInvalid: true);
    final prefix = magic.startsWith('ustar')
        ? _decodeNullTerminated(block.sublist(345, 500))
        : '';
    final fullName = prefix.isEmpty ? name : '$prefix/$name';
    final size = _parseSize(block, 124, 12);
    final rawType = block[156];
    final typeFlag = rawType == 0 ? '0' : String.fromCharCode(rawType);
    return _TarHeader(fullName: fullName, size: size, typeFlag: typeFlag);
  }

  static int _parseOctal(Uint8List block, int start, int length) {
    final slice = ascii
        .decode(block.sublist(start, start + length), allowInvalid: true)
        .replaceAll('\u0000', '')
        .trim();
    if (slice.isEmpty) return 0;
    return int.parse(slice, radix: 8);
  }

  static int _parseSize(Uint8List block, int start, int length) {
    // GNU base-256 extension for sizes >= 8 GiB.
    if ((block[start] & 0x80) != 0) {
      var value = block[start] & 0x7f;
      for (var i = 1; i < length; i++) {
        value = (value << 8) | block[start + i];
      }
      return value;
    }
    return _parseOctal(block, start, length);
  }
}

String _decodeNullTerminated(List<int> bytes) {
  final end = bytes.indexOf(0);
  final slice = end >= 0 ? bytes.sublist(0, end) : bytes;
  return utf8.decode(slice, allowMalformed: true);
}

Map<String, String> _parsePaxRecords(Uint8List data) {
  final result = <String, String>{};
  var offset = 0;
  while (offset < data.length) {
    final space = data.indexOf(0x20, offset);
    if (space <= offset) break;
    final lengthText = ascii.decode(
      data.sublist(offset, space),
      allowInvalid: true,
    );
    final recordLength = int.tryParse(lengthText);
    if (recordLength == null || recordLength <= 0) break;
    final recordEnd = (offset + recordLength).clamp(0, data.length);
    if (space + 1 < recordEnd) {
      var line = utf8.decode(
        data.sublist(space + 1, recordEnd),
        allowMalformed: true,
      );
      if (line.endsWith('\n')) {
        line = line.substring(0, line.length - 1);
      }
      final eq = line.indexOf('=');
      if (eq > 0) {
        result[line.substring(0, eq)] = line.substring(eq + 1);
      }
    }
    offset += recordLength;
  }
  return result;
}

class _ChunkReader {
  _ChunkReader(Stream<List<int>> source)
      : _iterator = StreamIterator<List<int>>(source);

  final StreamIterator<List<int>> _iterator;
  Uint8List _current = Uint8List(0);
  int _offset = 0;
  bool _eof = false;

  Future<bool> _ensureChunk() async {
    while (_offset >= _current.length) {
      if (_eof) return false;
      final moved = await _iterator.moveNext();
      if (!moved) {
        _eof = true;
        return false;
      }
      final next = _iterator.current;
      _current = next is Uint8List ? next : Uint8List.fromList(next);
      _offset = 0;
    }
    return true;
  }

  Future<Uint8List?> readExact(int length) async {
    if (length == 0) return Uint8List(0);
    if (!await _ensureChunk()) return null;

    final available = _current.length - _offset;
    if (available >= length) {
      final view = Uint8List.sublistView(_current, _offset, _offset + length);
      _offset += length;
      return view;
    }

    final builder = BytesBuilder(copy: false);
    var remaining = length;
    while (remaining > 0) {
      if (!await _ensureChunk()) {
        throw const FormatException('Unexpected EOF while reading tar block');
      }
      final take = (_current.length - _offset).clamp(0, remaining);
      builder.add(Uint8List.sublistView(_current, _offset, _offset + take));
      _offset += take;
      remaining -= take;
    }
    return builder.takeBytes();
  }

  Stream<Uint8List> readStream(int length) async* {
    var remaining = length;
    while (remaining > 0) {
      if (!await _ensureChunk()) {
        throw const FormatException('Unexpected EOF while streaming tar file');
      }
      final take = (_current.length - _offset).clamp(0, remaining);
      yield Uint8List.sublistView(_current, _offset, _offset + take);
      _offset += take;
      remaining -= take;
    }
  }

  Future<void> skip(int length) async {
    var remaining = length;
    while (remaining > 0) {
      if (!await _ensureChunk()) {
        throw const FormatException(
            'Unexpected EOF while skipping tar padding');
      }
      final take = (_current.length - _offset).clamp(0, remaining);
      _offset += take;
      remaining -= take;
    }
  }

  Future<void> close() => _iterator.cancel();
}
