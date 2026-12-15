import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/session_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../infrastructure/ssh/host_auth_resolver.dart';
import '../../infrastructure/ssh/ssh_key_deploy_service.dart';
import '../../infrastructure/ssh/ssh_key_generator.dart';
import '../../infrastructure/ssh/ssh_service.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';
import 'ssh_auth_dialogs.dart';

/// Opens a dialog to deploy an SSH public key to a target SSH host.
///
/// Can be invoked from the Keychain sheet (with [initialKey] fixed), or from
/// Vault / Terminal menus (with [initialHost] / [activeSession] fixed).
Future<void> showDeployPublicKeyDialog({
  required BuildContext context,
  required WidgetRef ref,
  SshKeyProfile? initialKey,
  HostProfile? initialHost,
  ActiveTerminalSession? activeSession,
}) async {
  final vault = await ref.read(vaultControllerProvider.notifier).ready();
  if (!context.mounted) return;
  final sshHosts = vault.hosts
      .where((host) => host.protocol == HostProtocol.ssh)
      .toList(growable: false);
  final usableKeys = vault.keys
      .where(
        (key) =>
            key.privateKey.trim().isNotEmpty ||
            (key.publicKey?.trim().isNotEmpty ?? false),
      )
      .toList(growable: false);

  if (initialKey == null && usableKeys.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: LText('暂无可用 SSH 密钥，请先生成或导入')),
    );
    return;
  }
  if (initialHost == null && sshHosts.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: LText('暂无可部署的 SSH 主机')),
    );
    return;
  }

  await showAppleDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DeployPublicKeyDialog(
      ref: ref,
      keys: usableKeys,
      hosts: sshHosts,
      initialKey: initialKey,
      initialHost: initialHost,
      activeSession: activeSession,
    ),
  );
}

class _DeployPublicKeyDialog extends StatefulWidget {
  const _DeployPublicKeyDialog({
    required this.ref,
    required this.keys,
    required this.hosts,
    this.initialKey,
    this.initialHost,
    this.activeSession,
  });

  final WidgetRef ref;
  final List<SshKeyProfile> keys;
  final List<HostProfile> hosts;
  final SshKeyProfile? initialKey;
  final HostProfile? initialHost;
  final ActiveTerminalSession? activeSession;

  @override
  State<_DeployPublicKeyDialog> createState() => _DeployPublicKeyDialogState();
}

class _DeployPublicKeyDialogState extends State<_DeployPublicKeyDialog> {
  late String _selectedKeyId;
  late String _selectedHostId;
  final _targetUserController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _bindToHost = true;
  bool _obscurePassword = true;
  bool _busy = false;
  String? _error;
  KeyDeployResult? _result;

  @override
  void initState() {
    super.initState();
    _selectedKeyId = widget.initialKey?.id ?? widget.keys.first.id;
    _selectedHostId = widget.initialHost?.id ?? widget.hosts.first.id;
  }

