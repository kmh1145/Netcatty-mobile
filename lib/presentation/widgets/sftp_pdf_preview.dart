import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../infrastructure/ssh/sftp_file_preview.dart';
import '../../infrastructure/ssh/sftp_service.dart';
import '../localization/localized_widgets.dart';

/// Opens a lightweight PDF preview dialog (or system share fallback).
Future<void> showSftpPdfPreview(
  BuildContext context, {
  required FileTransferService service,
  required RemoteEntry entry,
}) =>
    showDialog<void>(
      context: context,
      builder: (_) => Dialog.fullscreen(
        child: SftpPdfPreview(service: service, entry: entry),
      ),
    );

abstract class PdfPreviewClient {
  Future<({String docId, int pageCount})> openDocument(String path);
  Future<Uint8List> renderPage(
    String docId,
    int pageIndex, {
    int maxWidth = 1440,
  });
  Future<void> closeDocument(String docId);
}

class MethodChannelPdfPreviewClient implements PdfPreviewClient {
  const MethodChannelPdfPreviewClient();

  static const _channel = MethodChannel('app.netcatty.mobile/pdf_preview');

  @override
  Future<({String docId, int pageCount})> openDocument(String path) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'openDocument',
      {'path': path},
    );
    if (result == null) {
      throw StateError('Failed to open PDF document');
    }
    return (
      docId: result['docId'] as String,
      pageCount: (result['pageCount'] as num).toInt(),
    );
  }

  @override
  Future<Uint8List> renderPage(
    String docId,
    int pageIndex, {
    int maxWidth = 1440,
  }) async {
    final bytes = await _channel.invokeMethod<Uint8List>('renderPage', {
      'docId': docId,
      'pageIndex': pageIndex,
      'maxWidth': maxWidth,
    });
    if (bytes == null) {
      throw StateError('Failed to render PDF page $pageIndex');
    }
    return bytes;
  }

  @override
  Future<void> closeDocument(String docId) async {
    try {
      await _channel.invokeMethod<void>('closeDocument', {'docId': docId});
    } catch (_) {/* Best effort native release. */}
  }
}

class SftpPdfPreview extends StatefulWidget {
  const SftpPdfPreview({
    super.key,
    required this.service,
    required this.entry,
    this.client = const MethodChannelPdfPreviewClient(),
  });

  final FileTransferService service;
  final RemoteEntry entry;
  final PdfPreviewClient client;

  @override
  State<SftpPdfPreview> createState() => _SftpPdfPreviewState();
}

class _SftpPdfPreviewState extends State<SftpPdfPreview> {
  final TransferCancellationToken _cancellationToken =
      TransferCancellationToken();

  File? _file;
  bool _isTemporaryFile = false;
  String? _docId;
  int _pageCount = 0;
  int _currentPage = 0;
  Uint8List? _pageBytes;
  int _loadedBytes = 0;
  bool _loading = true;
  bool _renderingPage = false;
  bool _unsupportedFallback = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cancellationToken.cancel();
    final docId = _docId;
    if (docId != null) {
      widget.client.closeDocument(docId);
    }
    final cached = _file;
    if (cached != null && _isTemporaryFile) {
      try {
        if (cached.existsSync()) cached.deleteSync();
      } catch (_) {/* Best effort cleanup. */}
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _unsupportedFallback = false;
      _loadedBytes = 0;
    });
    try {
      final materialized = await materializePreviewFileWithOwnership(
        widget.service,
        widget.entry,
        maxBytes: maxPdfPreviewBytes,
        cancellationToken: _cancellationToken,
        onProgress: (bytes) {
          if (mounted) setState(() => _loadedBytes = bytes);
        },
      );
      if (!mounted) {
        if (materialized.isTemporary) {
          try {
            if (materialized.file.existsSync()) materialized.file.deleteSync();
          } catch (_) {/* Best effort cleanup. */}
        }
        return;
      }
      _file = materialized.file;
      _isTemporaryFile = materialized.isTemporary;
      try {
        final opened = await widget.client.openDocument(materialized.file.path);
        if (!mounted) {
          await widget.client.closeDocument(opened.docId);
          return;
        }
        _docId = opened.docId;
        _pageCount = opened.pageCount;
        _currentPage = 0;
        if (_pageCount > 0) {
          await _renderPage(0);
        }
      } on MissingPluginException {
        if (mounted) {
          setState(() => _unsupportedFallback = true);
        }
      }
      if (mounted) setState(() => _loading = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _renderPage(int index) async {
    final docId = _docId;
    if (docId == null || index < 0 || index >= _pageCount) return;
    setState(() {
      _renderingPage = true;
      _currentPage = index;
    });
    try {
      final bytes = await widget.client.renderPage(docId, index);
      if (!mounted) return;
      setState(() {
        _pageBytes = bytes;
        _renderingPage = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _renderingPage = false;
      });
    }
  }

  Future<void> _openWithSystem() async {
    final file = _file;
    if (file == null) return;
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path)], title: widget.entry.name),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.entry.size;
    final progress = total > 0 ? (_loadedBytes / total).clamp(0.0, 1.0) : null;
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
            if (_pageCount > 0)
              Text(
                '${_currentPage + 1} / $_pageCount',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
        actions: [
          if (_file != null)
            IconButton(
              key: const ValueKey('sftp-pdf-share'),
              tooltip: localized('使用系统应用打开 / 分享'),
              onPressed: _openWithSystem,
              icon: const Icon(Icons.ios_share_outlined),
            ),
        ],
      ),
      body: _loading
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 220,
                      child: LinearProgressIndicator(value: progress),
                    ),
                    const SizedBox(height: 12),
                    const LText('正在缓存 PDF 文件…'),
                  ],
                ),
              ),
            )
          : _unsupportedFallback || _error != null || _pageCount == 0
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.picture_as_pdf_outlined, size: 52),
                        const SizedBox(height: 12),
                        LText(
                          _error != null
                              ? 'PDF 预览失败：$_error'
                              : _unsupportedFallback
                                  ? '当前平台暂不支持内嵌 PDF 预览，可通过系统应用打开查看。'
                                  : '该 PDF 文档不包含可显示页面',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        if (_file != null)
                          FilledButton.icon(
                            key: const ValueKey('sftp-pdf-system-open'),
                            onPressed: _openWithSystem,
                            icon: const Icon(Icons.open_in_new),
                            label: const LText('使用系统应用打开 / 分享'),
                          ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    if (_renderingPage)
                      const LinearProgressIndicator(minHeight: 2),
                    Expanded(
                      child: Container(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest,
                        child: Center(
                          child: _pageBytes == null
                              ? const CircularProgressIndicator()
                              : InteractiveViewer(
                                  minScale: 0.75,
                                  maxScale: 4.0,
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Image.memory(
                                      _pageBytes!,
                                      fit: BoxFit.contain,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                    if (_pageCount > 1)
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              IconButton(
                                tooltip: localized('上一页'),
                                onPressed: _currentPage > 0
                                    ? () => _renderPage(_currentPage - 1)
                                    : null,
                                icon: const Icon(Icons.chevron_left),
                              ),
                              Text('${_currentPage + 1} / $_pageCount'),
                              IconButton(
                                tooltip: localized('下一页'),
                                onPressed: _currentPage + 1 < _pageCount
                                    ? () => _renderPage(_currentPage + 1)
                                    : null,
                                icon: const Icon(Icons.chevron_right),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
