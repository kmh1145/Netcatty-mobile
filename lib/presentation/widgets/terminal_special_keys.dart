import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../application/settings_controller.dart';
import '../../domain/models/settings.dart';
import '../../infrastructure/ssh/ssh_service.dart';
import 'apple_controls.dart';

class TerminalSpecialKeys extends ConsumerStatefulWidget {
  const TerminalSpecialKeys({
    super.key,
    required this.order,
    required this.customKeys,
    required this.onSend,
    required this.inputController,
    required this.onAi,
    required this.onPortForward,
    required this.onSystemManagement,
    required this.pictureInPicture,
    required this.onPictureInPicture,
    required this.fullscreen,
    required this.onFullscreen,
    required this.split,
    required this.onSplit,
    this.splitDirection = 'topBottom',
    this.onSelectSplitDirection,
    this.transparentBackground = false,
    this.keyboardOpen,
    this.onShowKeyboard,
  });

  final List<String> order;
  final List<TerminalCustomKey> customKeys;
  final void Function(String, {bool enter}) onSend;
  final TerminalInputController inputController;
  final VoidCallback onAi;
  final VoidCallback? onPortForward;
  final VoidCallback? onSystemManagement;
  final bool pictureInPicture;
  final VoidCallback? onPictureInPicture;
  final bool fullscreen;
  final VoidCallback onFullscreen;
  final bool split;
  final VoidCallback? onSplit;
  final String splitDirection;
  final ValueChanged<String?>? onSelectSplitDirection;
  final bool transparentBackground;

  /// Whether the active terminal currently holds keyboard focus. When given
  /// together with [onShowKeyboard], the keyboard button toggles instead of
  /// only hiding, so the keyboard stays reachable when tapping the terminal
  /// no longer opens it.
  final ValueListenable<bool>? keyboardOpen;
  final VoidCallback? onShowKeyboard;

  @override
  ConsumerState<TerminalSpecialKeys> createState() =>
      _TerminalSpecialKeysState();
}

class _TerminalSpecialKeysState extends ConsumerState<TerminalSpecialKeys> {
  Timer? _repeatDelay;
  Timer? _repeatTimer;
  int? _repeatPointer;
  bool _suppressNextTap = false;

