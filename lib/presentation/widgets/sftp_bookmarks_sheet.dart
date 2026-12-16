import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/sftp_bookmark_controller.dart';
import '../../domain/models/sftp_bookmark.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';

/// Prompts for a bookmark alias and saves [path] for [hostId].
Future<SftpBookmark?> showAddSftpBookmarkDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String hostId,
  required String path,
  String? displayPath,
  SftpBookmark? existing,
}) async {
  final result = await showAppleDialog<({String? name, bool remove})>(
    context: context,
    builder: (_) => _SftpBookmarkDialog(
      initialName:
          existing?.name ?? SftpBookmarkController.defaultBookmarkName(path),
      displayPath: displayPath ?? path,
      isEdit: existing != null,
    ),
  );
  if (result == null) return null;
  if (result.remove && existing != null) {
    await ref
        .read(sftpBookmarkControllerProvider.notifier)
        .removeBookmark(hostId, existing.id);
    return null;
  }
  final name = result.name;
  if (name == null) return null;
  if (existing != null) {
    await ref
        .read(sftpBookmarkControllerProvider.notifier)
        .renameBookmark(hostId, existing.id, name);
    return existing.copyWith(name: name.trim());
  }
  return await ref
      .read(sftpBookmarkControllerProvider.notifier)
      .addBookmark(hostId, path, name: name);
}

class _SftpBookmarkDialog extends StatefulWidget {
  const _SftpBookmarkDialog({
    required this.initialName,
    required this.displayPath,
    required this.isEdit,
  });

  final String initialName;
  final String displayPath;
  final bool isEdit;

  @override
  State<_SftpBookmarkDialog> createState() => _SftpBookmarkDialogState();
}

class _SftpBookmarkDialogState extends State<_SftpBookmarkDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppleAlertDialog(
      icon: const Icon(Icons.star_outline),
      title: LText(widget.isEdit ? '重命名书签' : '收藏当前目录'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.displayPath,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('sftp-bookmark-name-field'),
            controller: _controller,
            autofocus: true,
            decoration: LInputDecoration(labelText: '书签名称'),
            onSubmitted: (value) =>
                Navigator.pop(context, (name: value, remove: false)),
          ),
        ],
      ),
      actions: [
        if (widget.isEdit)
          TextButton(
            onPressed: () => Navigator.pop(context, (name: null, remove: true)),
            child: const LText('取消收藏'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const LText('取消'),
        ),
        FilledButton(
          key: const ValueKey('sftp-bookmark-save'),
          onPressed: () =>
              Navigator.pop(context, (name: _controller.text, remove: false)),
          child: const LText('保存'),
        ),
      ],
    );
  }
}

/// Bottom sheet showing saved directory bookmarks (with drag-reorder, rename,
/// delete) and recent paths for a single host or local mount.
class SftpBookmarksSheet extends ConsumerWidget {
  const SftpBookmarksSheet({
    super.key,
    required this.hostId,
    required this.hostLabel,
    required this.currentPath,
    required this.currentDisplayPath,
    required this.onSelectPath,
  });

  final String hostId;
  final String hostLabel;
  final String currentPath;
  final String currentDisplayPath;
  final Future<void> Function(String path, {String? bookmarkId}) onSelectPath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(sftpBookmarkControllerProvider);
    final hostData = all[hostId] ?? const HostSftpBookmarks();
    final bookmarks = hostData.bookmarks;
    final recentPaths = hostData.recentPaths;
    final notifier = ref.read(sftpBookmarkControllerProvider.notifier);
    final currentBookmark = notifier.findByPath(hostId, currentPath);
    final theme = Theme.of(context);

    return SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        builder: (context, scrollController) => Column(
          children: [
            ListTile(
              leading:
                  const CircleAvatar(child: Icon(Icons.bookmarks_outlined)),
              title: const LText('目录书签与最近路径'),
              subtitle: LText(hostLabel,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: TextButton.icon(
                key: const ValueKey('sftp-sheet-add-bookmark'),
                onPressed: () => showAddSftpBookmarkDialog(
                  context: context,
                  ref: ref,
                  hostId: hostId,
                  path: currentPath,
                  displayPath: currentDisplayPath,
                  existing: currentBookmark,
                ),
                icon: Icon(
                  currentBookmark == null ? Icons.star_border : Icons.star,
                  size: 18,
                ),
                label: LText(currentBookmark == null ? '收藏当前目录' : '编辑书签'),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                    child: LText(
                      '已收藏目录',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (bookmarks.isEmpty)
                    Card(
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: LText(
                          '暂无目录书签，点击上方“收藏当前目录”即可保存常用路径',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    )
                  else
                    Card(
                      margin: EdgeInsets.zero,
                      clipBehavior: Clip.antiAlias,
                      child: ReorderableListView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        buildDefaultDragHandles: false,
                        itemCount: bookmarks.length,
                        onReorder: (oldIndex, newIndex) => notifier
                            .reorderBookmarks(hostId, oldIndex, newIndex),
                        itemBuilder: (context, index) {
                          final item = bookmarks[index];
                          return ListTile(
                            key: ValueKey('sftp-bookmark-row-${item.id}'),
                            dense: true,
                            leading: const Icon(
                              Icons.folder_special_outlined,
                              color: Colors.amber,
                            ),
                            title: LText(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              item.path,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                              ),
                            ),
                            onTap: () {
                              Navigator.pop(context);
                              onSelectPath(item.path, bookmarkId: item.id);
                            },
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ApplePopupMenuButton<String>(
                                  key:
                                      ValueKey('sftp-bookmark-menu-${item.id}'),
                                  onSelected: (action) {
                                    if (action == 'rename') {
                                      showAddSftpBookmarkDialog(
                                        context: context,
                                        ref: ref,
                                        hostId: hostId,
                                        path: item.path,
                                        existing: item,
                                      );
                                    } else if (action == 'delete') {
                                      notifier.removeBookmark(hostId, item.id);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    AppleMenuEntry(
                                      value: 'rename',
                                      label: '重命名',
                                      icon: Icons.edit_outlined,
                                    ),
                                    AppleMenuEntry(
                                      value: 'delete',
                                      label: '删除',
                                      icon: Icons.delete_outline,
                                      destructive: true,
                                    ),
                                  ],
                                ),
                                ReorderableDragStartListener(
                                  index: index,
                                  child: const Padding(
                                    padding: EdgeInsets.all(6),
                                    child: Icon(Icons.drag_handle, size: 18),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: LText(
                          '最近访问路径',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (recentPaths.isNotEmpty)
                        TextButton(
                          onPressed: () => notifier.clearRecentPaths(hostId),
                          child: const LText('清空'),
                        ),
                    ],
                  ),
                  if (recentPaths.isEmpty)
                    Card(
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: LText(
                          '暂无最近访问记录',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    )
                  else
                    Card(
                      margin: EdgeInsets.zero,
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (var i = 0; i < recentPaths.length; i++) ...[
                            if (i > 0) const Divider(height: 1),
                            ListTile(
                              key: ValueKey('sftp-recent-row-$i'),
                              dense: true,
                              leading: const Icon(Icons.history, size: 20),
                              title: Text(
                                recentPaths[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                ),
                              ),
                              onTap: () {
                                Navigator.pop(context);
                                onSelectPath(recentPaths[i]);
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
