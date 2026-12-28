import 'package:flutter/material.dart';

import '../localization/localized_widgets.dart';
import 'apple_controls.dart';

/// Searchable bottom sheet for selecting and starring AI models.
Future<String?> showAiModelPickerSheet(
  BuildContext context, {
  required List<String> models,
  required String selectedModel,
  required List<String> favoriteModels,
  Future<List<String>> Function(String model)? onToggleFavorite,
}) =>
    showAppleBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => _AiModelPickerSheet(
        models: models,
        selectedModel: selectedModel,
        favoriteModels: favoriteModels,
        onToggleFavorite: onToggleFavorite,
      ),
    );

class _AiModelPickerSheet extends StatefulWidget {
  const _AiModelPickerSheet({
    required this.models,
    required this.selectedModel,
    required this.favoriteModels,
    this.onToggleFavorite,
  });

  final List<String> models;
  final String selectedModel;
  final List<String> favoriteModels;
  final Future<List<String>> Function(String model)? onToggleFavorite;

  @override
  State<_AiModelPickerSheet> createState() => _AiModelPickerSheetState();
}

class _AiModelPickerSheetState extends State<_AiModelPickerSheet> {
  final _search = TextEditingController();
  late Set<String> _favorites = widget.favoriteModels.toSet();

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

  List<String> get _filtered {
    final q = _search.text.trim().toLowerCase();
    final matched = widget.models.where(
      (m) => q.isEmpty || m.toLowerCase().contains(q),
    );
    final starred = <String>[];
    final rest = <String>[];
    for (final m in matched) {
      if (_favorites.contains(m)) {
        starred.add(m);
      } else {
        rest.add(m);
      }
    }
    return [...starred, ...rest];
  }

  Future<void> _toggleStar(String model) async {
    final cb = widget.onToggleFavorite;
    if (cb == null) return;
    final updated = await cb(model);
    if (mounted) setState(() => _favorites = updated.toSet());
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = _filtered;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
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
                      '选择模型',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: localized('关闭'),
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                key: const ValueKey('ai-model-search'),
                controller: _search,
                decoration: LInputDecoration(
                  hintText: '搜索模型名称…',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  isDense: true,
                  filled: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: localized('清除'),
                          onPressed: _search.clear,
                          icon: const Icon(Icons.clear, size: 18),
                        ),
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: items.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: LText('没有匹配的模型'),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final model = items[index];
                        final selected = model == widget.selectedModel;
                        final starred = _favorites.contains(model);
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.model_training_outlined,
                            size: 19,
                            color: selected
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                          title: Text(
                            model,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                          trailing: widget.onToggleFavorite == null
                              ? null
                              : IconButton(
                                  tooltip: localized(starred ? '取消收藏' : '收藏置顶'),
                                  onPressed: () => _toggleStar(model),
                                  icon: Icon(
                                    starred ? Icons.star : Icons.star_border,
                                    size: 19,
                                    color: starred
                                        ? Colors.amber
                                        : colors.onSurfaceVariant,
                                  ),
                                ),
                          onTap: () => Navigator.pop(context, model),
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
