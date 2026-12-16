import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../application/settings_controller.dart';
import '../../domain/models/settings.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';

const _fgPalette = <int?>[
  null,
  0xFFFF5F56,
  0xFFFFBD2E,
  0xFF27C93F,
  0xFF5AC8FA,
  0xFFA78BFA,
  0xFFF472B6,
  0xFFFB923C,
  0xFFFFFFFF,
];

const _bgPalette = <int?>[
  null,
  0x44FF5F56,
  0x44FFBD2E,
  0x4427C93F,
  0x445AC8FA,
  0x44A78BFA,
  0x44F472B6,
];

class TerminalHighlightRulesPage extends ConsumerWidget {
  const TerminalHighlightRulesPage({
    super.key,
    this.opaqueBackground = false,
  });

  final bool opaqueBackground;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsControllerProvider);
    final rules = settings.terminalHighlightRules;
    final notifier = ref.read(settingsControllerProvider.notifier);

    return Scaffold(
      backgroundColor:
          opaqueBackground ? Theme.of(context).scaffoldBackgroundColor : null,
      appBar: AppBar(
        title: const LText('终端关键字高亮'),
        actions: [
          IconButton(
            key: const ValueKey('highlight-rules-reset'),
            tooltip: localized('恢复默认规则'),
            onPressed: () => _confirmReset(context, notifier),
            icon: const Icon(Icons.restore),
          ),
          IconButton(
            key: const ValueKey('highlight-rules-add'),
            tooltip: localized('新增规则'),
            onPressed: () => _editRule(context, notifier, rules, null),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          MediaQuery.paddingOf(context).bottom + 32,
        ),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: AppleSwitchListTile(
                key: const ValueKey('highlight-rules-page-toggle'),
                contentPadding: EdgeInsets.zero,
                title: const LText('启用终端关键字高亮'),
                subtitle: const LText(
                  '仅对当前可见行进行匹配与着色，保证高速日志刷屏时终端流畅滚动',
                ),
                value: settings.terminalHighlightEnabled,
                onChanged: notifier.updateTerminalHighlightEnabled,
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (rules.isEmpty)
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    const LText('暂无高亮规则'),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () =>
                          _editRule(context, notifier, rules, null),
                      icon: const Icon(Icons.add),
                      label: const LText('新增规则'),
                    ),
                  ],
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
                itemCount: rules.length,
                onReorder: (oldIndex, newIndex) {
                  final next = [...rules];
                  if (newIndex > oldIndex) newIndex--;
                  final item = next.removeAt(oldIndex);
                  next.insert(newIndex, item);
                  notifier.updateTerminalHighlightRules(next);
                },
                itemBuilder: (context, index) {
                  final rule = rules[index];
                  final modeLabel = localized(rule.isRegex ? '正则' : '关键字');
                  return ListTile(
                    key: ValueKey('highlight-rule-${rule.id}'),
                    onTap: () => _editRule(context, notifier, rules, rule),
                    leading: Container(
                      width: 44,
                      height: 30,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: rule.backgroundColorValue != null
                            ? Color(rule.backgroundColorValue!)
                            : Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Abc',
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          fontWeight:
                              rule.bold ? FontWeight.w700 : FontWeight.w500,
                          color: rule.foregroundColorValue != null
                              ? Color(rule.foregroundColorValue!)
                              : Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                    title: LText(rule.name),
                    subtitle: Text(
                      '${rule.pattern} · $modeLabel'
                      '${rule.caseSensitive ? ' · Aa' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                          ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppleSwitch(
                          value: rule.enabled,
                          onChanged: (enabled) {
                            final next = [
                              for (final item in rules)
                                item.id == rule.id
                                    ? item.copyWith(enabled: enabled)
                                    : item,
                            ];
                            notifier.updateTerminalHighlightRules(next);
                          },
                        ),
                        IconButton(
                          tooltip: localized('删除'),
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () {
                            final next = rules
                                .where((item) => item.id != rule.id)
                                .toList(growable: false);
                            notifier.updateTerminalHighlightRules(next);
                          },
                        ),
                        ReorderableDragStartListener(
                          index: index,
                          child: const Padding(
                            padding: EdgeInsets.all(6),
                            child: Icon(Icons.drag_handle, size: 20),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _confirmReset(
    BuildContext context,
    SettingsController notifier,
  ) async {
    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (context) => AppleAlertDialog(
            title: const LText('恢复默认高亮规则？'),
            content: const LText('将替换为内置的运维高亮规则（ERROR、WARN、INFO、IPv4 与时间戳）。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LText('恢复'),
              ),
            ],
          ),
        ) ??
        false;
    if (confirmed) {
      await notifier
          .updateTerminalHighlightRules(defaultTerminalHighlightRules);
    }
  }

  Future<void> _editRule(
    BuildContext context,
    SettingsController notifier,
    List<TerminalHighlightRule> existing,
    TerminalHighlightRule? rule,
  ) async {
    final edited = await showAppleDialog<TerminalHighlightRule>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _HighlightRuleEditorDialog(initial: rule),
    );
    if (edited == null) return;
    final next = rule == null
        ? [...existing, edited]
        : [
            for (final item in existing) item.id == edited.id ? edited : item,
          ];
    await notifier.updateTerminalHighlightRules(next);
  }
}

class _HighlightRuleEditorDialog extends StatefulWidget {
  const _HighlightRuleEditorDialog({this.initial});

  final TerminalHighlightRule? initial;

  @override
  State<_HighlightRuleEditorDialog> createState() =>
      _HighlightRuleEditorDialogState();
}

class _HighlightRuleEditorDialogState
    extends State<_HighlightRuleEditorDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _patternController;
  late bool _isRegex;
  late bool _caseSensitive;
  late bool _bold;
  int? _fgColor;
  int? _bgColor;
  String? _error;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _nameController = TextEditingController(text: initial?.name ?? '');
    _patternController = TextEditingController(text: initial?.pattern ?? '');
    _isRegex = initial?.isRegex ?? false;
    _caseSensitive = initial?.caseSensitive ?? false;
    _bold = initial?.bold ?? false;
    _fgColor = initial?.foregroundColorValue ?? 0xFFFF5F56;
    _bgColor = initial?.backgroundColorValue;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _patternController.dispose();
    super.dispose();
  }

  void _save() {
    final name = _nameController.text.trim();
    final pattern = _patternController.text;
    if (name.isEmpty) {
      setState(() => _error = '请输入规则名称');
      return;
    }
    if (pattern.isEmpty) {
      setState(() => _error = '请输入匹配关键字或表达式');
      return;
    }
    if (_isRegex) {
      try {
        RegExp(pattern, caseSensitive: _caseSensitive, unicode: true);
      } on FormatException catch (err) {
        setState(() => _error = '正则表达式无效：${err.message}');
        return;
      }
    }
    Navigator.pop(
      context,
      TerminalHighlightRule(
        id: widget.initial?.id ?? const Uuid().v4(),
        name: name,
        pattern: pattern,
        isRegex: _isRegex,
        caseSensitive: _caseSensitive,
        foregroundColorValue: _fgColor,
        backgroundColorValue: _bgColor,
        bold: _bold,
        enabled: widget.initial?.enabled ?? true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AppleAlertDialog(
        title: LText(widget.initial == null ? '新增高亮规则' : '编辑高亮规则'),
        maxWidth: 440,
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('highlight-rule-name'),
                controller: _nameController,
                decoration: LInputDecoration(labelText: '规则名称'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('highlight-rule-pattern'),
                controller: _patternController,
                autocorrect: false,
                decoration: LInputDecoration(
                  labelText: '匹配关键字或正则表达式',
                  hintText: '例如 ERROR 或 \\b\\d+ms\\b',
                ),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const LText('使用正则表达式'),
                value: _isRegex,
                onChanged: (value) => setState(() => _isRegex = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const LText('区分大小写'),
                value: _caseSensitive,
                onChanged: (value) => setState(() => _caseSensitive = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const LText('加粗显示'),
                value: _bold,
                onChanged: (value) => setState(() => _bold = value),
              ),
              const SizedBox(height: 6),
              const LText('文字颜色', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 6),
              _ColorSwatches(
                palette: _fgPalette,
                selected: _fgColor,
                onSelect: (value) => setState(() => _fgColor = value),
              ),
              const SizedBox(height: 10),
              const LText('背景颜色', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 6),
              _ColorSwatches(
                palette: _bgPalette,
                selected: _bgColor,
                onSelect: (value) => setState(() => _bgColor = value),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                LText(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 13,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            key: const ValueKey('highlight-rule-save'),
            onPressed: _save,
            child: const LText('保存'),
          ),
        ],
      );
}

class _ColorSwatches extends StatelessWidget {
  const _ColorSwatches({
    required this.palette,
    required this.selected,
    required this.onSelect,
  });

  final List<int?> palette;
  final int? selected;
  final ValueChanged<int?> onSelect;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final colorValue in palette)
          InkWell(
            onTap: () => onSelect(colorValue),
            customBorder: const CircleBorder(),
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color:
                    colorValue == null ? Colors.transparent : Color(colorValue),
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected == colorValue
                      ? primary
                      : Theme.of(context).colorScheme.outlineVariant,
                  width: selected == colorValue ? 2.5 : 1,
                ),
              ),
              child:
                  colorValue == null ? const Icon(Icons.block, size: 15) : null,
            ),
          ),
      ],
    );
  }
}
