import 'package:flutter/material.dart';

import '../../infrastructure/update_check_service.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';

enum UpdatePromptAction { update, skipVersion, later }

Future<UpdatePromptAction?> showAppleUpdatePromptDialog({
  required BuildContext context,
  required UpdateCheckResult result,
}) =>
    showAppleDialog<UpdatePromptAction>(
      context: context,
      builder: (_) => AppleUpdatePromptDialog(result: result),
    );

class AppleUpdatePromptDialog extends StatelessWidget {
  const AppleUpdatePromptDialog({
    super.key,
    required this.result,
  });

  final UpdateCheckResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final notes = result.releaseNotes.trim();

    return AppleAlertDialog(
      icon: const Icon(Icons.system_update_alt),
      title: LText('发现新版本 v${result.latestVersion}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LText(
            result.isPrerelease
                ? '当前版本 v${result.currentVersion}，GitHub 已发布最新 Beta 版本 v${result.latestVersion}'
                : '当前版本 v${result.currentVersion}，GitHub 已发布最新正式版本 v${result.latestVersion}',
          ),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(alpha: dark ? 0.08 : 0.05),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    notes,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      // In stacked AppleAlertDialog layout (`_RenderAppleAlertActions`),
      // actions[1] sits on top, actions[2] in the middle, and actions[0] at the bottom.
      dialogActions: [
        AppleDialogAction(
          key: const ValueKey('update-dialog-later'),
          label: '下次再说',
          onPressed: () => Navigator.of(context).pop(UpdatePromptAction.later),
        ),
        AppleDialogAction(
          key: const ValueKey('update-dialog-update'),
          label: '更新',
          isDefault: true,
          onPressed: () => Navigator.of(context).pop(UpdatePromptAction.update),
        ),
        AppleDialogAction(
          key: const ValueKey('update-dialog-skip'),
          label: '跳过此版本',
          onPressed: () =>
              Navigator.of(context).pop(UpdatePromptAction.skipVersion),
        ),
      ],
    );
  }
}
