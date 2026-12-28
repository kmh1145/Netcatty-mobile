import 'package:flutter/material.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../application/session_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../domain/services/snippet_template.dart';
import '../widgets/apple_controls.dart';
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';
import 'notes_screen.dart';

class SnippetsScreen extends ConsumerStatefulWidget {
  const SnippetsScreen({super.key});

  @override
  ConsumerState<SnippetsScreen> createState() => _SnippetsScreenState();
}

class _SnippetsScreenState extends ConsumerState<SnippetsScreen> {
  final _search = TextEditingController();
  String? _selectedPackage;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vault = ref.watch(vaultControllerProvider).data;
    final allSnippets = [...?(vault?.snippets)];
    allSnippets.sort((a, b) {
      final orderA = a.order;
      final orderB = b.order;
      if (orderA != null && orderB != null && orderA != orderB) {
        return orderA.compareTo(orderB);
      }
      if (orderA != null && orderB == null) return -1;
      if (orderA == null && orderB != null) return 1;
      return a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });

    final packageSet = <String>{
      ...?vault?.snippetPackages,
      for (final snippet in allSnippets)
        if (snippet.package != null) snippet.package!,
    };
    final packages = packageSet.toList()..sort();
    final activePackage =
        packages.contains(_selectedPackage) ? _selectedPackage : null;
    final query = _search.text.trim().toLowerCase();
    final snippets = allSnippets.where((snippet) {
      if (activePackage != null && snippet.package != activePackage) {
        return false;
      }
      if (query.isEmpty) return true;
      return snippet.label.toLowerCase().contains(query) ||
          snippet.command.toLowerCase().contains(query) ||
          (snippet.package?.toLowerCase().contains(query) ?? false) ||
          (snippet.description?.toLowerCase().contains(query) ?? false);
    }).toList(growable: false);

