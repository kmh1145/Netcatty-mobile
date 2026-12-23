import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../infrastructure/ssh/sftp_file_preview.dart';
import '../../infrastructure/ssh/sftp_service.dart';
import '../localization/localized_widgets.dart';

/// Opens a fullscreen pinch-to-zoom preview for image [entry].
Future<void> showSftpImagePreview(
  BuildContext context, {
  required FileTransferService service,
  required RemoteEntry entry,
}) =>
    showDialog<void>(
      context: context,
      builder: (_) => Dialog.fullscreen(
        child: SftpImagePreview(service: service, entry: entry),
      ),
    );

class SftpImagePreview extends StatefulWidget {
  const SftpImagePreview({
    super.key,
    required this.service,
    required this.entry,
    this.imageBuilder,
  });

  final FileTransferService service;
  final RemoteEntry entry;
  final Widget Function(BuildContext context, File file)? imageBuilder;

  @override
  State<SftpImagePreview> createState() => _SftpImagePreviewState();
}

class _SftpImagePreviewState extends State<SftpImagePreview> {
  final TransformationController _transformController =
      TransformationController();
  final TransferCancellationToken _cancellationToken =
      TransferCancellationToken();

  File? _file;
  bool _isTemporaryFile = false;
  int _loadedBytes = 0;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cancellationToken.cancel();
    _transformController.dispose();
    final cached = _file;
    if (cached != null && _isTemporaryFile) {
      try {
        if (cached.existsSync()) cached.deleteSync();
      } catch (_) {/* Best effort cache cleanup. */}
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _loadedBytes = 0;
    });
    try {
      final materialized = await materializePreviewFileWithOwnership(
        widget.service,
        widget.entry,
        maxBytes: maxImagePreviewBytes,
        cancellationToken: _cancellationToken,
        onProgress: (bytes) {
          if (mounted) setState(() => _loadedBytes = bytes);
        },
      );
      if (!mounted) {
        if (materialized.isTemporary) {
          try {
            if (materialized.file.existsSync()) materialized.file.deleteSync();
          } catch (_) {/* Best effort cache cleanup. */}
        }
        return;
      }
      setState(() {
        _file = materialized.file;
        _isTemporaryFile = materialized.isTemporary;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _toggleZoom() {
    final matrix = _transformController.value;
    if (matrix.getMaxScaleOnAxis() > 1.05) {
      _transformController.value = Matrix4.identity();
    } else {
      _transformController.value = Matrix4.diagonal3Values(2.5, 2.5, 1.0);
    }
  }

  Future<void> _saveToDevice() async {
    final file = _file;
    if (file == null) return;
    try {
      final bytes = await file.readAsBytes();
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: localized('保存图片'),
        fileName: widget.entry.name,
        bytes: bytes,
      );
      if (!mounted) return;
      if (savedPath != null && savedPath.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: LText('已保存：${widget.entry.name}')),
        );
      }
    } catch (_) {
      await _share();
    }
  }

  Future<void> _share() async {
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
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black87,
        foregroundColor: Colors.white,
        title: Text(
          widget.entry.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_file != null) ...[
            IconButton(
              tooltip: localized('保存'),
              onPressed: _saveToDevice,
              icon: const Icon(Icons.download_outlined),
            ),
            IconButton(
              tooltip: localized('分享'),
              onPressed: _share,
              icon: const Icon(Icons.ios_share_outlined),
            ),
          ],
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
                    LText(
                      '正在加载图片预览…',
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
              ),
            )
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.broken_image_outlined,
                          size: 48,
                          color: Colors.white54,
                        ),
                        const SizedBox(height: 12),
                        LText(
                          '图片加载失败：$_error',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _load,
                          child: const LText('重试'),
                        ),
                      ],
                    ),
                  ),
                )
              : GestureDetector(
                  onDoubleTap: _toggleZoom,
                  child: Center(
                    child: InteractiveViewer(
                      key: const ValueKey('sftp-image-interactive-viewer'),
                      transformationController: _transformController,
                      minScale: 0.5,
                      maxScale: 5.0,
                      child: widget.imageBuilder != null
                          ? widget.imageBuilder!(context, _file!)
                          : Image.file(
                              _file!,
                              fit: BoxFit.contain,
                              errorBuilder: (_, error, __) => LText(
                                '无法解码该图片：$error',
                                style: const TextStyle(color: Colors.white70),
                              ),
                            ),
                    ),
                  ),
                ),
    );
  }
}
