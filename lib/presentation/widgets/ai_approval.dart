import 'package:flutter/material.dart';

import '../../infrastructure/ai/ai_agent_step.dart';

/// Labels and visuals for Catty Agent permission modes, shared by the chat
/// and the settings page.
extension AiApprovalModeLabels on AiApprovalMode {
  String get label => switch (this) {
        AiApprovalMode.suggest => '仅建议',
        AiApprovalMode.confirm => '每步确认',
        AiApprovalMode.readOnly => '只读自动',
        AiApprovalMode.auto => '完全自动',
      };

  /// Two characters for the compact chip next to the input field.
  String get shortLabel => switch (this) {
        AiApprovalMode.suggest => '建议',
        AiApprovalMode.confirm => '确认',
        AiApprovalMode.readOnly => '只读',
        AiApprovalMode.auto => '自动',
      };

  String get description => switch (this) {
        AiApprovalMode.suggest => '只给出命令建议，由你粘贴或执行',
        AiApprovalMode.confirm => '自己执行命令，每条命令都先问你',
        AiApprovalMode.readOnly => '查看类命令自动执行，修改系统的命令先问你',
        AiApprovalMode.auto => '自动执行，只有删除、重启等高危命令先问你',
      };

  IconData get icon => switch (this) {
        AiApprovalMode.suggest => Icons.lightbulb_outline,
        AiApprovalMode.confirm => Icons.back_hand_outlined,
        AiApprovalMode.readOnly => Icons.shield_outlined,
        AiApprovalMode.auto => Icons.bolt,
      };

  Color color(ColorScheme scheme) => switch (this) {
        AiApprovalMode.suggest => scheme.onSurfaceVariant,
        AiApprovalMode.confirm => scheme.primary,
        AiApprovalMode.readOnly => const Color(0xff2e9e5b),
        AiApprovalMode.auto => const Color(0xffd9822b),
      };
}