  @override
  void dispose() {
    _targetUserController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  SshKeyProfile get _selectedKey {
    if (widget.initialKey != null) return widget.initialKey!;
    return widget.keys.firstWhere(
      (k) => k.id == _selectedKeyId,
      orElse: () => widget.keys.first,
    );
  }

  HostProfile get _selectedHost {
    if (widget.initialHost != null) return widget.initialHost!;
    return widget.hosts.firstWhere(
      (h) => h.id == _selectedHostId,
      orElse: () => widget.hosts.first,
    );
  }

  ActiveTerminalSession? _resolveActiveSession(HostProfile host) {
    final fixed = widget.activeSession;
    if (fixed != null &&
        fixed.connected &&
        fixed.isSsh &&
        fixed.host.id == host.id) {
      return fixed;
    }
    final sessions = widget.ref.read(sessionControllerProvider).sessions;
    for (final session in sessions) {
      if (session.connected && session.isSsh && session.host.id == host.id) {
        return session;
      }
    }
    return null;
  }

  Future<String> _resolvePublicKey(SshKeyProfile key) async {
    final stored = key.publicKey?.trim() ?? '';
    if (stored.isNotEmpty) return stored;
    try {
      return await extractPublicKeyFromProfile(key);
    } on SshKeyException {
      if (!mounted) rethrow;
      final passphrase = await promptKeyPassphraseDialog(
        context: context,
        key: key,
        retry: false,
      );
      if (passphrase == null) {
        throw const KeyDeployException('已取消输入私钥口令');
      }
      return extractPublicKeyFromProfile(key, passphrase: passphrase);
    }
  }

  Future<void> _deploy() async {
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    final sshService = SshService();
    try {
      final key = _selectedKey;
      final host = _selectedHost;
      final targetUserRaw = _targetUserController.text.trim();
      final validatedUser =
          SshKeyDeployService.validateTargetUsername(targetUserRaw);
      final publicKey = await _resolvePublicKey(key);
      if (!mounted) return;

      final vault =
          await widget.ref.read(vaultControllerProvider.notifier).ready();
      if (!mounted) return;

      final session = _resolveActiveSession(host);
      final tempPassword = _passwordController.text;
      final effectiveHost = tempPassword.isNotEmpty
          ? host.copyWith(
              password: tempPassword,
              authMethod: HostAuthMethod.password,
            )
          : host;

      final result = await const SshKeyDeployService().deployPublicKey(
        host: effectiveHost,
        publicKey: publicKey,
        targetUser: validatedUser,
        activeSession: session,
        sshService: sshService,
        allHosts: vault.hosts,
        keys: vault.keys,
        identities: vaultIdentitiesOf(vault),
        groupConfigs: vaultGroupConfigsOf(vault),
        proxyProfiles: vault.proxyProfiles,
        verifyHostKey: (target, algorithm, fingerprint) =>
            verifyHostKeyWithVault(
          context: context,
          ref: widget.ref,
          host: target,
          algorithm: algorithm,
          fingerprint: fingerprint,
        ),
        keyboardInteractive: (name, instruction, prompts) =>
            promptKeyboardInteractiveDialog(
          context: context,
          name: name,
          instruction: instruction,
          prompts: prompts,
        ),
        requestPassphrase: (targetKey, {required retry}) =>
            promptKeyPassphraseDialog(
          context: context,
          key: targetKey,
          retry: retry,
        ),
      );

      if (_bindToHost && key.id.isNotEmpty) {
        final latestVault =
            await widget.ref.read(vaultControllerProvider.notifier).ready();
        final latestHost = latestVault.hosts.firstWhere(
          (value) => value.id == host.id,
          orElse: () => host,
        );
        await widget.ref.read(vaultControllerProvider.notifier).upsertHost(
              latestHost.copyWith(
                identityFileId: key.id,
                authMethod: HostAuthMethod.key,
              ),
            );
      }

      if (!mounted) return;
      setState(() {
        _result = result;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = _selectedHost;
    final key = _selectedKey;
    final hasActiveSession = _resolveActiveSession(host) != null;
    final colors = Theme.of(context).colorScheme;

    return AppleAlertDialog(
      icon: Icon(
        _result != null ? Icons.check_circle_outline : Icons.upload_file,
        color: _result != null ? const Color(0xff2fb344) : colors.primary,
      ),
      title: const LText('部署公钥到服务器'),
      maxWidth: 440,
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.initialKey == null)
              AppleDropdownField<String>(
                labelText: '选择 SSH 密钥',
                value: _selectedKeyId,
                enabled: !_busy,
                items: [
                  for (final item in widget.keys)
                    AppleMenuEntry(
                      value: item.id,
                      label: item.label,
                      subtitle: item.keyType,
                      icon: Icons.key_outlined,
                    ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() {
                      _selectedKeyId = value;
                      _error = null;
                      _result = null;
                    });
                  }
                },
              )
            else
              _InfoBanner(
                icon: Icons.key_outlined,
                title: key.label,
                subtitle: key.fingerprint ?? key.keyType,
              ),
            const SizedBox(height: 10),
            if (widget.initialHost == null)
              AppleDropdownField<String>(
                labelText: '选择目标主机',
                value: _selectedHostId,
                enabled: !_busy,
                items: [
                  for (final item in widget.hosts)
                    AppleMenuEntry(
                      value: item.id,
                      label: item.label,
                      subtitle:
                          '${item.username}@${item.hostname}:${item.port}',
                      icon: Icons.dns_outlined,
                    ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() {
                      _selectedHostId = value;
                      _error = null;
                      _result = null;
                    });
                  }
                },
              )
            else
              _InfoBanner(
                icon: Icons.dns_outlined,
                title: host.label,
                subtitle: '${host.username}@${host.hostname}:${host.port}',
              ),
            const SizedBox(height: 10),
            TextField(
              controller: _targetUserController,
              enabled: !_busy,
              autocorrect: false,
              decoration: LInputDecoration(
                labelText: '目标用户（可选）',
                hintText: '留空则写入当前登录用户的 authorized_keys',
              ),
            ),
            if (!hasActiveSession) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _passwordController,
                enabled: !_busy,
                obscureText: _obscurePassword,
                autocorrect: false,
                enableSuggestions: false,
                decoration: LInputDecoration(
                  labelText: '临时密码（可选）',
                  hintText: '若目标主机未保存密码，可填写本次部署用密码',
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off,
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 4),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _bindToHost,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _bindToHost = value ?? false),
              title: const LText('部署成功后绑定为该主机默认私钥'),
            ),
            if (hasActiveSession)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: LText(
                  '将复用当前已连接的 SSH 会话直接部署',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.primary,
                      ),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.errorContainer.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: LSelectableText(
                  _error!,
                  style: TextStyle(color: colors.error, fontSize: 13),
                ),
              ),
            ],
            if (_result != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xff2fb344).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: LText(
                  '${_result!.detail}（用户：${_result!.targetUser}）',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: LText(_result != null ? '关闭' : '取消'),
        ),
        FilledButton(
          key: const ValueKey('deploy-key-confirm'),
          onPressed: _busy ? null : _deploy,
          child: _busy
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : LText(_result != null ? '再次部署' : '立即部署'),
        ),
      ],
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color:
              Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.055),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LText(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  LText(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
}
