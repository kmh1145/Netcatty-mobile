import 'package:flutter/material.dart';

import '../../domain/models/server_process.dart';
import '../../infrastructure/ssh/server_process_service.dart';
import '../../infrastructure/ssh/ssh_service.dart';
import '../localization/localized_widgets.dart';
import '../widgets/process_widgets.dart';

enum ProcessSort { cpu, memory, pid, name, user }

/// Full-screen process manager, opened from the performance monitor.
class ProcessListScreen extends StatelessWidget {
  const ProcessListScreen({
    super.key,
    required this.session,
    this.initialSort = ProcessSort.cpu,
  });

  final ActiveTerminalSession session;
  final ProcessSort initialSort;

  @override
  Widget build(BuildContext context) {
    final host = session.host.label.trim().isEmpty
        ? session.host.hostname
        : session.host.label;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const LText('进程'),
            Text(host, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
      body: ProcessListView(session: session, initialSort: initialSort),
    );
  }
}

/// Process manager for one SSH session, modelled on the desktop System
/// Manager: search, sort, filter, and per-process actions. Also the
/// "进程" tab of the system management sheet.
class ProcessListView extends StatefulWidget {
  const ProcessListView({
    super.key,
    required this.session,
    this.initialSort = ProcessSort.cpu,
  });

  final ActiveTerminalSession session;
  final ProcessSort initialSort;

  @override
  State<ProcessListView> createState() => _ProcessListViewState();
}

class _ProcessListViewState extends State<ProcessListView> {
  late final ProcessMonitor monitor =
      widget.session.processMonitor ??= ProcessMonitor(widget.session);
  late ProcessSort _sort = widget.initialSort;
  bool _ascending = false;
  bool _runningOnly = false;
  bool _showKernel = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    monitor.addListener(_changed);
  }

  @override
  void dispose() {
    monitor.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _selectSort(ProcessSort sort) => setState(() {
        if (_sort == sort) {
          _ascending = !_ascending;
        } else {
          _sort = sort;
          // Numbers read best largest first, text alphabetically.
          _ascending = sort == ProcessSort.name || sort == ProcessSort.user;
        }
      });

  List<ServerProcess> _visible(List<ServerProcess> all) {
    final query = _query.trim().toLowerCase();
    final list = all.where((process) {
      if (!_showKernel && process.kernelThread) return false;
      if (_runningOnly && process.status != ProcessStatus.running) {
        return false;
      }
      if (query.isEmpty) return true;
      return '${process.pid}' == query ||
          '${process.ppid}' == query ||
          process.name.toLowerCase().contains(query) ||
          process.command.toLowerCase().contains(query) ||
          process.user.toLowerCase().contains(query);
    }).toList();
    int compare(ServerProcess a, ServerProcess b) => switch (_sort) {
          ProcessSort.cpu => a.cpuPercent.compareTo(b.cpuPercent),
          ProcessSort.memory => a.rssBytes.compareTo(b.rssBytes),
          ProcessSort.pid => a.pid.compareTo(b.pid),
          ProcessSort.name =>
            a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          ProcessSort.user =>
            a.user.toLowerCase().compareTo(b.user.toLowerCase()),
        };
    list.sort((a, b) {
      final primary = _ascending ? compare(a, b) : compare(b, a);
      return primary != 0 ? primary : a.pid.compareTo(b.pid);
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snapshot = monitor.snapshot;
    final error = monitor.error;
    final all = snapshot?.processes ?? const <ServerProcess>[];
    final visible = _visible(all);
    final running =
        all.where((process) => process.status == ProcessStatus.running).length;
    final emphasis = _sort == ProcessSort.memory
        ? ProcessEmphasis.memory
        : ProcessEmphasis.cpu;
    final sorts = <(ProcessSort, String)>[
      (ProcessSort.cpu, 'CPU'),
      (ProcessSort.memory, '内存'),
      (ProcessSort.pid, 'PID'),
      (ProcessSort.name, '名称'),
      (ProcessSort.user, '用户'),
    ];
    final totalLabel = localized('进程');
    final runningLabel = localized('运行中');
    return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: TextField(
              key: const ValueKey('process-search'),
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              autocorrect: false,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search),
                hintText: localized('搜索名称、命令、用户或 PID'),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final (sort, label) in sorts)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      key: ValueKey('process-sort-${sort.name}'),
                      label: Text(
                        '${localized(label)}${_sort == sort ? (_ascending ? ' ↑' : ' ↓') : ''}',
                      ),
                      selected: _sort == sort,
                      showCheckmark: false,
                      onSelected: (_) => _selectSort(sort),
                    ),
                  ),
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    key: const ValueKey('process-running-only'),
                    label: const LText('仅运行中'),
                    selected: _runningOnly,
                    onSelected: (value) => setState(() => _runningOnly = value),
                  ),
                ),
                FilterChip(
                  key: const ValueKey('process-kernel'),
                  label: const LText('内核线程'),
                  selected: _showKernel,
                  onSelected: (value) => setState(() => _showKernel = value),
                ),
              ],
            ),
          ),
          if (snapshot != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$totalLabel ${all.length} · $runningLabel $running',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  if (!snapshot.liveCpu)
                    LText(
                      'CPU 为启动以来平均值',
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: snapshot == null && error == null
                ? const Center(child: CircularProgressIndicator())
                : snapshot == null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: LText(
                            '无法读取进程列表\n$error',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: monitor.refresh,
                        child: visible.isEmpty
                            ? ListView(
                                children: const [
                                  SizedBox(height: 80),
                                  Center(child: LText('没有匹配的进程')),
                                ],
                              )
                            : ListView.builder(
                                key: const ValueKey('process-list'),
                                itemCount: visible.length,
                                itemBuilder: (context, index) => ProcessTile(
                                  process: visible[index],
                                  emphasis: emphasis,
                                  showCommand: true,
                                  onTap: () => showProcessDetails(
                                    context,
                                    monitor,
                                    visible[index].pid,
                                  ),
                                ),
                              ),
                      ),
          ),
        ],
    );
  }
}
