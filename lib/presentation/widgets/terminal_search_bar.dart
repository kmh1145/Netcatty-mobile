import 'package:flutter/material.dart';

import '../../infrastructure/terminal/terminal_search_and_highlight.dart';
import '../localization/localized_widgets.dart';

/// Compact floating search bar overlaid on a terminal pane.
class TerminalSearchBar extends StatefulWidget {
  const TerminalSearchBar({
    super.key,
    required this.controller,
    required this.onJumpToActive,
    required this.onClose,
  });

  final TerminalSearchController controller;
  final VoidCallback onJumpToActive;
  final VoidCallback onClose;

  @override
  State<TerminalSearchBar> createState() => _TerminalSearchBarState();
}

class _TerminalSearchBarState extends State<TerminalSearchBar> {
  late final TextEditingController _textController;
  final _focusNode = FocusNode(debugLabel: 'terminal-search');

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.controller.query);
    widget.controller.addListener(_onControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant TerminalSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      if (_textController.text != widget.controller.query) {
        _textController.text = widget.controller.query;
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (_textController.text != widget.controller.query) {
      _textController.value = TextEditingValue(
        text: widget.controller.query,
        selection: TextSelection.collapsed(
          offset: widget.controller.query.length,
        ),
      );
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ctrl = widget.controller;
    final countText = ctrl.query.isEmpty
        ? ''
        : ctrl.matchCount == 0
            ? '0/0'
            : '${ctrl.currentIndex + 1}/${ctrl.matchCount}';

    return Material(
      key: const ValueKey('terminal-search-bar'),
      color: colors.surfaceContainerHigh.withValues(alpha: 0.94),
      elevation: 4,
      shadowColor: Colors.black.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.65)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.search, size: 18),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    key: const ValueKey('terminal-search-input'),
                    controller: _textController,
                    focusNode: _focusNode,
                    autocorrect: false,
                    enableSuggestions: false,
                    style: const TextStyle(fontSize: 14),
                    onChanged: ctrl.setQuery,
                    onSubmitted: (_) {
                      ctrl.next();
                      widget.onJumpToActive();
                    },
                    decoration: LInputDecoration(
                      hintText: '搜索缓冲区',
                      isDense: true,
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(vertical: 6),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
                if (ctrl.isSearching)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6),
                    child: SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (countText.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      countText,
                      key: const ValueKey('terminal-search-count'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: ctrl.matchCount == 0
                            ? colors.error
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                _SearchModeButton(
                  key: const ValueKey('terminal-search-case'),
                  label: 'Aa',
                  tooltip: localized('区分大小写'),
                  active: ctrl.caseSensitive,
                  onTap: ctrl.toggleCaseSensitive,
                ),
                const SizedBox(width: 2),
                _SearchModeButton(
                  key: const ValueKey('terminal-search-regex'),
                  label: '.*',
                  tooltip: localized('正则表达式'),
                  active: ctrl.useRegex,
                  onTap: ctrl.toggleUseRegex,
                ),
                IconButton(
                  key: const ValueKey('terminal-search-prev'),
                  tooltip: localized('上一个'),
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 32, height: 32),
                  padding: EdgeInsets.zero,
                  iconSize: 20,
                  onPressed: ctrl.matchCount == 0
                      ? null
                      : () {
                          ctrl.previous();
                          widget.onJumpToActive();
                        },
                  icon: const Icon(Icons.keyboard_arrow_up),
                ),
                IconButton(
                  key: const ValueKey('terminal-search-next'),
                  tooltip: localized('下一个'),
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 32, height: 32),
                  padding: EdgeInsets.zero,
                  iconSize: 20,
                  onPressed: ctrl.matchCount == 0
                      ? null
                      : () {
                          ctrl.next();
                          widget.onJumpToActive();
                        },
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
                IconButton(
                  key: const ValueKey('terminal-search-close'),
                  tooltip: localized('关闭'),
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints.tightFor(width: 32, height: 32),
                  padding: EdgeInsets.zero,
                  iconSize: 18,
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (ctrl.error != null)
              Padding(
                padding: const EdgeInsets.only(left: 24, bottom: 2),
                child: LText(
                  '正则表达式无效：${ctrl.error}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: colors.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SearchModeButton extends StatelessWidget {
  const _SearchModeButton({
    super.key,
    required this.label,
    required this.tooltip,
    required this.active,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: active
                ? colors.primary.withValues(alpha: 0.22)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active ? colors.primary : Colors.transparent,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: active ? colors.primary : colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
