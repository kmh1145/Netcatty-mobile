import 'package:flutter/material.dart';

import '../../infrastructure/ai/ai_workspace.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';

/// Multi-thread conversation history sheet showing both local per-host threads
/// and desktop/cloud synced `aiSessions`.
Future<void> showAiHistorySheet(
  BuildContext context, {
  required String activeThreadId,
  required List<AiChatThread> localThreads,
  required List<AiChatThread> syncedThreads,
  required Future<void> Function(AiChatThread thread) onSelect,
  required Future<void> Function() onNewThread,
  Future<void> Function(AiChatThread thread, String title)? onRename,
  Future<void> Function(AiChatThread thread)? onDelete,
  Future<void> Function()? onSyncCurrentToVault,
  bool canSyncCurrent = false,
}) =>
    showAppleBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => _AiHistorySheet(
        activeThreadId: activeThreadId,
        localThreads: localThreads,
        syncedThreads: syncedThreads,
        onSelect: onSelect,
        onNewThread: onNewThread,
        onRename: onRename,
        onDelete: onDelete,
        onSyncCurrentToVault: onSyncCurrentToVault,
        canSyncCurrent: canSyncCurrent,
      ),
    );

class _AiHistorySheet extends StatefulWidget {
  const _AiHistorySheet({
    required this.activeThreadId,
    required this.localThreads,
    required this.syncedThreads,
    required this.onSelect,
    required this.onNewThread,
    this.onRename,
    this.onDelete,
    this.onSyncCurrentToVault,
    this.canSyncCurrent = false,
  });

  final String activeThreadId;
  final List<AiChatThread> localThreads;
  final List<AiChatThread> syncedThreads;
  final Future<void> Function(AiChatThread thread) onSelect;
  final Future<void> Function() onNewThread;
  final Future<void> Function(AiChatThread thread, String title)? onRename;
  final Future<void> Function(AiChatThread thread)? onDelete;
  final Future<void> Function()? onSyncCurrentToVault;
  final bool canSyncCurrent;

  @override
  State<_AiHistorySheet> createState() => _AiHistorySheetState();
}

class _AiHistorySheetState extends State<_AiHistorySheet> {
  final _search = TextEditingController();
  int _tab = 0; // 0 = local, 1 = cloud synced
  late List<AiChatThread> _local = List.of(widget.localThreads);
  late List<AiChatThread> _synced = List.of(widget.syncedThreads);

  @override
  void initState() {
    super.initState();
    _search.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<AiChatThread> get _visible {
    final source = _tab == 0 ? _local : _synced;
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return source;
    return source
        .where((t) =>
            t.title.toLowerCase().contains(q) ||
            t.messages.any((m) => m.content.toLowerCase().contains(q)))
        .toList(growable: false);
  }

  Future<void> _rename(AiChatThread thread) async {
    final controller = TextEditingController(text: thread.title);
    final nextTitle = await showAppleDialog<String>(
      context: context,
      builder: (context) => AppleAlertDialog(
        title: const LText('重命名对话'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: LInputDecoration(labelText: '对话标题'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const LText('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (nextTitle == null || nextTitle.isEmpty || !mounted) return;
    await widget.onRename?.call(thread, nextTitle);
    setState(() {
      _local = [
        for (final t in _local)
          if (t.id == thread.id) t.copyWith(title: nextTitle) else t,
      ];
      _synced = [
        for (final t in _synced)
          if (t.id == thread.id) t.copyWith(title: nextTitle) else t,
      ];
    });
  }

  Future<void> _delete(AiChatThread thread) async {
    await widget.onDelete?.call(thread);
    if (!mounted) return;
    setState(() {
      _local.removeWhere((t) => t.id == thread.id);
      _synced.removeWhere((t) => t.id == thread.id);
    });
  }

  String _formatTime(int ms) {
    if (ms <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return localized('刚刚');
    if (diff.inHours < 1) return '${diff.inMinutes}m';
    if (diff.inDays < 1) return '${diff.inHours}h';
    return '${dt.month}/${dt.day}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = _visible;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: LText(
                      '对话历史',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  if (widget.canSyncCurrent &&
                      widget.onSyncCurrentToVault != null)
                    TextButton.icon(
                      key: const ValueKey('ai-history-sync-current'),
                      onPressed: () async {
                        await widget.onSyncCurrentToVault!();
                        if (context.mounted) Navigator.pop(context);
                      },
                      icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                      label: const LText('同步当前'),
                    ),
                  IconButton(
                    tooltip: localized('新对话'),
                    onPressed: () async {
                      await widget.onNewThread();
                      if (context.mounted) Navigator.pop(context);
                    },
                    icon: const Icon(Icons.add_comment_outlined),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 0,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: LText('本机线程 (${_local.length})'),
                      ),
                    ),
                    ButtonSegment(
                      value: 1,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: LText('云端同步 (${_synced.length})'),
                      ),
                    ),
                  ],
                  selected: {_tab},
                  onSelectionChanged: (s) => setState(() => _tab = s.first),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _search,
                decoration: LInputDecoration(
                  hintText: '搜索历史对话…',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  isDense: true,
                  filled: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(28),
                      child: LText(
                        _tab == 0 ? '暂无本机历史对话' : '暂无云端同步的 AI 对话',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final thread = items[index];
                        final active = thread.id == widget.activeThreadId;
                        return ListTile(
                          leading: Icon(
                            thread.syncedToVault
                                ? Icons.cloud_done_outlined
                                : Icons.chat_bubble_outline,
                            size: 19,
                            color: active
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                          title: Text(
                            thread.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight:
                                  active ? FontWeight.w600 : FontWeight.normal,
                            ),
                          ),
                          subtitle: Text(
                            () {
                              final unit = localized('条消息');
                              final suffix = thread.updatedAt > 0
                                  ? ' · ${_formatTime(thread.updatedAt)}'
                                  : '';
                              return '${thread.messages.length} $unit$suffix';
                            }(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.onRename != null)
                                IconButton(
                                  tooltip: localized('重命名'),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _rename(thread),
                                  icon:
                                      const Icon(Icons.edit_outlined, size: 18),
                                ),
                              if (widget.onDelete != null)
                                IconButton(
                                  tooltip: localized('删除'),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _delete(thread),
                                  icon: const Icon(Icons.delete_outline,
                                      size: 18),
                                ),
                            ],
                          ),
                          onTap: () async {
                            await widget.onSelect(thread);
                            if (context.mounted) Navigator.pop(context);
                          },
                        );
                      },
                    ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
