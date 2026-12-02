import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/models/server_process.dart';
import '../../infrastructure/ssh/server_process_service.dart';
import '../localization/localized_widgets.dart';

/// Which figure a process row puts first.
enum ProcessEmphasis { cpu, memory }

String formatProcessBytes(int value) {
  if (value < 1024) return '$value B';
  if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KB';
  if (value < 1024 * 1024 * 1024) {
    return '${(value / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(value / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

String formatProcessPercent(double value) =>
    '${value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1)}%';

String formatProcessDuration(int? seconds) {
  if (seconds == null) return '—';
  final days = seconds ~/ 86400;
  final hours = (seconds % 86400) ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final rest = seconds % 60;
  if (days > 0) return '$days 天 $hours 小时';
  if (hours > 0) return '$hours 小时 $minutes 分钟';
  if (minutes > 0) return '$minutes 分钟 $rest 秒';
  return '$rest 秒';
}

String processStatusLabel(ProcessStatus status) => switch (status) {
      ProcessStatus.running => '运行中',
      ProcessStatus.sleeping => '休眠',
      ProcessStatus.diskSleep => '等待 I/O',
      ProcessStatus.stopped => '已暂停',
      ProcessStatus.zombie => '僵尸进程',
      ProcessStatus.idle => '空闲',
      ProcessStatus.other => '其他',
    };

Color processStatusColor(ProcessStatus status, ColorScheme colors) =>
    switch (status) {
      ProcessStatus.running => const Color(0xFF2FA866),
      ProcessStatus.diskSleep => const Color(0xFFD98A1E),
      ProcessStatus.stopped => const Color(0xFFD98A1E),
      ProcessStatus.zombie => colors.error,
      _ => colors.outline,
    };

class ProcessTile extends StatelessWidget {
  const ProcessTile({
    super.key,
    required this.process,
    required this.emphasis,
    this.onTap,
    this.showCommand = false,
  });

  final ServerProcess process;
  final ProcessEmphasis emphasis;
  final VoidCallback? onTap;
  final bool showCommand;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final small = theme.textTheme.bodySmall;
    final primary = emphasis == ProcessEmphasis.cpu
        ? formatProcessPercent(process.cpuPercent)
        : formatProcessBytes(process.rssBytes);
    final secondary = emphasis == ProcessEmphasis.cpu
        ? formatProcessBytes(process.rssBytes)
        : 'CPU ${formatProcessPercent(process.cpuPercent)}';
    final owner = process.user.isEmpty ? '—' : process.user;
    return InkWell(
      key: ValueKey('process-${process.pid}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: processStatusColor(process.status, colors),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    process.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (showCommand && process.command != process.name)
                    Text(
                      process.command,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: small?.copyWith(fontFamily: 'monospace'),
                    ),
                  Text(
                    '$owner · PID ${process.pid}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  primary,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  secondary,
                  style: small?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Top processes for the CPU or memory details of the monitor sheet.
class TopProcesses extends StatelessWidget {
  const TopProcesses({
    super.key,
    required this.monitor,
    required this.emphasis,
    required this.onShowAll,
  });

  final ProcessMonitor monitor;
  final ProcessEmphasis emphasis;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final snapshot = monitor.snapshot;
    final error = monitor.error;
    final title = emphasis == ProcessEmphasis.cpu
        ? 'CPU 占用最高的进程'
        : '内存占用最高的进程';
    final top = snapshot == null
        ? const <ServerProcess>[]
        : emphasis == ProcessEmphasis.cpu
            ? snapshot.topByCpu()
            : snapshot.topByMemory();
    return Column(
      key: ValueKey('top-processes-${emphasis.name}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Row(
          children: [
            Expanded(
              child: LText(
                title,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            TextButton(
              key: ValueKey('show-all-processes-${emphasis.name}'),
              onPressed: onShowAll,
              child: const LText('全部进程'),
            ),
          ],
        ),
        if (snapshot == null && error == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (snapshot == null)
          LText('无法读取进程列表\n$error')
        else ...[
          for (final process in top)
            ProcessTile(
              process: process,
              emphasis: emphasis,
              onTap: () => showProcessDetails(context, monitor, process.pid),
            ),
          if (emphasis == ProcessEmphasis.cpu && !snapshot.liveCpu)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LText(
                'CPU 为进程启动以来的平均占用',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ],
    );
  }
}

Future<void> showProcessDetails(
  BuildContext context,
  ProcessMonitor monitor,
  int pid,
) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => ProcessDetailSheet(monitor: monitor, pid: pid),
    );

class ProcessDetailSheet extends StatefulWidget {
  const ProcessDetailSheet({
    super.key,
    required this.monitor,
    required this.pid,
  });

  final ProcessMonitor monitor;
  final int pid;

  @override
  State<ProcessDetailSheet> createState() => _ProcessDetailSheetState();
}

class _ProcessDetailSheetState extends State<ProcessDetailSheet> {
  ServerProcess? _last;
  bool _busy = false;

  /// Result of the last action, shown inside the sheet (a snack bar would
  /// sit behind it).
  (String, bool)? _message;

  @override
  void initState() {
    super.initState();
    widget.monitor.addListener(_changed);
  }

  @override
  void dispose() {
    widget.monitor.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  ServerProcess? get _current {
    for (final process in widget.monitor.snapshot?.processes ?? const []) {
      if (process.pid == widget.pid) return process;
    }
    return null;
  }

  Future<void> _send(ServerProcess process, ProcessSignal signal) async {
    final confirm = switch (signal) {
      ProcessSignal.term => (
          '结束进程？',
          '会发送 TERM 信号，进程可以先保存数据再退出。',
          false,
        ),
      ProcessSignal.kill => (
          '强制结束进程？',
          '会发送 KILL 信号立即终止进程，未保存的数据会丢失。',
          true,
        ),
      ProcessSignal.stop => (
          '暂停进程？',
          '进程会停止运行，直到你点“继续”。暂停 SSH、数据库等服务可能导致连接中断。',
          false,
        ),
      ProcessSignal.cont => null,
    };
    if (confirm != null) {
      final (title, body, destructive) = confirm;
      final ok = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: LText(title),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${process.name} · PID ${process.pid}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  LText(body),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const LText('取消'),
                ),
                FilledButton(
                  key: const ValueKey('process-confirm'),
                  style: destructive
                      ? FilledButton.styleFrom(
                          backgroundColor: Theme.of(context).colorScheme.error,
                          foregroundColor:
                              Theme.of(context).colorScheme.onError,
                        )
                      : null,
                  onPressed: () => Navigator.pop(context, true),
                  child: const LText('确定'),
                ),
              ],
            ),
          ) ??
          false;
      if (!ok || !mounted) return;
    }
    final sent = localized('已发送信号');
    await _run(
      () => widget.monitor.signal(process.pid, signal),
      '$sent ${signal.name}',
    );
  }

  Future<void> _renice(ServerProcess process) async {
    var value = (process.nice ?? 0).toDouble();
    final chosen = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const LText('调整优先级'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'nice ${value.round()}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Slider(
                key: const ValueKey('process-nice'),
                min: -20,
                max: 19,
                divisions: 39,
                value: value,
                label: '${value.round()}',
                onChanged: (next) => setDialogState(() => value = next),
              ),
              const LText('数值越小优先级越高；调高优先级（负数）需要 root 或免密 sudo。'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const LText('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, value.round()),
              child: const LText('应用'),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    await _run(
      () => widget.monitor.renice(process.pid, chosen),
      localized('已调整优先级'),
    );
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    (String, bool) result;
    try {
      await action();
      result = (success, false);
    } catch (error) {
      final failed = localized('操作失败');
      result = ('$failed: ${_errorText(error)}', true);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _message = result;
      });
    }
  }

  static String _errorText(Object error) {
    final text = error is StateError ? error.message : '$error';
    return text.trim();
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    if (current != null) _last = current;
    final process = current ?? _last;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (process == null) {
      return const SizedBox(
        height: 200,
        child: Center(child: LText('进程已退出')),
      );
    }
    final exited = current == null;
    final status = process.status;
    final canSignal = !exited &&
        !process.kernelThread &&
        status != ProcessStatus.zombie &&
        !_busy;
    final details = <(String, String)>[
      ('PPID', '${process.ppid}'),
      ('用户', process.user.isEmpty ? '—' : process.user),
      ('运行时长', formatProcessDuration(process.elapsedSeconds)),
      ('优先级', process.nice == null ? '—' : 'nice ${process.nice}'),
      ('物理内存', formatProcessBytes(process.rssBytes)),
      ('虚拟内存', formatProcessBytes(process.vszBytes)),
      ('状态码', process.state),
    ];
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: exited
                        ? colors.outline
                        : processStatusColor(status, colors),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    process.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: 8),
                LText(
                  exited ? '已退出' : processStatusLabel(status),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: exited
                        ? colors.outline
                        : processStatusColor(status, colors),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text('PID ${process.pid}', style: theme.textTheme.bodySmall),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SelectableText(
                      process.command,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(fontFamily: 'monospace'),
                    ),
                  ),
                  IconButton(
                    tooltip: localized('复制命令'),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: process.command)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            _bar(context, 'CPU', process.cpuPercent,
                formatProcessPercent(process.cpuPercent)),
            _bar(
              context,
              '内存',
              process.memPercent,
              '${formatProcessBytes(process.rssBytes)} · ${formatProcessPercent(process.memPercent)}',
            ),
            const SizedBox(height: 8),
            for (final (label, value) in details)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: LText(label, style: theme.textTheme.bodySmall),
                    ),
                    Expanded(child: LText(value)),
                  ],
                ),
              ),
            const SizedBox(height: 14),
            if (_message case (final text, final failed))
              Padding(
                key: const ValueKey('process-message'),
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  text,
                  style: TextStyle(
                    color: failed ? colors.error : colors.primary,
                  ),
                ),
              ),
            if (process.kernelThread)
              const LText('内核线程由系统管理，不能在这里操作。')
            else if (status == ProcessStatus.zombie)
              const LText('僵尸进程已经退出，只等父进程（PPID）回收，发送信号没有作用。')
            else if (!exited)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (status == ProcessStatus.stopped)
                    FilledButton.tonalIcon(
                      key: const ValueKey('process-cont'),
                      onPressed: canSignal
                          ? () => _send(process, ProcessSignal.cont)
                          : null,
                      icon: const Icon(Icons.play_arrow),
                      label: const LText('继续'),
                    )
                  else
                    FilledButton.tonalIcon(
                      key: const ValueKey('process-stop'),
                      onPressed: canSignal
                          ? () => _send(process, ProcessSignal.stop)
                          : null,
                      icon: const Icon(Icons.pause),
                      label: const LText('暂停'),
                    ),
                  FilledButton.tonalIcon(
                    key: const ValueKey('process-renice'),
                    onPressed: canSignal ? () => _renice(process) : null,
                    icon: const Icon(Icons.speed),
                    label: const LText('优先级'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('process-term'),
                    onPressed: canSignal
                        ? () => _send(process, ProcessSignal.term)
                        : null,
                    icon: const Icon(Icons.stop_circle_outlined),
                    label: const LText('结束'),
                  ),
                  FilledButton.icon(
                    key: const ValueKey('process-kill'),
                    style: FilledButton.styleFrom(
                      backgroundColor: colors.error,
                      foregroundColor: colors.onError,
                    ),
                    onPressed: canSignal
                        ? () => _send(process, ProcessSignal.kill)
                        : null,
                    icon: const Icon(Icons.dangerous_outlined),
                    label: const LText('强制结束'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _bar(BuildContext context, String label, double percent, String value) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                LText(label),
                const Spacer(),
                Text(value),
              ],
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: (percent / 100).clamp(0.0, 1.0)),
          ],
        ),
      );
}
