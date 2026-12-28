import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../application/vault_controller.dart';
import '../../domain/models/note.dart';
import '../localization/localized_widgets.dart';
import '../widgets/apple_controls.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';

class NotesScreen extends ConsumerStatefulWidget {
  const NotesScreen({super.key});

  @override
  ConsumerState<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends ConsumerState<NotesScreen> {
  final _search = TextEditingController();
  String? _selectedGroup;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vault = ref.watch(vaultControllerProvider).data;
    final allNotes = vault == null ? <VaultNote>[] : [...vaultNotesOf(vault)];
    allNotes.sort((a, b) {
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      final orderA = a.order;
      final orderB = b.order;
      if (orderA != null && orderB != null && orderA != orderB) {
        return orderA.compareTo(orderB);
      }
      return b.updatedAt.compareTo(a.updatedAt);
    });
    final groupSet = <String>{
      if (vault != null) ...vaultNoteGroupsOf(vault),
      for (final note in allNotes)
        if (note.group != null) note.group!,
    };
    final groups = groupSet.toList()..sort();
    final activeGroup = groups.contains(_selectedGroup) ? _selectedGroup : null;
    final query = _search.text.trim().toLowerCase();
    final notes = allNotes.where((note) {
      if (activeGroup != null && note.group != activeGroup) return false;
      if (query.isEmpty) return true;
      return note.title.toLowerCase().contains(query) ||
          note.content.toLowerCase().contains(query) ||
          (note.group?.toLowerCase().contains(query) ?? false) ||
          note.tags.any((tag) => tag.toLowerCase().contains(query));
    }).toList(growable: false);

    return Scaffold(
      appBar: AppBar(
        title: const LText('笔记'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: GlassIconButton(
              key: const ValueKey('notes-add-button'),
              tooltip: localized('新建笔记'),
              onPressed: () => _openEditor(context, groups: groups),
              icon: const Icon(Icons.add),
            ),
          ),
        ],
      ),
      body: allNotes.isEmpty
          ? EmptyState(
              icon: Icons.description_outlined,
              title: '还没有笔记',
              subtitle: '记录运维手册与排障笔记，自动与桌面端加密同步。',
              action: ApplePress(
                child: FilledButton.icon(
                  onPressed: () => _openEditor(context, groups: groups),
                  icon: const Icon(Icons.add),
                  label: const LText('新建笔记'),
                ),
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: LInputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: '搜索笔记标题、正文或标签',
                      isDense: true,
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              onPressed: () => setState(() => _search.clear()),
                              icon: const Icon(Icons.close),
                            ),
                    ),
                  ),
                ),
                if (groups.isNotEmpty)
                  SizedBox(
                    height: 44,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: const LText('全部'),
                            selected: activeGroup == null,
                            onSelected: (_) =>
                                setState(() => _selectedGroup = null),
                          ),
                        ),
                        for (final group in groups)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(group),
                              selected: activeGroup == group,
                              onSelected: (_) =>
                                  setState(() => _selectedGroup = group),
                            ),
                          ),
                      ],
                    ),
                  ),
                Expanded(
                  child: ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      8,
                      12,
                      MediaQuery.paddingOf(context).bottom + 16,
                    ),
                    itemCount: notes.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, index) {
                      final note = notes[index];
                      return Card(
                        child: ListTile(
                          leading: Icon(
                            note.isPinned
                                ? Icons.push_pin
                                : Icons.description_outlined,
                            color: note.isPinned
                                ? Theme.of(context).colorScheme.primary
                                : null,
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  note.title.isEmpty
                                      ? localized('未命名笔记')
                                      : note.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (note.isConflictCopy)
                                Container(
                                  margin: const EdgeInsets.only(left: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .errorContainer,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const LText(
                                    '冲突副本',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Text(
                            note.content.trim().isEmpty
                                ? (note.group ?? '')
                                : note.content.trim().replaceAll('\n', ' '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _openEditor(
                            context,
                            note: note,
                            groups: groups,
                          ),
                          trailing: ApplePopupMenuButton<_NoteAction>(
                            tooltip: localized('笔记操作'),
                            onSelected: (action) async {
                              switch (action) {
                                case _NoteAction.pin:
                                  await ref
                                      .read(vaultControllerProvider.notifier)
                                      .togglePinNote(note.id);
                                case _NoteAction.delete:
                                  await _delete(context, note);
                              }
                            },
                            itemBuilder: (_) => [
                              AppleMenuEntry(
                                value: _NoteAction.pin,
                                label: note.isPinned ? '取消置顶' : '置顶',
                                icon: Icons.push_pin_outlined,
                              ),
                              const AppleMenuEntry(
                                value: _NoteAction.delete,
                                label: '删除',
                                icon: Icons.delete_outline,
                                destructive: true,
                                startsSection: true,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }

  Future<void> _openEditor(
    BuildContext context, {
    VaultNote? note,
    required List<String> groups,
  }) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _NoteDetailPage(
          note: note,
          existingGroups: groups,
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context, VaultNote note) async {
    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (context) => AppleAlertDialog(
            icon: Icon(
              Icons.delete_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            title: const LText('删除笔记？'),
            destructive: true,
            content: LText(
              '将删除“${note.title}”，此操作可通过云同步传播到其他设备。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                key: const ValueKey('confirm-delete-note'),
                onPressed: () => Navigator.pop(context, true),
                child: const LText('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    await ref.read(vaultControllerProvider.notifier).deleteNote(note.id);
  }
}

class _NoteDetailPage extends ConsumerStatefulWidget {
  const _NoteDetailPage({
    this.note,
    required this.existingGroups,
  });

  final VaultNote? note;
  final List<String> existingGroups;

  @override
  ConsumerState<_NoteDetailPage> createState() => _NoteDetailPageState();
}

class _NoteDetailPageState extends ConsumerState<_NoteDetailPage> {
  late final TextEditingController _title =
      TextEditingController(text: widget.note?.title ?? '');
  late final TextEditingController _group =
      TextEditingController(text: widget.note?.group ?? '');
  late final TextEditingController _tags =
      TextEditingController(text: widget.note?.tags.join(', ') ?? '');
  late final TextEditingController _content =
      TextEditingController(text: widget.note?.content ?? '');
  late bool _isPinned = widget.note?.isPinned ?? false;
  late bool _editing = widget.note == null;
  bool _dirty = false;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    _group.dispose();
    _tags.dispose();
    _content.dispose();
    super.dispose();
  }

  void _markDirty() {
    if (!_dirty) setState(() => _dirty = true);
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    return await showAppleDialog<bool>(
          context: context,
          builder: (context) => AppleAlertDialog(
            title: const LText('放弃未保存的修改？'),
            content: const LText('当前笔记有尚未保存的改动。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('继续编辑'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LText('放弃'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _save() async {
    final titleText = _title.text.trim();
    if (titleText.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: LText('请输入笔记标题')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final tags = _tags.text
          .split(RegExp(r'[,，]'))
          .map((item) => item.trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
      final base = widget.note ??
          VaultNote.create(id: const Uuid().v4(), title: titleText);
      final updated = base.copyWith(
        title: titleText,
        content: _content.text,
        group: _group.text.trim(),
        clearGroup: _group.text.trim().isEmpty,
        tags: tags,
        isPinned: _isPinned,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await ref.read(vaultControllerProvider.notifier).upsertNote(updated);
      if (!mounted) return;
      setState(() {
        _dirty = false;
        _editing = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: LText('已保存')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _title.text.trim().isEmpty
                ? localized(widget.note == null ? '新建笔记' : '笔记')
                : _title.text.trim(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            IconButton(
              tooltip: localized(_editing ? '预览' : '编辑'),
              onPressed: () => setState(() => _editing = !_editing),
              icon: Icon(
                _editing ? Icons.visibility_outlined : Icons.edit_outlined,
              ),
            ),
            if (_editing || _dirty)
              IconButton(
                key: const ValueKey('note-save-button'),
                tooltip: localized('保存'),
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.check),
              ),
          ],
        ),
        body: _editing
            ? ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  TextField(
                    controller: _title,
                    onChanged: (_) => _markDirty(),
                    decoration: LInputDecoration(labelText: '标题'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _group,
                    onChanged: (_) => _markDirty(),
                    decoration: LInputDecoration(
                      labelText: '分组（可选）',
                      hintText: widget.existingGroups.isEmpty
                          ? null
                          : widget.existingGroups.join(' / '),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _tags,
                    onChanged: (_) => _markDirty(),
                    decoration: LInputDecoration(labelText: '标签（逗号分隔，可选）'),
                  ),
                  AppleSwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const LText('置顶笔记'),
                    value: _isPinned,
                    onChanged: (value) => setState(() {
                      _isPinned = value;
                      _dirty = true;
                    }),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _content,
                    onChanged: (_) => _markDirty(),
                    minLines: 12,
                    maxLines: null,
                    style: const TextStyle(fontFamily: 'monospace'),
                    decoration: LInputDecoration(
                      labelText: '正文（支持 Markdown）',
                      alignLabelWithHint: true,
                    ),
                  ),
                ],
              )
            : SelectionArea(
                child: Markdown(
                  data:
                      _content.text.trim().isEmpty ? '*（空白笔记）*' : _content.text,
                  padding: const EdgeInsets.all(16),
                  selectable: false,
                ),
              ),
      ),
    );
  }
}

enum _NoteAction { pin, delete }
