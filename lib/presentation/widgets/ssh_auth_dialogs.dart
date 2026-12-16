import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';

/// Prompts the user to accept/remember an unknown or changed SSH host key and
/// persists accepted fingerprints to `vault.extras['knownHosts']`.
Future<bool> verifyHostKeyWithVault({
  required BuildContext context,
  required WidgetRef ref,
  required HostProfile host,
  required String algorithm,
  required String fingerprint,
}) async {
  final vault = await ref.read(vaultControllerProvider.notifier).ready();
  if (!context.mounted) return false;
  final entries = (vault.extras['knownHosts'] as List? ?? const [])
      .whereType<Map>()
      .map((value) => Map<String, dynamic>.from(value))
      .toList();
  final index = entries.indexWhere(
    (value) =>
        value['hostname'] == host.hostname &&
        ((value['port'] as num?)?.toInt() ?? 22) == host.port,
  );
  final existing = index < 0 ? null : entries[index];
  if (existing?['fingerprint'] == fingerprint &&
      existing?['keyType'] == algorithm) {
    return true;
  }
  if (!context.mounted) return false;
  final changed = existing != null;
  final accepted = await showAppleDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AppleAlertDialog(
          icon: Icon(
            changed ? Icons.warning_amber : Icons.verified_user_outlined,
            color: changed ? Colors.redAccent : null,
          ),
          title: LText(changed ? '服务器指纹已变化' : '确认服务器指纹'),
          destructive: changed,
          content: LSelectableText(
            '${host.hostname}:${host.port}\n$algorithm\n$fingerprint\n\n'
            '${changed ? '这可能表示服务器重装，也可能是中间人攻击。请重新向管理员核对。' : '首次连接前请与管理员核对。'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const LText('拒绝'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: LText(changed ? '确认更新' : '接受并记住'),
            ),
          ],
        ),
      ) ??
      false;
  if (!accepted) return false;
  final record = {
    'hostname': host.hostname,
    'port': host.port,
    'keyType': algorithm,
    'fingerprint': fingerprint,
    'acceptedAt': DateTime.now().millisecondsSinceEpoch,
  };
  if (index < 0) {
    entries.add(record);
  } else {
    entries[index] = record;
  }
  await ref.read(vaultControllerProvider.notifier).replace(
        vault.copyWith(extras: {...vault.extras, 'knownHosts': entries}),
      );
  return true;
}

/// Prompts for SSH keyboard-interactive authentication responses.
Future<List<String>?> promptKeyboardInteractiveDialog({
  required BuildContext context,
  required String name,
  required String instruction,
  required List<({bool echo, String text})> prompts,
}) async {
  if (!context.mounted) return null;
  final controllers = prompts.map((_) => TextEditingController()).toList();
  try {
    return await showAppleDialog<List<String>>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AppleAlertDialog(
        title: LText(name.isEmpty ? '交互式认证' : name),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (instruction.isNotEmpty) ...[
                LText(instruction),
                const SizedBox(height: 12),
              ],
              for (var index = 0; index < prompts.length; index++) ...[
                TextField(
                  controller: controllers[index],
                  obscureText: !prompts[index].echo,
                  autofocus: index == 0,
                  decoration: LInputDecoration(labelText: prompts[index].text),
                ),
                const SizedBox(height: 10),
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
            onPressed: () => Navigator.pop(
              context,
              controllers.map((value) => value.text).toList(),
            ),
            child: const LText('继续'),
          ),
        ],
      ),
    );
  } finally {
    for (final controller in controllers) {
      controller.dispose();
    }
  }
}

/// Prompts for the passphrase of an encrypted SSH private key.
Future<String?> promptKeyPassphraseDialog({
  required BuildContext context,
  required SshKeyProfile key,
  required bool retry,
  void Function(String passphrase, bool remember)? onSubmitted,
}) async {
  if (!context.mounted) return null;
  final controller = TextEditingController();
  var remember = true;
  var obscure = true;
  final value = await showAppleDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) => AppleAlertDialog(
        icon: const Icon(Icons.key_outlined),
        title: const LText('输入私钥口令'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LText(key.label),
            if (retry) ...[
              const SizedBox(height: 6),
              LText(
                '口令不正确，请重试',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: obscure,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (text) => Navigator.pop(context, text),
              decoration: LInputDecoration(
                labelText: '口令',
                suffixIcon: IconButton(
                  icon: Icon(
                    obscure ? Icons.visibility_outlined : Icons.visibility_off,
                  ),
                  onPressed: () => setDialogState(() => obscure = !obscure),
                ),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: remember,
              onChanged: (next) =>
                  setDialogState(() => remember = next ?? false),
              title: const LText('保存口令到系统钥匙串'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const LText('解锁'),
          ),
        ],
      ),
    ),
  );
  controller.dispose();
  if (value == null || value.isEmpty) return null;
  onSubmitted?.call(value, remember);
  return value;
}