    return SafeArea(
      // The list scrolls under the floating glass tab bar.
      bottom: false,
      child: Scaffold(
        appBar: AppBar(
          title: const LText('命令片段'),
          actions: [
            GlassIconButton(
              key: const ValueKey('snippets-open-notes'),
              tooltip: localized('笔记'),
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(builder: (_) => const NotesScreen()),
              ),
              icon: const Icon(Icons.description_outlined),
            ),
            const SizedBox(width: 10),
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: GlassIconButton(
                onPressed: () => _edit(context, packages: packages),
                icon: const Icon(Icons.add),
              ),
            ),
          ],
        ),
        body: allSnippets.isEmpty
            ? EmptyState(
                icon: Icons.code,
                title: '还没有命令片段',
                subtitle: '保存常用命令，一次点击即可发送到当前终端。',
                action: ApplePress(
                  child: FilledButton.icon(
                    onPressed: () => _edit(context, packages: packages),
                    icon: const Icon(Icons.add),
                    label: const LText('新建片段'),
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
                        hintText: '搜索片段名称、命令或分类',
                        isDense: true,
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : IconButton(
                                onPressed: () =>
                                    setState(() => _search.clear()),
                                icon: const Icon(Icons.close),
                              ),
                      ),
                    ),
                  ),
                  if (packages.isNotEmpty)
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
                              selected: activePackage == null,
                              onSelected: (_) =>
                                  setState(() => _selectedPackage = null),
                            ),
                          ),
                          for (final pkg in packages)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(pkg),
                                selected: activePackage == pkg,
                                onSelected: (_) =>
                                    setState(() => _selectedPackage = pkg),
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
                        MediaQuery.paddingOf(context).bottom + 12,
                      ),
                      itemCount: snippets.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, index) {
                        final snippet = snippets[index];
                        final template = SnippetTemplate.parse(snippet.command);
                        return Card(
                          child: ListTile(
                            leading: Icon(
                              snippet.isScript
                                  ? Icons.javascript_outlined
                                  : Icons.code,
                            ),
                            title: Row(
                              children: [
                                Expanded(
                                  child: LText(
                                    snippet.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (snippet.isScript)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .secondaryContainer,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const LText(
                                      '脚本',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                  )
                                else if (template.parameters.isNotEmpty)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primaryContainer,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const LText(
                                      '参数',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                  ),
                              ],
                            ),
                            subtitle: LText(
                              snippet.command,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontFamily: 'monospace'),
                            ),
                            onTap: () => _runSnippet(context, snippet),
                            trailing: ApplePopupMenuButton<_SnippetAction>(
                              key: ValueKey('snippet-actions-${snippet.id}'),
                              tooltip: localized('片段操作'),
                              onSelected: (action) async {
                                switch (action) {
                                  case _SnippetAction.edit:
                                    await _edit(
                                      context,
                                      snippet: snippet,
                                      packages: packages,
                                    );
                                    break;
                                  case _SnippetAction.delete:
                                    await _delete(context, snippet);
                                    break;
                                }
                              },
                              itemBuilder: (context) => [
                                const AppleMenuEntry(
                                  value: _SnippetAction.edit,
                                  label: '编辑',
                                  icon: Icons.edit_outlined,
                                ),
                                AppleMenuEntry(
                                  key: ValueKey('delete-snippet-${snippet.id}'),
                                  value: _SnippetAction.delete,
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
      ),
    );
  }

  Future<void> _runSnippet(BuildContext context, CommandSnippet snippet) async {
    if (snippet.isScript) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: LText('桌面端脚本需在桌面运行时执行，移动端暂不支持直接发送到终端'),
        ),
      );
      return;
    }
    final active = ref.read(sessionControllerProvider).active;
    if (active == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: LText('请先建立终端会话')),
      );
      return;
    }
    if (!snippet.matchesSessionHost(active.host)) {
      final proceed = await showAppleDialog<bool>(
            context: context,
            builder: (context) => AppleAlertDialog(
              title: const LText('确认发送到当前主机？'),
              content: LText(
                '该片段未绑定到当前主机（${active.host.label}），仍要继续发送吗？',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const LText('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const LText('继续发送'),
                ),
              ],
            ),
          ) ??
          false;
      if (!proceed || !context.mounted) return;
    }

    final template = SnippetTemplate.parse(snippet.command);
    var commandToSend = snippet.command;
    if (template.parameters.isNotEmpty) {
      final rendered = await showAppleBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _SnippetParametersSheet(
          snippet: snippet,
          template: template,
        ),
      );
      if (rendered == null || !context.mounted) return;
      commandToSend = rendered;
    }

    ref
        .read(sessionControllerProvider.notifier)
        .send(commandToSend, enter: snippet.autoRun);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: LText('已发送到 ${active.host.label}'),
      ),
    );
  }

  Future<void> _edit(
    BuildContext context, {
    CommandSnippet? snippet,
    required List<String> packages,
  }) async {
    final result = await showAppleBottomSheet<CommandSnippet>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SnippetEditorSheet(
        snippet: snippet,
        existingPackages: packages,
      ),
    );
    if (result == null) return;
    await ref.read(vaultControllerProvider.notifier).upsertSnippet(result);
  }

  Future<void> _delete(BuildContext context, CommandSnippet snippet) async {
    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (context) => AppleAlertDialog(
            icon: Icon(
              Icons.delete_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            title: const LText('删除命令片段？'),
            destructive: true,
            content: LText(
              '将删除“${snippet.label}”，此操作可通过云同步传播到其他设备。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                key: const ValueKey('confirm-delete-snippet'),
                onPressed: () => Navigator.pop(context, true),
                child: const LText('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    final controller = ref.read(vaultControllerProvider.notifier);
    await controller.deleteSnippet(snippet.id);
  }
}

class _SnippetEditorSheet extends StatefulWidget {
  const _SnippetEditorSheet({
    this.snippet,
    required this.existingPackages,
  });

  final CommandSnippet? snippet;
  final List<String> existingPackages;

  @override
  State<_SnippetEditorSheet> createState() => _SnippetEditorSheetState();
}

class _SnippetEditorSheetState extends State<_SnippetEditorSheet> {
  late final TextEditingController _label =
      TextEditingController(text: widget.snippet?.label);
  late final TextEditingController _command =
      TextEditingController(text: widget.snippet?.command);
  late final TextEditingController _package =
      TextEditingController(text: widget.snippet?.package);
  late bool _autoRun = widget.snippet?.autoRun ?? true;

  @override
  void dispose() {
    _label.dispose();
    _command.dispose();
    _package.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snippet = widget.snippet;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        20,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LText(
              snippet == null ? '新建命令片段' : '编辑命令片段',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _label,
              decoration: LInputDecoration(labelText: '名称'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _package,
              decoration: LInputDecoration(
                labelText: '分类（可选）',
                hintText: '例如 Docker / 系统排查',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _command,
              minLines: 4,
              maxLines: 10,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: LInputDecoration(
                labelText: '命令',
                helperText: '支持 {{参数名:默认值}} 占位符',
              ),
            ),
            AppleSwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const LText('发送后立即执行'),
              value: _autoRun,
              onChanged: (value) => setState(() => _autoRun = value),
            ),
            SizedBox(
              width: double.infinity,
              child: ApplePress(
                child: FilledButton(
                  onPressed: () {
                    if (_label.text.trim().isEmpty ||
                        _command.text.trim().isEmpty) {
                      return;
                    }
                    final next = <String, dynamic>{
                      ...?snippet?.data,
                      'id': snippet?.id ?? const Uuid().v4(),
                      'label': _label.text.trim(),
                      'command': _command.text,
                      'noAutoRun': !_autoRun,
                      // Preserve desktop script kind instead of clobbering it.
                      'kind': snippet?.data['kind'] ?? 'snippet',
                    };
                    final pkg = _package.text.trim();
                    if (pkg.isEmpty) {
                      next.remove('package');
                    } else {
                      next['package'] = pkg;
                    }
                    Navigator.pop(context, CommandSnippet(next));
                  },
                  child: const LText('保存'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SnippetParametersSheet extends StatefulWidget {
  const _SnippetParametersSheet({
    required this.snippet,
    required this.template,
  });

  final CommandSnippet snippet;
  final SnippetTemplate template;

  @override
  State<_SnippetParametersSheet> createState() =>
      _SnippetParametersSheetState();
}

class _SnippetParametersSheetState extends State<_SnippetParametersSheet> {
  late final Map<String, TextEditingController> _controllers = {
    for (final param in widget.template.parameters)
      param.name: TextEditingController(text: param.defaultValue ?? ''),
  };

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final values = {
      for (final entry in _controllers.entries) entry.key: entry.value.text,
    };
    final preview = widget.template.render(values);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        20,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LText(
              '填写片段参数',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              widget.snippet.label,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 14),
            for (final param in widget.template.parameters) ...[
              TextField(
                controller: _controllers[param.name],
                onChanged: (_) => setState(() {}),
                decoration: LInputDecoration(
                  labelText: param.name,
                  hintText: param.defaultValue,
                ),
              ),
              const SizedBox(height: 10),
            ],
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SelectableText(
                preview.text,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: preview.isComplete
                    ? () => Navigator.pop(context, preview.text)
                    : null,
                icon: const Icon(Icons.send),
                label: const LText('发送到终端'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _SnippetAction { edit, delete }