  @override
  void dispose() {
    _stopRepeating(clearTapSuppression: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final definitions = <String, _QuickKey>{
      ..._quickKeys,
      for (final key in widget.customKeys)
        key.id: _QuickKey(key.label, key.value),
    };
    // Keys removed in the editor stay removed; an empty or unusable order
    // falls back to the defaults.
    final stored = widget.order.where(definitions.containsKey).toList();
    final normalized = stored.isEmpty ? defaultTerminalQuickKeys : stored;
    return AnimatedBuilder(
      animation: widget.inputController,
      builder: (context, _) => Material(
        key: const ValueKey('terminal-special-keys-surface'),
        color: widget.transparentBackground
            ? Colors.transparent
            : Theme.of(context).colorScheme.surface,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _quickKeyGrid(normalized, definitions),
              const SizedBox(height: 2),
              SizedBox(
                height: 36,
                child: IconButtonTheme(
                  data: IconButtonThemeData(
                    style: IconButton.styleFrom(
                      minimumSize: const Size(36, 36),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: <Widget>[
                      IconButton(
                        key: const ValueKey('terminal-action-ai'),
                        visualDensity: VisualDensity.compact,
                        tooltip: localized('Catty Agent'),
                        onPressed: widget.onAi,
                        icon: Icon(
                          Icons.auto_awesome,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('terminal-action-port-forward'),
                        visualDensity: VisualDensity.compact,
                        tooltip: localized('端口转发'),
                        onPressed: widget.onPortForward,
                        icon: const Icon(Icons.swap_horiz),
                      ),
                      IconButton(
                        key:
                            const ValueKey('terminal-action-system-management'),
                        visualDensity: VisualDensity.compact,
                        tooltip: localized('系统管理'),
                        onPressed: widget.onSystemManagement,
                        icon: const Icon(Icons.admin_panel_settings_outlined),
                      ),
                      IconButton(
                        key: const ValueKey(
                            'terminal-action-picture-in-picture'),
                        visualDensity: VisualDensity.compact,
                        tooltip: widget.pictureInPicture ? '退出画中画' : '画中画',
                        isSelected: widget.pictureInPicture,
                        onPressed: widget.onPictureInPicture,
                        icon: Icon(
                          widget.pictureInPicture
                              ? Icons.picture_in_picture_alt
                              : Icons.picture_in_picture,
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('terminal-action-fullscreen'),
                        visualDensity: VisualDensity.compact,
                        tooltip: widget.fullscreen ? '退出全屏' : '全屏',
                        isSelected: widget.fullscreen,
                        onPressed: widget.onFullscreen,
                        icon: Icon(
                          widget.fullscreen
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen,
                        ),
                      ),
                      _splitButton(context),
                      IconButton(
                        key: const ValueKey('terminal-action-edit'),
                        visualDensity: VisualDensity.compact,
                        tooltip: localized('编辑快捷键'),
                        onPressed: () => _customize(context, normalized),
                        icon: const Icon(Icons.tune, size: 20),
                      ),
                      _keyboardButton(),
                    ]
                        .map((button) => Expanded(child: button))
                        .toList(growable: false),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _splitButton(BuildContext context) {
    final canSelectDirection =
        widget.onSelectSplitDirection != null && widget.onSplit != null;
    final icon = Icon(
      widget.splitDirection == 'leftRight'
          ? Icons.vertical_split_outlined
          : Icons.splitscreen_outlined,
    );
    final button = IconButton(
      key: const ValueKey('terminal-action-split'),
      visualDensity: VisualDensity.compact,
      tooltip: canSelectDirection ? null : localized('分屏'),
      isSelected: widget.split,
      onPressed: widget.onSplit,
      icon: icon,
    );
    if (!canSelectDirection) return button;
    return Semantics(
      label: localized('分屏'),
      child: Builder(
        builder: (anchorContext) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: () => _openSplitMenu(anchorContext),
          child: button,
        ),
      ),
    );
  }

  Future<void> _openSplitMenu(BuildContext anchorContext) async {
    final onSelect = widget.onSelectSplitDirection;
    if (onSelect == null) return;
    HapticFeedback.selectionClick();
    final selected = await showApplePopupMenu<String>(
      anchorContext: anchorContext,
      placement: prism.PopupPlacement.overAnchorEnd,
      minWidth: 164,
      maxWidth: 220,
      items: [
        AppleMenuEntry<String>(
          key: const ValueKey('split-menu-top-bottom'),
          value: 'topBottom',
          label: '上下分屏',
          icon: Icons.splitscreen_outlined,
          checked: widget.split && widget.splitDirection == 'topBottom',
        ),
        AppleMenuEntry<String>(
          key: const ValueKey('split-menu-left-right'),
          value: 'leftRight',
          label: '左右分屏',
          icon: Icons.vertical_split_outlined,
          checked: widget.split && widget.splitDirection == 'leftRight',
        ),
        if (widget.split)
          const AppleMenuEntry<String>(
            key: ValueKey('split-menu-exit'),
            value: 'exit',
            label: '退出分屏',
            icon: Icons.close_fullscreen_outlined,
            startsSection: true,
          ),
      ],
    );
    if (!mounted || selected == null) return;
    onSelect(selected == 'exit' ? null : selected);
  }

  Widget _keyboardButton() {
    Widget button(bool open) => IconButton(
          key: const ValueKey('terminal-action-hide-keyboard'),
          visualDensity: VisualDensity.compact,
          tooltip: localized(open ? '收起键盘' : '弹出键盘'),
          onPressed: open || widget.onShowKeyboard == null
              ? () => FocusManager.instance.primaryFocus?.unfocus()
              : widget.onShowKeyboard,
          icon: Icon(
            open ? Icons.keyboard_hide_outlined : Icons.keyboard_outlined,
          ),
        );
    final keyboardOpen = widget.keyboardOpen;
    if (keyboardOpen == null || widget.onShowKeyboard == null) {
      return button(true);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: keyboardOpen,
      builder: (context, open, _) => button(open),
    );
  }

  Widget _quickKeyGrid(
    List<String> order,
    Map<String, _QuickKey> definitions,
  ) {
    // Thirteen or fourteen keys (e.g. the defaults plus Ctrl+C) still fit in
    // two rows instead of leaving one key alone on a third row.
    final columnCount = order.length > 12 && order.length <= 14 ? 7 : 6;
    const rowHeight = 33.0;
    final rowCount = (order.length / columnCount).ceil();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var row = 0; row < rowCount; row++) ...[
          if (row > 0) const SizedBox(height: 3),
          SizedBox(
            height: rowHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var column = 0; column < columnCount; column++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: row * columnCount + column < order.length
                          ? _keyButton(
                              definitions[order[row * columnCount + column]]!,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _keyButton(_QuickKey key) {
    final selected = key.type == _QuickKeyType.modifier &&
        widget.inputController.modifiers.contains(key.modifierId);
    return Semantics(
      button: true,
      selected: selected,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: key.repeatable
            ? (event) => _startRepeating(event.pointer, key)
            : null,
        onPointerUp:
            key.repeatable ? (event) => _endRepeating(event.pointer) : null,
        onPointerCancel:
            key.repeatable ? (event) => _endRepeating(event.pointer) : null,
        child: TextButton(
          onPressed: () => _handleTap(key),
          style: TextButton.styleFrom(
            minimumSize: Size.zero,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            // Subtle key caps, like the iOS keyboard, so each key reads as a
            // separate button.
            backgroundColor: selected
                ? Theme.of(context).colorScheme.primaryContainer
                : Theme.of(context).colorScheme.onSurface.withValues(
                      alpha: Theme.of(context).brightness == Brightness.dark
                          ? 0.09
                          : 0.055,
                    ),
            foregroundColor: selected
                ? Theme.of(context).colorScheme.onPrimaryContainer
                : Theme.of(context).colorScheme.onSurface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          child: key.icon == null
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  child: LText(
                    key.label,
                    maxLines: 1,
                    textAlign: TextAlign.center,
                  ),
                )
              : Tooltip(
                  message: key.label,
                  child: Icon(key.icon, size: 20),
                ),
        ),
      ),
    );
  }

  void _handleTap(_QuickKey key) {
    if (key.repeatable && _suppressNextTap) {
      _suppressNextTap = false;
      return;
    }
    _press(key);
  }

  void _startRepeating(int pointer, _QuickKey key) {
    if (_repeatPointer != null) return;
    _repeatPointer = pointer;
    _repeatDelay = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || _repeatPointer != pointer) return;
      _suppressNextTap = true;
      _press(key);
      _repeatTimer = Timer.periodic(
        const Duration(milliseconds: 70),
        (_) {
          if (mounted && _repeatPointer == pointer) _press(key);
        },
      );
    });
  }

  void _endRepeating(int pointer) {
    if (_repeatPointer != pointer) return;
    final suppressTap = _suppressNextTap;
    _stopRepeating(clearTapSuppression: false);
    if (suppressTap) {
      // TextButton resolves its tap after the pointer-up dispatch. Clear the
      // guard on the next event-loop turn in case the long press was cancelled
      // and no tap callback is produced.
      Timer.run(() => _suppressNextTap = false);
    }
  }

  void _stopRepeating({required bool clearTapSuppression}) {
    _repeatDelay?.cancel();
    _repeatTimer?.cancel();
    _repeatDelay = null;
    _repeatTimer = null;
    _repeatPointer = null;
    if (clearTapSuppression) _suppressNextTap = false;
  }

  Future<void> _press(_QuickKey key) async {
    if (key.type == _QuickKeyType.modifier) {
      final next = {...widget.inputController.modifiers};
      if (!next.add(key.modifierId!)) next.remove(key.modifierId);
      widget.inputController.setModifiers(next);
      return;
    }
    if (key.type == _QuickKeyType.paste) {
      widget.inputController.clearModifiers();
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text?.isNotEmpty == true) widget.onSend(text!);
      return;
    }
    final value = decodeTerminalKeyEscapes(key.value ?? '');
    if (value.isNotEmpty) widget.onSend(value);
  }

  Future<void> _customize(
    BuildContext context,
    List<String> current,
  ) async {
    final working = [...current];
    final custom = [...widget.customKeys];
    final result = await showAppleBottomSheet<_QuickKeySettingsResult>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          String labelFor(String id) {
            final builtIn = _quickKeys[id];
            if (builtIn != null) return builtIn.label;
            for (final key in custom) {
              if (key.id == id) return key.label;
            }
            return id;
          }

          return SizedBox(
            height: MediaQuery.sizeOf(context).height * .78,
            child: Column(
              children: [
                ListTile(
                  title: const LText('快捷键设置'),
                  subtitle: const LText('拖动排序；按键会根据屏幕宽度自动换行'),
                  trailing: TextButton(
                    onPressed: () => setModalState(() {
                      working
                        ..clear()
                        ..addAll(defaultTerminalQuickKeys);
                      custom.clear();
                    }),
                    child: const LText('恢复默认'),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final key = await _editCustomKey(context);
                        if (key == null) return;
                        setModalState(() {
                          custom.add(key);
                          working.add(key.id);
                        });
                      },
                      icon: const Icon(Icons.add),
                      label: const LText('添加自定义快捷键'),
                    ),
                  ),
                ),
                Builder(
                  builder: (context) {
                    final available = _quickKeys.keys
                        .where((id) => !working.contains(id))
                        .toList(growable: false);
                    if (available.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LText(
                            '点击添加内置按键',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final id in available)
                                ActionChip(
                                  key: ValueKey('quick-key-add-$id'),
                                  avatar: const Icon(Icons.add, size: 16),
                                  label: LText(_quickKeys[id]!.label),
                                  onPressed: () =>
                                      setModalState(() => working.add(id)),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const Divider(height: 1),
                Expanded(
                  child: ReorderableListView.builder(
                    itemCount: working.length,
                    onReorderItem: (oldIndex, newIndex) => setModalState(() {
                      final value = working.removeAt(oldIndex);
                      working.insert(newIndex, value);
                    }),
                    itemBuilder: (context, index) {
                      final id = working[index];
                      final customIndex =
                          custom.indexWhere((key) => key.id == id);
                      return ListTile(
                        key: ValueKey(id),
                        leading: const Icon(Icons.drag_handle),
                        title: LText(labelFor(id)),
                        subtitle: customIndex < 0
                            ? const LText('内置按键')
                            : LText('发送：${custom[customIndex].value}'),
                        trailing: customIndex < 0
                            ? IconButton(
                                key: ValueKey('quick-key-remove-$id'),
                                tooltip: localized('移除'),
                                onPressed: working.length <= 1
                                    ? null
                                    : () => setModalState(
                                          () => working.remove(id),
                                        ),
                                icon: const Icon(Icons.remove_circle_outline),
                              )
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: localized('编辑'),
                                    onPressed: () async {
                                      final key = await _editCustomKey(
                                        context,
                                        initial: custom[customIndex],
                                      );
                                      if (key == null) return;
                                      setModalState(() {
                                        custom[customIndex] = key;
                                      });
                                    },
                                    icon: const Icon(Icons.edit_outlined),
                                  ),
                                  IconButton(
                                    tooltip: localized('删除'),
                                    onPressed: () => setModalState(() {
                                      custom.removeAt(customIndex);
                                      working.remove(id);
                                    }),
                                    icon: const Icon(Icons.delete_outline),
                                  ),
                                ],
                              ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(
                        context,
                        _QuickKeySettingsResult(working, custom),
                      ),
                      child: const LText('保存快捷键'),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (result == null) return;
    final settings = ref.read(settingsControllerProvider);
    await ref.read(settingsControllerProvider.notifier).update(
          settings.copyWith(
            terminalQuickKeys: result.order,
            terminalCustomKeys: result.customKeys,
          ),
        );
  }

  Future<TerminalCustomKey?> _editCustomKey(
    BuildContext context, {
    TerminalCustomKey? initial,
  }) async {
    final label = TextEditingController(text: initial?.label);
    final value = TextEditingController(text: initial?.value);
    return showAppleDialog<TerminalCustomKey>(
      context: context,
      builder: (context) => AppleAlertDialog(
        title: LText(initial == null ? '添加自定义快捷键' : '编辑自定义快捷键'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: label,
              autofocus: true,
              decoration: LInputDecoration(
                labelText: '显示名称',
                hintText: '例如：清屏',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: value,
              decoration: LInputDecoration(
                labelText: '发送内容',
                hintText: r'例如：clear\n 或 \x03',
                helperText: r'支持 \n、\t、\e 和 \xNN 转义',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () {
              final keyLabel = label.text.trim();
              final keyValue = value.text;
              if (keyLabel.isEmpty || keyValue.isEmpty) return;
              Navigator.pop(
                context,
                TerminalCustomKey(
                  id: initial?.id ??
                      'custom-${DateTime.now().microsecondsSinceEpoch}',
                  label: keyLabel,
                  value: keyValue,
                ),
              );
            },
            child: const LText('确定'),
          ),
        ],
      ),
    );
  }
}

class _QuickKeySettingsResult {
  const _QuickKeySettingsResult(this.order, this.customKeys);

  final List<String> order;
  final List<TerminalCustomKey> customKeys;
}

enum _QuickKeyType { text, modifier, paste }

class _QuickKey {
  const _QuickKey(
    this.label,
    this.value, {
    this.type = _QuickKeyType.text,
    this.modifierId,
    this.icon,
    this.repeatable = false,
  });

  final String label;
  final String? value;
  final _QuickKeyType type;
  final String? modifierId;
  final IconData? icon;
  final bool repeatable;
}

const _quickKeys = <String, _QuickKey>{
  'escape': _QuickKey('Esc', '\x1b'),
  'alt': _QuickKey(
    'Alt',
    null,
    type: _QuickKeyType.modifier,
    modifierId: 'alt',
  ),
  'ctrl': _QuickKey(
    'Ctrl',
    null,
    type: _QuickKeyType.modifier,
    modifierId: 'ctrl',
  ),
  'shift': _QuickKey(
    'Shift',
    null,
    type: _QuickKeyType.modifier,
    modifierId: 'shift',
  ),
  'tab': _QuickKey('Tab', '\t'),
  'arrowUp': _QuickKey('↑', '\x1b[A', repeatable: true),
  'arrowDown': _QuickKey('↓', '\x1b[B', repeatable: true),
  'arrowLeft': _QuickKey('←', '\x1b[D', repeatable: true),
  'arrowRight': _QuickKey('→', '\x1b[C', repeatable: true),
  'home': _QuickKey('Home', '\x1b[H'),
  'end': _QuickKey('End', '\x1b[F'),
  'paste': _QuickKey(
    '粘贴',
    null,
    type: _QuickKeyType.paste,
    icon: Icons.content_paste_outlined,
  ),
  'ctrlC': _QuickKey('Ctrl+C', '\x03'),
  'ctrlD': _QuickKey('Ctrl+D', '\x04'),
  'ctrlZ': _QuickKey('Ctrl+Z', '\x1a'),
  'pipe': _QuickKey('|', '|'),
  'slash': _QuickKey('/', '/'),
  'tilde': _QuickKey('~', '~'),
};

String decodeTerminalKeyEscapes(String input) {
  var value = input
      .replaceAll(r'\e', '\x1b')
      .replaceAll(r'\n', '\n')
      .replaceAll(r'\r', '\r')
      .replaceAll(r'\t', '\t');
  value = value.replaceAllMapped(
    RegExp(r'\\x([0-9a-fA-F]{2})'),
    (match) => String.fromCharCode(int.parse(match.group(1)!, radix: 16)),
  );
  return value.replaceAll(r'\\', '\\');
}
