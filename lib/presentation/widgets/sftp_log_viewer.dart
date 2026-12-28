import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../infrastructure/ssh/sftp_file_preview.dart';
import '../../infrastructure/ssh/sftp_service.dart';
import '../localization/localized_widgets.dart';

/// Maximum number of log lines retained in memory to keep huge log streams safe.
const int maxLogViewerLines = 5000;

/// Abstracted tail stream handle so tests can drive [SftpLogViewer] cleanly.
abstract class LogTailProcess {
  Stream<Uint8List> get stdout;
  Stream<Uint8List> get stderr;
  Future<int?> get exitCode;
  void kill();
  void close();
}

typedef LogTailStreamRunner = Future<LogTailProcess> Function(String command);

class _SshLogTailProcess implements LogTailProcess {
  _SshLogTailProcess(this._session);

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

/// Opens a streaming read-only log viewer using `tail -n` / `tail -f`.
Future<void> showSftpLogViewer(
  BuildContext context, {
  required FileTransferService service,
  required RemoteEntry entry,
  void Function(String logExcerpt)? onAskAi,
}) =>
    showDialog<void>(
      context: context,
      builder: (_) => Dialog.fullscreen(
        child: SftpLogViewer(
          service: service,
          entry: entry,
          onAskAi: onAskAi,
        ),
      ),
    );

class SftpLogViewer extends StatefulWidget {
  const SftpLogViewer({
    super.key,
    required this.service,
    required this.entry,
    this.tailRunner,
    this.onAskAi,
  });

  final FileTransferService service;
  final RemoteEntry entry;
  final LogTailStreamRunner? tailRunner;
  final void Function(String logExcerpt)? onAskAi;

  @override
  State<SftpLogViewer> createState() => _SftpLogViewerState();
}

class _SftpLogViewerState extends State<SftpLogViewer> {
  final TextEditingController _filterController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  final List<String> _lines = <String>[];
  String _partialLine = '';
  int _tailLines = 500;
  bool _follow = false;
  bool _autoScroll = true;
  bool _loading = true;
  Object? _error;

  LogTailProcess? _activeProcess;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  Timer? _flushTimer;
  Timer? _localPollTimer;
  int _localOffset = 0;
  int _streamGeneration = 0;
  final StringBuffer _stderrBuffer = StringBuffer();
  String _cachedFilterQuery = '';
  int _cachedFilterSourceCount = -1;
  List<String> _cachedFilteredLines = const [];

  @override
  void initState() {
    super.initState();
    _filterController.addListener(_onFilterChanged);
    _startStream(clearExisting: true);
  }

