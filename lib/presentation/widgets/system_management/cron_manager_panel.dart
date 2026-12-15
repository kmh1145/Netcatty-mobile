import 'package:flutter/material.dart';

import '../../../domain/models/system_management.dart';
import '../../../infrastructure/ssh/ssh_service.dart';
import '../../../infrastructure/ssh/system_management_service.dart';
import '../apple_controls.dart';
import '../../localization/localized_widgets.dart';
import 'sudo_password_dialog.dart';

class CronManagerPanel extends StatefulWidget {
  const CronManagerPanel({
    super.key,
    required this.session,
    required this.service,
  });

  final ActiveTerminalSession session;
  final SystemManagementService service;

  @override
  State<CronManagerPanel> createState() => _CronManagerPanelState();
}

class _CronManagerPanelState extends State<CronManagerPanel> {
  final TextEditingController _search = TextEditingController();
  final Set<String> _busyIds = <String>{};

  CronScope _scope = CronScope.user;
  List<CronJob> _jobs = const [];
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _search.addListener(_rebuild);
    _refresh();
  }

  @override
  void dispose() {
    _search
      ..removeListener(_rebuild)
      ..dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  Future<T> _withSudo<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on CronSudoPasswordRequired catch (error) {
      if (!mounted) throw const _CronCancelled();
      final pw = await showSystemSudoPasswordDialog(
        context,
        message: error.message,
      );
      if (pw == null) throw const _CronCancelled();
      widget.service.setCronSudoPassword(widget.session, pw);
      return action();
    }
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    try {
      final jobs = await _withSudo(
        () => widget.service.listCronJobs(widget.session, scope: _scope),
      );
      if (!mounted) return;
      setState(() {
        _jobs = jobs;
        _error = null;
      });
    } on _CronCancelled {
      // User dismissed sudo dialog.
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<CronJob> get _visibleJobs {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return _jobs;
    return _jobs
        .where(
          (job) =>
              job.command.toLowerCase().contains(query) ||
              job.schedule.toLowerCase().contains(query) ||
              job.sourceFile.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  Future<void> _openEditor([CronJob? existing]) async {
    final result = await showAppleDialog<_CronFormResult>(
      context: context,
      builder: (_) => CronJobEditDialog(existing: existing),
    );
    if (result == null || !mounted) return;
    final key = existing?.id ?? '__new__';
    setState(() => _busyIds.add(key));
    try {
      final updated = await _withSudo(
        () => widget.service.upsertUserCronJob(
          widget.session,
          existing: existing,
          schedule: result.schedule,
          command: result.command,
          enabled: result.enabled,
        ),
      );
      if (!mounted) return;
      setState(() => _jobs = updated);
      _showMessage(existing == null ? '已添加定时任务' : '已更新定时任务');
    } on _CronCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busyIds.remove(key));
    }
  }

  Future<void> _toggleJob(CronJob job, bool enabled) async {
    if (!job.isUserEditable) return;
    setState(() => _busyIds.add(job.id));
    try {
      final updated = await _withSudo(
        () => widget.service.toggleUserCronJob(widget.session, job, enabled),
      );
      if (!mounted) return;
      setState(() => _jobs = updated);
    } on _CronCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busyIds.remove(job.id));
    }
  }

  Future<void> _deleteJob(CronJob job) async {
    if (!job.isUserEditable) return;
    final confirmed = await showAppleDialog<bool>(
      context: context,
      builder: (ctx) => AppleAlertDialog(
        icon: const Icon(Icons.delete_outline),
        destructive: true,
        title: const LText('删除定时任务'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const LText('确认删除以下定时任务吗？'),
            const SizedBox(height: 6),
            Text(
              '${job.schedule} ${job.command}',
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
            onPressed: () => Navigator.pop(ctx, true),
            child: const LText('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyIds.add(job.id));
    try {
      final updated = await _withSudo(
        () => widget.service.deleteUserCronJob(widget.session, job),
      );
      if (!mounted) return;
      setState(() => _jobs = updated);
      _showMessage('已删除定时任务');
    } on _CronCancelled {
      // Cancelled.
    } catch (error) {
      _showMessage('$error');
    } finally {
      if (mounted) setState(() => _busyIds.remove(job.id));
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: LText(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final english = Localizations.localeOf(context).languageCode != 'zh';
    final visible = _visibleJobs;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: AppleSegmentedControl<CronScope>(
                      segments: const [
                        (CronScope.user, '用户 Crontab'),
                        (CronScope.system, '系统 Cron'),
                      ],
                      value: _scope,
                      onChanged: (next) {
                        setState(() => _scope = next);
                        _refresh();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: localized('刷新'),
                    onPressed: _loading ? null : _refresh,
                    icon: const Icon(Icons.refresh),
                  ),
                  if (_scope == CronScope.user)
                    FilledButton.icon(
                      key: const ValueKey('cron-add-button'),
                      onPressed: _loading ? null : () => _openEditor(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const LText('新增任务'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _search,
                decoration: LInputDecoration(
                  hintText: '搜索 Cron 任务或调度表达式',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: _error != null && _jobs.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.schedule_outlined, size: 48),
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
                )
              : visible.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: LText(
                          _jobs.isEmpty
                              ? (_scope == CronScope.user
                                  ? '当前用户暂无 Crontab 定时任务，可点击“新增任务”创建'
                                  : '未在 /etc/crontab 或 /etc/cron.d 中发现系统任务')
                              : '没有匹配的 Cron 任务',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final job = visible[index];
                        final busy = _busyIds.contains(job.id);
                        final description = describeCronSchedule(
                          job.schedule,
                          english: english,
                        );
                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        description,
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleSmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                              color: job.enabled
                                                  ? null
                                                  : scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                    if (!job.isUserEditable)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: scheme.surfaceContainerHighest,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          job.user != null
                                              ? '${job.user} · ${job.sourceFile}'
                                              : job.sourceFile,
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall,
                                        ),
                                      )
                                    else
                                      Switch.adaptive(
                                        value: job.enabled,
                                        onChanged: busy
                                            ? null
                                            : (v) => _toggleJob(job, v),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    job.schedule,
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                SelectableText(
                                  job.command,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                    color: job.enabled
                                        ? scheme.onSurface
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                                if (job.isUserEditable) ...[
                                  const SizedBox(height: 4),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      TextButton.icon(
                                        onPressed: busy
                                            ? null
                                            : () => _openEditor(job),
                                        icon: const Icon(
                                          Icons.edit_outlined,
                                          size: 16,
                                        ),
                                        label: const LText('编辑'),
                                      ),
                                      TextButton.icon(
                                        onPressed:
                                            busy ? null : () => _deleteJob(job),
                                        icon: Icon(
                                          Icons.delete_outline,
                                          size: 16,
                                          color: scheme.error,
                                        ),
                                        label: LText(
                                          '删除',
                                          style: TextStyle(color: scheme.error),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}

class _CronFormResult {
  const _CronFormResult({
    required this.schedule,
    required this.command,
    required this.enabled,
  });

  final String schedule;
  final String command;
  final bool enabled;
}

class CronJobEditDialog extends StatefulWidget {
  const CronJobEditDialog({super.key, this.existing});

  final CronJob? existing;

  @override
  State<CronJobEditDialog> createState() => _CronJobEditDialogState();
}

class _CronJobEditDialogState extends State<CronJobEditDialog> {
  late final TextEditingController _schedule = TextEditingController(
    text: widget.existing?.schedule ?? '0 3 * * *',
  );
  late final TextEditingController _command = TextEditingController(
    text: widget.existing?.command ?? '',
  );
  late bool _enabled = widget.existing?.enabled ?? true;
  String? _scheduleError;
  String? _commandError;

  static const _presets = <(String, String)>[
    ('每分钟', '* * * * *'),
    ('每 5 分钟', '*/5 * * * *'),
    ('每小时', '0 * * * *'),
    ('每天 03:00', '0 3 * * *'),
    ('每周日 02:00', '0 2 * * 0'),
    ('开机启动', '@reboot'),
  ];

  @override
  void initState() {
    super.initState();
    _schedule.addListener(() {
      if (mounted) {
        setState(() {
          _scheduleError = validateCronExpression(_schedule.text);
        });
      }
    });
  }

  @override
  void dispose() {
    _schedule.dispose();
    _command.dispose();
    super.dispose();
  }

  void _submit() {
    final sErr = validateCronExpression(_schedule.text);
    String? cErr;
    try {
      SystemManagementService.validateCronCommand(_command.text);
    } on FormatException catch (e) {
      cErr = e.message;
    }
    if (sErr != null || cErr != null) {
      setState(() {
        _scheduleError = sErr;
        _commandError = cErr;
      });
      return;
    }
    Navigator.pop(
      context,
      _CronFormResult(
        schedule: _schedule.text.trim(),
        command: _command.text.trim(),
        enabled: _enabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final english = Localizations.localeOf(context).languageCode != 'zh';
    final preview = _scheduleError == null
        ? describeCronSchedule(_schedule.text, english: english)
        : null;
    return AppleAlertDialog(
      maxWidth: 440,
      icon: const Icon(Icons.schedule),
      title: LText(widget.existing == null ? '新增 Cron 任务' : '编辑 Cron 任务'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('cron-schedule-field'),
              controller: _schedule,
              decoration: LInputDecoration(
                labelText: '调度表达式',
                hintText: '0 3 * * *',
                errorText: _scheduleError,
                helperText: preview,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (label, expr) in _presets)
                  ActionChip(
                    label: LText(label),
                    onPressed: () => _schedule.text = expr,
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('cron-command-field'),
              controller: _command,
              decoration: LInputDecoration(
                labelText: '执行命令',
                hintText: '/usr/local/bin/backup.sh',
                errorText: _commandError,
              ),
              onChanged: (_) {
                if (_commandError != null) setState(() => _commandError = null);
              },
            ),
            const SizedBox(height: 8),
            AppleSwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const LText('启用该任务'),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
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
          key: const ValueKey('cron-save-button'),
          onPressed: _submit,
          child: const LText('保存'),
        ),
      ],
    );
  }
}

class _CronCancelled implements Exception {
  const _CronCancelled();
}
