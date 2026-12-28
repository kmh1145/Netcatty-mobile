import 'package:flutter/material.dart';

import '../../infrastructure/ai/ai_diff.dart';

/// Compact unified diff card rendered inside `patch_remote_file` steps.
class AiDiffPreviewCard extends StatelessWidget {
  const AiDiffPreviewCard({
    super.key,
    required this.path,
    required this.before,
    required this.after,
    this.maxHeight = 220,
  });

  final String path;
  final String before;
  final String after;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final diff = computeUnifiedDiff(before, after);
    final colors = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final addBg = dark ? const Color(0xff143322) : const Color(0xffe6f7ec);
    final delBg = dark ? const Color(0xff3c1a1c) : const Color(0xfffdeceb);
    final addFg = dark ? const Color(0xff7ee787) : const Color(0xff1a7f37);
    final delFg = dark ? const Color(0xffff9b9b) : const Color(0xffcf222e);

    return Container(
      key: const ValueKey('ai-diff-card'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(7)),
            ),
            child: Row(
              children: [
                Icon(Icons.difference_outlined,
                    size: 14, color: colors.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '+${diff.additions}',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: addFg,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  '-${diff.deletions}',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: delFg,
                  ),
                ),
              ],
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final line in diff.lines)
                      Container(
                        color: switch (line.kind) {
                          AiDiffLineKind.added => addBg,
                          AiDiffLineKind.removed => delBg,
                          _ => Colors.transparent,
                        },
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 1),
                        child: Text(
                          switch (line.kind) {
                            AiDiffLineKind.hunkHeader => line.text,
                            AiDiffLineKind.added => '+ ${line.text}',
                            AiDiffLineKind.removed => '- ${line.text}',
                            AiDiffLineKind.context => '  ${line.text}',
                          },
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11.5,
                            height: 1.35,
                            color: switch (line.kind) {
                              AiDiffLineKind.hunkHeader => colors.primary,
                              AiDiffLineKind.added => addFg,
                              AiDiffLineKind.removed => delFg,
                              AiDiffLineKind.context => colors.onSurface,
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