  @override
  void dispose() {
    _stopActiveStream();
    _filterController
      ..removeListener(_onFilterChanged)
      ..dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onFilterChanged() {
    if (mounted) setState(() {});
  }

  void _invalidateFilterCache() {
    _cachedFilterSourceCount = -1;
    _cachedFilteredLines = const [];
  }

  void _appendLines(Iterable<String> incoming) {
    final prevLen = _lines.length;
    _lines.addAll(incoming);
    if (_lines.length > maxLogViewerLines) {
      _lines.removeRange(0, _lines.length - maxLogViewerLines);
      _invalidateFilterCache();
      return;
    }
    if (_cachedFilterQuery.isNotEmpty && _cachedFilterSourceCount == prevLen) {
      for (var i = prevLen; i < _lines.length; i++) {
        final line = _lines[i];
        if (line.toLowerCase().contains(_cachedFilterQuery)) {
          _cachedFilteredLines.add(line);
        }
      }
      _cachedFilterSourceCount = _lines.length;
    }
  }

  List<String> get _filteredLines {
    final query = _filterController.text.trim().toLowerCase();
    if (query.isEmpty) {
      if (_cachedFilterQuery.isNotEmpty) {
        _cachedFilterQuery = '';
        _invalidateFilterCache();
      }
      return _lines;
    }
    if (query == _cachedFilterQuery &&
        _cachedFilterSourceCount == _lines.length) {
      return _cachedFilteredLines;
    }
    final filtered = <String>[
      for (final line in _lines)
        if (line.toLowerCase().contains(query)) line,
    ];
    _cachedFilterQuery = query;
    _cachedFilterSourceCount = _lines.length;
    _cachedFilteredLines = filtered;
    return filtered;
  }

  void _stopActiveStream() {
    _streamGeneration++;
    _flushTimer?.cancel();
    _flushTimer = null;
    _localPollTimer?.cancel();
    _localPollTimer = null;
    _stdoutSub?.cancel();
    _stdoutSub = null;
    _stderrSub?.cancel();
    _stderrSub = null;
    final proc = _activeProcess;
    _activeProcess = null;
    proc?.kill();
    proc?.close();
  }

  void _appendTextChunk(String text) {
    final combined = _partialLine + text.replaceAll('\r\n', '\n');
    final parts = combined.split('\n');
    _partialLine = parts.removeLast();
    if (parts.isNotEmpty) {
      _appendLines(parts);
    }
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flushTimer?.isActive ?? false) return;
    _flushTimer = Timer(const Duration(milliseconds: 60), () {
      if (!mounted) return;
      setState(() => _loading = false);
      if (_autoScroll) _scrollToBottom();
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  Future<void> _startStream({required bool clearExisting}) async {
    _stopActiveStream();
    final generation = _streamGeneration;
    if (clearExisting) {
      _lines.clear();
      _partialLine = '';
      _invalidateFilterCache();
    }
    _stderrBuffer.clear();
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    if (widget.tailRunner == null &&
        widget.service is LocalFileTransferService) {
      await _startLocalTail(generation);
      return;
    }

    if (widget.tailRunner == null && widget.service.isLocal) {
      await _startServiceLocalTail(generation);
      return;
    }

    LogTailStreamRunner? runner = widget.tailRunner;
    if (runner == null) {
      final service = widget.service;
      if (service is! SftpService || service.session.sshClient == null) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = StateError('当前文件来源不支持流式日志查看');
          });
        }
        return;
      }
      final ssh = service.session.sshClient!;
      runner =
          (command) async => _SshLogTailProcess(await ssh.execute(command));
    }

