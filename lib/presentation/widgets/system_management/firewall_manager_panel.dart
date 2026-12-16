import 'package:flutter/material.dart';

import '../../../domain/models/system_management.dart';
import '../../../infrastructure/ssh/ssh_service.dart';
import '../../../infrastructure/ssh/system_management_service.dart';
import '../apple_controls.dart';
import '../../localization/localized_widgets.dart';
import 'sudo_password_dialog.dart';

class FirewallManagerPanel extends StatefulWidget {
  const FirewallManagerPanel({
    super.key,
    required this.session,
    required this.service,
  });

  final ActiveTerminalSession session;
  final SystemManagementService service;

  @override
  State<FirewallManagerPanel> createState() => _FirewallManagerPanelState();
}

class _FirewallManagerPanelState extends State<FirewallManagerPanel> {
  FirewallStatus? _status;
  Object? _error;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<T> _withSudo<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FirewallSudoPasswordRequired catch (error) {
      if (!mounted) throw const _FirewallCancelled();
      final pw = await showSystemSudoPasswordDialog(
        context,
        message: error.message,
      );
      if (pw == null) throw const _FirewallCancelled();
      widget.service.setFirewallSudoPassword(widget.session, pw);
      return action();
    }
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    try {
      final status = await _withSudo(
        () => widget.service.firewallStatus(widget.session),
      );
      if (!mounted) return;
      setState(() {
        _status = status;
        _error = null;
      });
    } on _FirewallCancelled {
      // Cancelled.
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleFirewall(bool enable) async {
    final status = _status;
    if (status == null || status.backend == FirewallBackend.none || _busy) {
      return;
    }
    final highRisk = enable && status.hasSshLockoutRisk;
    final sshPortsText = status.sshPort == 22 ? '22' : '22 / ${status.sshPort}';
    final confirmed = await showAppleDialog<bool>(
      context: context,
      builder: (ctx) => AppleAlertDialog(
        icon: Icon(
          highRisk ? Icons.warning_amber_rounded : Icons.security_outlined,
        ),
        destructive: enable || highRisk,
        title: LText(
          highRisk ? '高危警告：可能断开 SSH 连接' : (enable ? '确认启用防火墙？' : '确认停用防火墙？'),
        ),
        content: LText(
          highRisk
              ? '当前未检测到明确放行 SSH 端口（$sshPortsText）的规则，直接启用防火墙可能导致服务器失联。确认仍要继续启用吗？'
              : (enable
                  ? '启用防火墙后将按默认策略拦截未放行端口。'
                  : '停用防火墙会放通所有入站端口，仅建议在排查网络问题时临时使用。'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const LText('取消'),
          ),
          FilledButton(
            key: const ValueKey('firewall-confirm-toggle'),
            onPressed: () => Navigator.pop(ctx, true),
            child: LText(enable ? '确认启用' : '确认停用'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.setFirewallEnabled(
          widget.session,
          backend: status.backend,
          enabled: enable,
        ),
      );
      await _refresh();
      _showMessage(enable ? '防火墙已启用' : '防火墙已停用');
    } on _FirewallCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reloadFirewall() async {
    final status = _status;
    if (status == null || status.backend == FirewallBackend.none || _busy) {
      return;
    }
    final confirmed = await showAppleDialog<bool>(
      context: context,
      builder: (ctx) => AppleAlertDialog(
        icon: const Icon(Icons.refresh),
        title: const LText('确认重载防火墙规则？'),
        content: const LText('将重新应用持久化规则，请确保 SSH 放行规则已保存。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const LText('重载'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.reloadFirewall(
          widget.session,
          backend: status.backend,
        ),
      );
      await _refresh();
      _showMessage('防火墙已重载');
    } on _FirewallCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addRule() async {
    final status = _status;
    if (status == null || status.backend == FirewallBackend.none || _busy) {
      return;
    }
    final result = await showAppleDialog<_AddFirewallRuleInput>(
      context: context,
      builder: (_) => FirewallAddRuleDialog(backend: status.backend),
    );
    if (result == null || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.addFirewallRule(
          widget.session,
          status: status,
          mode: result.mode,
          action: result.action,
          port: result.port,
          protocol: result.protocol,
          service: result.service,
          sourceIp: result.sourceIp,
        ),
      );
      await _refresh();
      _showMessage('防火墙规则已添加');
    } on _FirewallCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteRule(FirewallRule rule) async {
    final status = _status;
    if (status == null || _busy) return;
    final touchesSsh = rule.touchesSshPort(status.sshPort);
    final sshPortsText = status.sshPort == 22 ? '22' : '22 / ${status.sshPort}';
    final confirmed = await showAppleDialog<bool>(
      context: context,
      builder: (ctx) => AppleAlertDialog(
        icon: Icon(
          touchesSsh ? Icons.warning_amber_rounded : Icons.delete_outline,
        ),
        destructive: true,
        title: LText(touchesSsh ? '高危警告：正在删除 SSH 相关规则' : '删除防火墙规则'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LText(
              touchesSsh
                  ? '该规则涉及 SSH 端口（$sshPortsText），删除后可能立即导致 SSH 断连且无法重新登录。确认仍要删除吗？'
                  : '确认删除该防火墙规则吗？',
            ),
            const SizedBox(height: 6),
            Text(
              _ruleSummary(rule),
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
            key: const ValueKey('firewall-confirm-delete'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const LText('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await _withSudo(
        () => widget.service.deleteFirewallRule(
          widget.session,
          status: status,
          rule: rule,
        ),
      );
      await _refresh();
      _showMessage('防火墙规则已删除');
    } on _FirewallCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showMessage(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: LText(msg)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final scheme = Theme.of(context).colorScheme;
    if (_loading && status == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && status == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.shield_outlined, size: 48),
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
    if (status == null || status.backend == FirewallBackend.none) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.shield_outlined, size: 48),
              const SizedBox(height: 12),
              const LText(
                '当前服务器未安装 ufw 或 firewalld 防火墙工具',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _refresh,
                icon: const Icon(Icons.refresh),
                label: const LText('重新检测'),
              ),
            ],
          ),
        ),
      );
    }

    final backendLabel =
        status.backend == FirewallBackend.ufw ? 'UFW' : 'firewalld';
    return Column(
      children: [
        if (_loading || _busy) const LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        status.active
                            ? Icons.verified_user_outlined
                            : Icons.gpp_maybe_outlined,
                        color: status.active ? Colors.green : Colors.orange,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        backendLabel,
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: (status.active ? Colors.green : Colors.orange)
                              .withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: LText(
                          status.active ? '已启用' : '未启用',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: status.active
                                ? Colors.green
                                : Colors.orange.shade800,
                          ),
                        ),
                      ),
                      const Spacer(),
                      Switch.adaptive(
                        key: const ValueKey('firewall-enable-toggle'),
                        value: status.active,
                        onChanged: _busy ? null : _toggleFirewall,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      if (status.defaultIncoming.isNotEmpty)
                        LText(
                          '默认策略：${status.defaultIncoming}${status.defaultOutgoing.isNotEmpty ? ' / ${status.defaultOutgoing}' : ''}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (status.activeZone.isNotEmpty)
                        LText(
                          '活动 Zone：${status.activeZone}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('firewall-add-rule-button'),
                        onPressed: _busy ? null : _addRule,
                        icon: const Icon(Icons.add, size: 18),
                        label: const LText('新增规则'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _reloadFirewall,
                        icon: const Icon(Icons.sync, size: 16),
                        label: const LText('重载'),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: localized('刷新'),
                        onPressed: _loading ? null : _refresh,
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: status.rules.isEmpty
              ? const Center(child: LText('暂无防火墙规则'))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                  itemCount: status.rules.length,
                  itemBuilder: (context, index) {
                    final rule = status.rules[index];
                    final isSsh = rule.touchesSshPort(status.sshPort);
                    final actionColor = switch (rule.action) {
                      FirewallAction.allow => Colors.green,
                      FirewallAction.deny => scheme.error,
                      FirewallAction.reject => Colors.orange,
                    };
                    final actionText = switch (rule.action) {
                      FirewallAction.allow => '允许',
                      FirewallAction.deny => '拒绝',
                      FirewallAction.reject => '拦截',
                    };
                    return Card(
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      child: ListTile(
                        dense: true,
                        leading: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: actionColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: LText(
                            actionText,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: actionColor,
                            ),
                          ),
                        ),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _ruleSummary(rule),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            if (isSsh)
                              Tooltip(
                                message: localized('SSH 关键端口规则'),
                                child: Icon(
                                  Icons.vpn_key_outlined,
                                  size: 16,
                                  color: scheme.primary,
                                ),
                              ),
                          ],
                        ),
                        subtitle: rule.source != null && rule.source!.isNotEmpty
                            ? LText('来源：${rule.source}')
                            : (rule.raw.isNotEmpty
                                ? Text(
                                    rule.raw,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  )
                                : null),
                        trailing: IconButton(
                          key: ValueKey('firewall-delete-${rule.id}'),
                          tooltip: localized('删除'),
                          onPressed: _busy ? null : () => _deleteRule(rule),
                          icon: Icon(
                            Icons.delete_outline,
                            color: scheme.error,
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _ruleSummary(FirewallRule rule) {
    if (rule.service != null && rule.service!.isNotEmpty) {
      final svcLabel = localized('服务');
      return '$svcLabel: ${rule.service}';
    }
    if (rule.port != null && rule.port!.isNotEmpty) {
      return rule.protocol == 'any'
          ? rule.port!
          : '${rule.port}/${rule.protocol}';
    }
    if (rule.source != null && rule.source!.isNotEmpty) {
      return rule.source!;
    }
    return rule.raw;
  }
}

class _AddFirewallRuleInput {
  const _AddFirewallRuleInput({
    required this.mode,
    required this.action,
    this.port,
    this.protocol = 'tcp',
    this.service,
    this.sourceIp,
  });

  final FirewallRuleMode mode;
  final FirewallAction action;
  final String? port;
  final String protocol;
  final String? service;
  final String? sourceIp;
}

class FirewallAddRuleDialog extends StatefulWidget {
  const FirewallAddRuleDialog({super.key, required this.backend});

  final FirewallBackend backend;

  @override
  State<FirewallAddRuleDialog> createState() => _FirewallAddRuleDialogState();
}

class _FirewallAddRuleDialogState extends State<FirewallAddRuleDialog> {
  final TextEditingController _port = TextEditingController();
  final TextEditingController _service = TextEditingController();
  final TextEditingController _sourceIp = TextEditingController();

  FirewallRuleMode _mode = FirewallRuleMode.port;
  FirewallAction _action = FirewallAction.allow;
  String _protocol = 'tcp';
  String? _errorText;

  @override
  void dispose() {
    _port.dispose();
    _service.dispose();
    _sourceIp.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      SystemManagementService.buildAddFirewallRuleCommand(
        backend: widget.backend,
        mode: _mode,
        action: _action,
        port: _port.text,
        protocol: _protocol,
        service: _service.text,
        sourceIp: _sourceIp.text,
      );
      Navigator.pop(
        context,
        _AddFirewallRuleInput(
          mode: _mode,
          action: _action,
          port: _port.text.trim(),
          protocol: _protocol,
          service: _service.text.trim(),
          sourceIp: _sourceIp.text.trim(),
        ),
      );
    } on FormatException catch (e) {
      setState(() => _errorText = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => AppleAlertDialog(
        maxWidth: 440,
        icon: const Icon(Icons.add_moderator_outlined),
        title: const LText('新增防火墙规则'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppleSegmentedControl<FirewallRuleMode>(
                segments: const [
                  (FirewallRuleMode.port, '端口'),
                  (FirewallRuleMode.service, '服务名'),
                  (FirewallRuleMode.source, '来源 IP'),
                ],
                value: _mode,
                onChanged: (v) => setState(() {
                  _mode = v;
                  _errorText = null;
                }),
              ),
              const SizedBox(height: 12),
              AppleSegmentedControl<FirewallAction>(
                segments: const [
                  (FirewallAction.allow, '允许'),
                  (FirewallAction.deny, '拒绝'),
                  (FirewallAction.reject, '拦截'),
                ],
                value: _action,
                onChanged: (v) => setState(() => _action = v),
              ),
              const SizedBox(height: 12),
              if (_mode == FirewallRuleMode.port) ...[
                TextField(
                  key: const ValueKey('firewall-port-field'),
                  controller: _port,
                  decoration: LInputDecoration(
                    labelText: '端口或范围',
                    hintText: '8080 或 8000:8100',
                    errorText: _errorText,
                  ),
                ),
                const SizedBox(height: 10),
                AppleSegmentedControl<String>(
                  segments: const [
                    ('tcp', 'TCP'),
                    ('udp', 'UDP'),
                    (_allProtocolsKey, '全部'),
                  ],
                  value: _protocol,
                  onChanged: (v) => setState(() => _protocol = v),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _sourceIp,
                  decoration: LInputDecoration(
                    labelText: '限制来源 IP（可选）',
                    hintText: '192.168.1.0/24',
                  ),
                ),
              ] else if (_mode == FirewallRuleMode.service)
                TextField(
                  key: const ValueKey('firewall-service-field'),
                  controller: _service,
                  decoration: LInputDecoration(
                    labelText: '服务名称',
                    hintText: 'http / https / ssh',
                    errorText: _errorText,
                  ),
                )
              else
                TextField(
                  key: const ValueKey('firewall-source-field'),
                  controller: _sourceIp,
                  decoration: LInputDecoration(
                    labelText: '来源 IP 或 CIDR',
                    hintText: '10.0.0.0/8',
                    errorText: _errorText,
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
            key: const ValueKey('firewall-save-rule-button'),
            onPressed: _submit,
            child: const LText('添加'),
          ),
        ],
      );
}

class _FirewallCancelled implements Exception {
  const _FirewallCancelled();
}

const _allProtocolsKey = 'any';
