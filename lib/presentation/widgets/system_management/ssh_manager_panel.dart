import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/vault_controller.dart';
import '../../../domain/models/host.dart';
import '../../../domain/models/system_management.dart';
import '../../../infrastructure/ssh/ssh_key_deploy_service.dart';
import '../../../infrastructure/ssh/ssh_key_generator.dart';
import '../../../infrastructure/ssh/ssh_service.dart';
import '../../../infrastructure/ssh/system_management_service.dart';
import '../../localization/localized_widgets.dart';
import '../apple_controls.dart';
import 'sudo_password_dialog.dart';

const _rootYesKey = 'yes';
const _rootKeyOnlyKey = 'prohibit-password';
const _rootNoKey = 'no';

class SshManagerPanel extends ConsumerStatefulWidget {
  const SshManagerPanel({
    super.key,
    required this.session,
    required this.service,
  });

  final ActiveTerminalSession session;
  final SystemManagementService service;

  @override
  ConsumerState<SshManagerPanel> createState() => _SshManagerPanelState();
}

class _SshManagerPanelState extends ConsumerState<SshManagerPanel> {
  final TextEditingController _portController = TextEditingController();

  SshManagementSnapshot? _snapshot;
  int _port = 22;
  bool _passwordAuth = true;
  bool _pubkeyAuth = true;
  String _permitRoot = _rootKeyOnlyKey;
  Object? _error;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _portController.dispose();
    super.dispose();
  }

  Future<T> _withSudo<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on SshAdminSudoPasswordRequired catch (error) {
      if (!mounted) throw const _SshPanelCancelled();
      final pw = await showSystemSudoPasswordDialog(
        context,
        message: error.message,
      );
      if (pw == null) throw const _SshPanelCancelled();
      widget.service.setSshAdminSudoPassword(widget.session, pw);
      return action();
    }
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    try {
      final snap = await _withSudo(
        () => widget.service.sshManagementStatus(widget.session),
      );
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _port = snap.config.port;
        _portController.text = '${snap.config.port}';
        _passwordAuth = snap.config.passwordAuthentication;
        _pubkeyAuth = snap.config.pubkeyAuthentication;
        _permitRoot = const {_rootYesKey, _rootKeyOnlyKey, _rootNoKey}
                .contains(snap.config.permitRootLogin)
            ? snap.config.permitRootLogin
            : _rootKeyOnlyKey;
        _error = null;
      });
    } on _SshPanelCancelled {
      // User dismissed sudo prompt.
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveConfig() async {
    final snap = _snapshot;
    if (snap == null || _busy) return;
    final parsedPort = int.tryParse(_portController.text.trim());
    if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
      _showMessage('SSH 端口必须在 1 到 65535 之间');
      return;
    }
    if (!_passwordAuth && !_pubkeyAuth) {
      _showMessage('不能同时禁用密码登录和密钥登录，否则将无法连接服务器');
      return;
    }

    final portChanged = parsedPort != snap.config.port;
    final disablingPasswordWithoutKeys =
        !_passwordAuth && snap.authorizedKeys.isEmpty;
    final disablingPubkey = snap.config.pubkeyAuthentication && !_pubkeyAuth;
    final highRisk =
        portChanged || disablingPasswordWithoutKeys || disablingPubkey;

    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (ctx) => AppleAlertDialog(
            icon: Icon(
              highRisk ? Icons.warning_amber_rounded : Icons.vpn_key_outlined,
            ),
            destructive: highRisk,
            title: LText(highRisk ? '高危警告：确认修改 SSH 配置？' : '保存并重载 SSH 配置？'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (portChanged)
                  LText(
                    'SSH 端口将改为 $parsedPort，请先在防火墙放行新端口并更新连接配置，否则重新连接时将无法登录。',
                  ),
                if (disablingPasswordWithoutKeys) ...[
                  if (portChanged) const SizedBox(height: 8),
                  const LText('检测到当前用户尚未配置任何公钥，禁用密码登录可能导致服务器彻底失联。'),
                ],
                if (disablingPubkey) ...[
                  if (portChanged || disablingPasswordWithoutKeys)
                    const SizedBox(height: 8),
                  const LText('关闭密钥登录前请确认已记住可用账户密码。'),
                ],
                if (!highRisk) const LText('系统会先执行 sshd -t 校验语法并平滑重载 SSH 服务。'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const LText('取消'),
              ),
              FilledButton(
                key: const ValueKey('ssh-confirm-save-config'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const LText('确认保存'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    try {
      final updated = await _withSudo(
        () => widget.service.updateSshLoginConfig(
          widget.session,
          current: snap.config,
          port: parsedPort,
          passwordAuthentication: _passwordAuth,
          pubkeyAuthentication: _pubkeyAuth,
          permitRootLogin: _permitRoot,
        ),
      );
      if (!mounted) return;
      setState(() {
        _port = updated.port;
        _snapshot = SshManagementSnapshot(
          config: updated,
          fail2ban: snap.fail2ban,
          authorizedKeys: snap.authorizedKeys,
          currentUser: snap.currentUser,
          activeSshPort: snap.activeSshPort,
        );
      });
      _showMessage('SSH 配置已校验并重载');
    } on _SshPanelCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addPublicKey() async {
    final snap = _snapshot;
    if (snap == null || _busy) return;
    final vault = ref.read(vaultControllerProvider).data;
    final keys = vault?.keys ?? const <SshKeyProfile>[];
    final pubKey = await showAppleDialog<String>(
      context: context,
      builder: (_) => _AddAuthorizedKeyDialog(vaultKeys: keys),
    );
    if (pubKey == null || pubKey.trim().isEmpty || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.addAuthorizedPublicKey(
          widget.session,
          publicKey: pubKey,
          targetUser: snap.currentUser,
        ),
      );
      await _refresh();
      _showMessage('已添加 SSH 公钥');
    } on _SshPanelCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deletePublicKey(AuthorizedPublicKey key) async {
    final snap = _snapshot;
    if (snap == null || _busy) return;
    final isLastWithoutPassword =
        snap.authorizedKeys.length <= 1 && !snap.config.passwordAuthentication;
    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (ctx) => AppleAlertDialog(
            icon: Icon(
              isLastWithoutPassword
                  ? Icons.warning_amber_rounded
                  : Icons.delete_outline,
            ),
            destructive: true,
            title: LText(
              isLastWithoutPassword ? '高危警告：正在移除最后一个公钥' : '移除 SSH 公钥？',
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(
                  isLastWithoutPassword
                      ? '当前已禁用密码登录，删除最后一把公钥后将无法再登录该服务器。'
                      : '确认从 authorized_keys 移除此公钥吗？',
                ),
                const SizedBox(height: 6),
                Text(
                  '${key.keyType} ${key.comment.isEmpty ? key.shortPreview : key.comment}',
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const LText('取消'),
              ),
              FilledButton(
                key: const ValueKey('ssh-confirm-delete-pubkey'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const LText('确认移除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.deleteAuthorizedPublicKey(
          widget.session,
          key: key,
          targetUser: snap.currentUser,
        ),
      );
      await _refresh();
      _showMessage('已移除公钥');
    } on _SshPanelCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openResetPassword() async {
    final snap = _snapshot;
    if (snap == null || _busy) return;
    final result = await showAppleDialog<({String username, String password})>(
      context: context,
      builder: (_) => _ResetPasswordDialog(initialUsername: snap.currentUser),
    );
    if (result == null || !mounted) return;

    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (ctx) => AppleAlertDialog(
            icon: const Icon(Icons.password_outlined),
            destructive: true,
            title: const LText('确认重置用户密码？'),
            content: LText('即将修改账户「${result.username}」的系统登录密码，确认继续吗？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const LText('取消'),
              ),
              FilledButton(
                key: const ValueKey('ssh-confirm-reset-password'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const LText('确认重置'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.resetUserPassword(
          widget.session,
          username: result.username,
          newPassword: result.password,
        ),
      );
      _showMessage('已重置账户「${result.username}」的密码');
    } on _SshPanelCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unbanIp(String jail, String ip) async {
    if (_busy) return;
    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (ctx) => AppleAlertDialog(
            icon: const Icon(Icons.lock_open_outlined),
            title: const LText('解封 IP 地址？'),
            content: LText('将从 Fail2ban ($jail) 解除对 $ip 的封禁。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const LText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const LText('解封'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.unbanFail2banIp(
          widget.session,
          jail: jail,
          ip: ip,
        ),
      );
      await _refresh();
      _showMessage('已解封 $ip');
    } on _SshPanelCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showFail2banLogs(Fail2banStatus f2b) {
    showAppleBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: .82,
        child: Column(
          children: [
            ListTile(
              title: const LText('Fail2ban 最近日志'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: localized('复制'),
                    onPressed: f2b.recentLogs.isEmpty
                        ? null
                        : () {
                            Clipboard.setData(
                              ClipboardData(text: f2b.recentLogs),
                            );
                            _showMessage('已复制 Fail2ban 日志');
                          },
                    icon: const Icon(Icons.copy_all_outlined),
                  ),
                  IconButton(
                    tooltip: localized('关闭'),
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: f2b.recentLogs.isEmpty
                  ? const Center(child: LText('暂无 Fail2ban 日志记录'))
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(14),
                      child: SelectableText(
                        f2b.recentLogs,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                          height: 1.38,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: LText(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final scheme = Theme.of(context).colorScheme;
    if (_loading && snap == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && snap == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.vpn_key_outlined, size: 48),
              const SizedBox(height: 12),
              LText('$_error', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _refresh,
                icon: const Icon(Icons.refresh),
                label: const LText('重试'),
              ),
            ],
          ),
        ),
      );
    }

    final current = snap!;
    final f2b = current.fail2ban;
    final sshdJail = f2b.sshdJail;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      children: [
        if (_loading || _busy) const LinearProgressIndicator(minHeight: 2),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.settings_ethernet_outlined, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: LText(
                        'SSH 服务与登录策略',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                    IconButton(
                      tooltip: localized('刷新'),
                      onPressed: _loading ? null : _refresh,
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('ssh-port-field'),
                  controller: _portController,
                  keyboardType: TextInputType.number,
                  decoration: LInputDecoration(
                    labelText: 'SSH 监听端口',
                    hintText: '22',
                  ),
                ),
                const SizedBox(height: 6),
                AppleSwitchListTile(
                  key: const ValueKey('ssh-password-auth-toggle'),
                  contentPadding: EdgeInsets.zero,
                  title: const LText('允许密码登录'),
                  subtitle: const LText('关闭后仅允许使用 SSH 密钥登录'),
                  value: _passwordAuth,
                  onChanged:
                      _busy ? null : (v) => setState(() => _passwordAuth = v),
                ),
                const Divider(height: 1),
                AppleSwitchListTile(
                  key: const ValueKey('ssh-pubkey-auth-toggle'),
                  contentPadding: EdgeInsets.zero,
                  title: const LText('允许公钥登录'),
                  subtitle: const LText('使用 authorized_keys 进行非对称密钥认证'),
                  value: _pubkeyAuth,
                  onChanged:
                      _busy ? null : (v) => setState(() => _pubkeyAuth = v),
                ),
                const Divider(height: 1),
                const SizedBox(height: 10),
                const LText('Root 登录权限', style: TextStyle(fontSize: 13)),
                const SizedBox(height: 8),
                AppleSegmentedControl<String>(
                  segments: const [
                    (_rootYesKey, '允许'),
                    (_rootKeyOnlyKey, '仅密钥'),
                    (_rootNoKey, '禁止'),
                  ],
                  value: _permitRoot,
                  onChanged: (v) {
                    if (!_busy) setState(() => _permitRoot = v);
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('ssh-reset-password-button'),
                        onPressed: _busy ? null : _openResetPassword,
                        icon: const Icon(Icons.password_outlined, size: 18),
                        label: const LText('重置密码'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        key: const ValueKey('ssh-save-config-button'),
                        onPressed: _busy ? null : _saveConfig,
                        icon: const Icon(Icons.save_outlined, size: 18),
                        label: const LText('保存并重载'),
                      ),
                    ),
                  ],
                ),
                if (_port != current.activeSshPort)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: LText(
                      '当前会话连接端口：${current.activeSshPort} · 配置文件端口：$_port',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.key_outlined, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: LText(
                        '公钥管理 (${current.currentUser})',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                    FilledButton.icon(
                      key: const ValueKey('ssh-add-pubkey-button'),
                      onPressed: _busy ? null : _addPublicKey,
                      icon: const Icon(Icons.add, size: 18),
                      label: const LText('添加公钥'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (current.authorizedKeys.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LText('authorized_keys 中暂无已授权公钥'),
                  )
                else
                  for (final key in current.authorizedKeys)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        key.comment.isEmpty ? key.keyType : key.comment,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${key.keyType} · ${key.shortPreview}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                        ),
                      ),
                      trailing: IconButton(
                        key: ValueKey('ssh-delete-pubkey-${key.index}'),
                        tooltip: localized('删除'),
                        onPressed: _busy ? null : () => _deletePublicKey(key),
                        icon: Icon(Icons.delete_outline, color: scheme.error),
                      ),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.security_outlined, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Fail2ban',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: (!f2b.installed
                            ? scheme.surfaceContainerHighest
                            : f2b.running
                                ? Colors.green.withValues(alpha: 0.16)
                                : Colors.orange.withValues(alpha: 0.16)),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: LText(
                        !f2b.installed ? '未安装' : (f2b.running ? '运行中' : '未运行'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: !f2b.installed
                              ? scheme.onSurfaceVariant
                              : (f2b.running ? Colors.green : Colors.orange),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      key: const ValueKey('ssh-fail2ban-logs-button'),
                      onPressed: () => _showFail2banLogs(f2b),
                      icon: const Icon(Icons.article_outlined, size: 16),
                      label: const LText('日志'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (!f2b.installed)
                  const LText('当前服务器未安装 fail2ban-client')
                else if (sshdJail == null)
                  LText(
                    f2b.jails.isEmpty
                        ? 'Fail2ban 暂无活动 Jail'
                        : '已启用 Jail：${f2b.jails.join(', ')}',
                  )
                else ...[
                  Wrap(
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      LText('当前封禁：${sshdJail.currentlyBanned}'),
                      LText('累计封禁：${sshdJail.totalBanned}'),
                      LText('当前失败：${sshdJail.currentlyFailed}'),
                      if (sshdJail.maxretry.isNotEmpty)
                        LText('最大重试：${sshdJail.maxretry}'),
                      if (sshdJail.bantime.isNotEmpty)
                        LText('封禁时长：${sshdJail.bantime}s'),
                    ],
                  ),
                  if (sshdJail.bannedIps.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    const LText('已封禁 IP（点击可解封）',
                        style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final ip in sshdJail.bannedIps)
                          InputChip(
                            label: Text(ip),
                            onDeleted: _busy
                                ? null
                                : () => _unbanIp(sshdJail.name, ip),
                          ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AddAuthorizedKeyDialog extends StatefulWidget {
  const _AddAuthorizedKeyDialog({required this.vaultKeys});

  final List<SshKeyProfile> vaultKeys;

  @override
  State<_AddAuthorizedKeyDialog> createState() =>
      _AddAuthorizedKeyDialogState();
}

class _AddAuthorizedKeyDialogState extends State<_AddAuthorizedKeyDialog> {
  final TextEditingController _pubKey = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pubKey.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final normalized =
          SshKeyDeployService.validateAndNormalizePublicKey(_pubKey.text);
      Navigator.pop(context, normalized);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  Future<void> _pickVaultKey(SshKeyProfile key) async {
    try {
      final pub = await extractPublicKeyFromProfile(key);
      if (!mounted) return;
      _pubKey.text = pub;
      setState(() => _error = null);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectable = widget.vaultKeys
        .where((k) => k.privateKey.trim().isNotEmpty)
        .toList(growable: false);
    return AppleAlertDialog(
      maxWidth: 440,
      icon: const Icon(Icons.key_outlined),
      title: const LText('添加 SSH 公钥'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (selectable.isNotEmpty) ...[
              const LText('从密钥库快速填入', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final k in selectable)
                    ActionChip(
                      label: Text(k.label),
                      onPressed: () => _pickVaultKey(k),
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              key: const ValueKey('ssh-add-pubkey-field'),
              controller: _pubKey,
              minLines: 2,
              maxLines: 4,
              decoration: LInputDecoration(
                labelText: '公钥内容（.pub）',
                hintText: 'ssh-ed25519 AAAA... user@host',
                errorText: _error,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const LText('取消'),
        ),
        FilledButton(
          key: const ValueKey('ssh-add-pubkey-save'),
          onPressed: _submit,
          child: const LText('添加'),
        ),
      ],
    );
  }
}

class _ResetPasswordDialog extends StatefulWidget {
  const _ResetPasswordDialog({required this.initialUsername});

  final String initialUsername;

  @override
  State<_ResetPasswordDialog> createState() => _ResetPasswordDialogState();
}

class _ResetPasswordDialogState extends State<_ResetPasswordDialog> {
  late final TextEditingController _username = TextEditingController(
    text: widget.initialUsername,
  );
  final TextEditingController _password = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final user = SystemManagementService.validateUnixUsername(_username.text);
      SystemManagementService.validatePasswordInput(_password.text);
      if (_password.text != _confirm.text) {
        setState(() => _error = '两次输入的密码不一致');
        return;
      }
      Navigator.pop(context, (username: user, password: _password.text));
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => AppleAlertDialog(
        maxWidth: 420,
        icon: const Icon(Icons.password_outlined),
        title: const LText('重置用户登录密码'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('ssh-reset-username-field'),
                controller: _username,
                decoration: LInputDecoration(labelText: '目标用户名'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('ssh-reset-password-field'),
                controller: _password,
                obscureText: _obscure,
                decoration: LInputDecoration(
                  labelText: '新密码',
                  suffixIcon: IconButton(
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('ssh-reset-confirm-field'),
                controller: _confirm,
                obscureText: _obscure,
                decoration: LInputDecoration(
                  labelText: '确认新密码',
                  errorText: _error,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            key: const ValueKey('ssh-reset-submit'),
            onPressed: _submit,
            child: const LText('下一步'),
          ),
        ],
      );
}

class _SshPanelCancelled implements Exception {
  const _SshPanelCancelled();
}