    final cmd = buildLogTailCommand(
      widget.entry.path,
      lines: _tailLines,
      follow: _follow,
    );
    try {
      final proc = await runner(cmd);
      if (!mounted || generation != _streamGeneration) {
        proc.kill();
        proc.close();
        return;
      }
      _activeProcess = proc;
      _stdoutSub =
          const Utf8Decoder(allowMalformed: true).bind(proc.stdout).listen(
        (chunk) {
          if (generation != _streamGeneration) return;
          _appendTextChunk(chunk);
        },
        onError: (Object err) {
          if (!mounted || generation != _streamGeneration) return;
          setState(() {
            _loading = false;
            _error = err;
          });
        },
        onDone: () async {
          if (!mounted || generation != _streamGeneration) return;
          if (_partialLine.isNotEmpty) {
            _appendLines([_partialLine]);
            _partialLine = '';
          }
          final code = await proc.exitCode;
          if (!mounted || generation != _streamGeneration) return;
          setState(() {
            _loading = false;
            if (code != null && code != 0 && _stderrBuffer.isNotEmpty) {
              _error = StateError(_stderrBuffer.toString().trim());
            }
          });
          if (_autoScroll) _scrollToBottom();
        },
      );
      _stderrSub = const Utf8Decoder(allowMalformed: true)
          .bind(proc.stderr)
          .listen((text) {
        final left = 2048 - _stderrBuffer.length;
        if (left > 0) {
          _stderrBuffer.write(
            text.length <= left ? text : text.substring(0, left),
          );
        }
      });
    } catch (error) {
      if (!mounted || generation != _streamGeneration) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  Future<void> _startLocalTail(int generation) async {
    try {
      final file = File(widget.entry.path);
      final raf = await file.open(mode: FileMode.read);
      try {
        final length = await raf.length();
        const maxInitialReadBytes = 256 * 1024;
        final start =
            length > maxInitialReadBytes ? length - maxInitialReadBytes : 0;
        await raf.setPosition(start);
        final bytes = await raf.read(length - start);
        _localOffset = length;
        final decoded = utf8.decode(bytes, allowMalformed: true);
        var lines = const LineSplitter().convert(decoded);
        if (start > 0 && lines.isNotEmpty) {
          // Drop potentially cut first partial line when seeking from middle.
          lines = lines.sublist(1);
        }
        if (lines.length > _tailLines) {
          lines = lines.sublist(lines.length - _tailLines);
        }
        if (!mounted || generation != _streamGeneration) return;
        setState(() {
          _lines
            ..clear()
            ..addAll(lines);
          _invalidateFilterCache();
          _loading = false;
        });
        if (_autoScroll) _scrollToBottom();
      } finally {
        await raf.close();
      }
      if (_follow) {
        _localPollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
          if (!mounted || generation != _streamGeneration) return;
          try {
            final raf = await file.open(mode: FileMode.read);
            try {
              final length = await raf.length();
              if (length < _localOffset) {
                // File rotated or truncated.
                _localOffset = 0;
              }
              if (length > _localOffset) {
                await raf.setPosition(_localOffset);
                final delta = await raf.read(length - _localOffset);
                _localOffset = length;
                _appendTextChunk(utf8.decode(delta, allowMalformed: true));
              }
            } finally {
              await raf.close();
            }
          } catch (_) {/* Best effort local tail poll. */}
        });
      }
    } catch (error) {
      if (!mounted || generation != _streamGeneration) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  Future<void> _startServiceLocalTail(int generation) async {
    try {
      final length =
          await widget.service.fileSize(widget.entry.path) ?? widget.entry.size;
      const maxInitialReadBytes = 256 * 1024;
      final start =
          length > maxInitialReadBytes ? length - maxInitialReadBytes : 0;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in widget.service.readStream(
        widget.entry.path,
        startOffset: start,
      )) {
        if (!mounted || generation != _streamGeneration) return;
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      _localOffset = start + bytes.length;
      final decoded = utf8.decode(bytes, allowMalformed: true);
      var lines = const LineSplitter().convert(decoded);
      if (start > 0 && lines.isNotEmpty) {
        // Drop potentially cut first partial line when seeking from middle.
        lines = lines.sublist(1);
      }
      if (lines.length > _tailLines) {
        lines = lines.sublist(lines.length - _tailLines);
      }
      if (!mounted || generation != _streamGeneration) return;
      setState(() {
        _lines
          ..clear()
          ..addAll(lines);
        _invalidateFilterCache();
        _loading = false;
      });
      if (_autoScroll) _scrollToBottom();
      if (_follow) {
        var polling = false;
        _localPollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
          if (polling || !mounted || generation != _streamGeneration) return;
          polling = true;
          try {
            final newLength = await widget.service.fileSize(widget.entry.path);
            if (!mounted || generation != _streamGeneration) return;
            if (newLength == null) return;
            if (newLength < _localOffset) {
              // File rotated or truncated.
              _localOffset = 0;
            }
            if (newLength > _localOffset) {
              final deltaBuilder = BytesBuilder(copy: false);
              await for (final chunk in widget.service.readStream(
                widget.entry.path,
                startOffset: _localOffset,
              )) {
                if (!mounted || generation != _streamGeneration) return;
                deltaBuilder.add(chunk);
              }
              final delta = deltaBuilder.takeBytes();
              _localOffset += delta.length;
              if (delta.isNotEmpty) {
                _appendTextChunk(utf8.decode(delta, allowMalformed: true));
              }
            }
          } catch (_) {
            /* Best effort local tail poll. */
          } finally {
            polling = false;
          }
        });
      }
    } catch (error) {
      if (!mounted || generation != _streamGeneration) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  void _toggleFollow() {
    setState(() => _follow = !_follow);
    if (_follow) {
      _startStream(clearExisting: true);
    } else {
      _stopActiveStream();
      setState(() => _loading = false);
    }
  }

  Future<void> _copyVisible() async {
    final visible = _filteredLines;
    if (visible.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: visible.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: LText('已复制 ${visible.length} 行日志')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filteredLines;
    final hasFilter = _filterController.text.trim().isNotEmpty;
    final scheme = Theme.of(context).colorScheme;
    final lineUnit = localized('行');
    final followLabel = localized('实时追踪中');
    final followSuffix = _follow ? ' · $followLabel' : '';
    final subtitleText = hasFilter
        ? '${visible.length} / ${_lines.length} $lineUnit'
        : '${_lines.length} $lineUnit$followSuffix';
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              subtitleText,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          PopupMenuButton<int>(
            tooltip: localized('尾部行数'),
            initialValue: _tailLines,
            onSelected: (value) {
              setState(() => _tailLines = value);
              _startStream(clearExisting: true);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 200, child: LText('最近 200 行')),
              PopupMenuItem(value: 500, child: LText('最近 500 行')),
              PopupMenuItem(value: 1000, child: LText('最近 1000 行')),
            ],
            icon: const Icon(Icons.tune),
          ),
          IconButton(
            key: const ValueKey('sftp-log-follow-toggle'),
            tooltip: _follow ? localized('暂停追踪') : localized('实时追踪'),
            onPressed: _toggleFollow,
            icon: Icon(
              _follow ? Icons.pause_circle_outline : Icons.play_circle_outline,
              color: _follow ? scheme.primary : null,
            ),
          ),
          IconButton(
            key: const ValueKey('sftp-log-autoscroll-toggle'),
            tooltip: localized('自动滚底'),
            onPressed: () {
              setState(() => _autoScroll = !_autoScroll);
              if (_autoScroll) _scrollToBottom();
            },
            icon: Icon(
              Icons.vertical_align_bottom,
              color: _autoScroll ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          if (widget.onAskAi != null)
            IconButton(
              key: const ValueKey('sftp-log-ask-ai'),
              tooltip: localized('让 Catty 分析日志'),
              onPressed: visible.isEmpty
                  ? null
                  : () {
                      final start =
                          visible.length > 120 ? visible.length - 120 : 0;
                      widget.onAskAi!(visible.sublist(start).join('\n'));
                    },
              icon: const Icon(Icons.auto_awesome_outlined),
            ),
          IconButton(
            key: const ValueKey('sftp-log-copy'),
            tooltip: localized('复制日志'),
            onPressed: visible.isEmpty ? null : _copyVisible,
            icon: const Icon(Icons.copy_all_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: TextField(
              key: const ValueKey('sftp-log-filter'),
              controller: _filterController,
              decoration: LInputDecoration(
                hintText: '过滤关键词（仅筛选当前缓冲）',
                prefixIcon: const Icon(Icons.search, size: 18),
                isDense: true,
                suffixIcon: hasFilter
                    ? IconButton(
                        onPressed: _filterController.clear,
                        icon: const Icon(Icons.clear, size: 18),
                      )
                    : null,
              ),
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Material(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: scheme.onErrorContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '$_error',
                          style: TextStyle(color: scheme.onErrorContainer),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _startStream(clearExisting: true),
                        child: const LText('重试'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: visible.isEmpty && !_loading
                ? Center(
                    child: LText(
                      hasFilter ? '没有匹配的日志行' : '暂无日志输出',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  )
                : SelectionArea(
                    child: ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                      itemCount: visible.length,
                      itemBuilder: (_, index) => Text(
                        visible[index],
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
