import 'package:flutter/material.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';

import '../../../domain/models/host.dart';
import '../../../infrastructure/ssh/ssh_service.dart';
import '../../../infrastructure/ssh/system_management_service.dart';
import 'caddy_manager_panel.dart';
import 'cron_manager_panel.dart';
import 'docker_manager_panel.dart';
import 'firewall_manager_panel.dart';
import '../../screens/process_list_screen.dart';
import 'service_manager_panel.dart';
import 'ssh_manager_panel.dart';
import 'tmux_manager_panel.dart';

class SystemManagementSheet extends StatefulWidget {
  const SystemManagementSheet({
    super.key,
    required this.session,
    required this.snippets,
    required this.onOpenTerminal,
    required this.onOpenSftp,
    this.onAskAi,
  });

  final ActiveTerminalSession session;
  final List<CommandSnippet> snippets;
  final Future<void> Function(String label, String command) onOpenTerminal;
  final ValueChanged<String> onOpenSftp;
  final void Function(String label, String content, String prompt)? onAskAi;

  @override
  State<SystemManagementSheet> createState() => _SystemManagementSheetState();
}

class _SystemManagementSheetState extends State<SystemManagementSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _service = SystemManagementService();

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 8, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _runInteractive(String label, String command) async {
    Navigator.of(context).pop();
    await widget.onOpenTerminal(label, command);
  }

  void _openSftp(String filePath) {
    Navigator.of(context).pop();
    widget.onOpenSftp(filePath);
  }

  void _askAi(String label, String content, String prompt) {
    final cb = widget.onAskAi;
    if (cb == null) return;
    Navigator.of(context).pop();
    cb(label, content, prompt);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FractionallySizedBox(
      heightFactor: .94,
      child: Material(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: colors.onSurfaceVariant.withValues(alpha: .35),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            ListTile(
              leading: CircleAvatar(
                backgroundColor: colors.primaryContainer,
                foregroundColor: colors.onPrimaryContainer,
                child: const Icon(Icons.admin_panel_settings_outlined),
              ),
              title: const LText('系统管理'),
              subtitle: LText(
                '${widget.session.host.username}@${widget.session.host.hostname}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: localized('关闭'),
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ),
            TabBar(
              controller: _tabs,
              isScrollable: true,
              tabAlignment: TabAlignment.center,
              tabs: [
                const Tab(icon: Icon(Icons.account_tree_outlined), text: '进程'),
                const Tab(
                    icon: Icon(Icons.view_in_ar_outlined), text: 'Docker'),
                const Tab(
                  icon: Icon(Icons.miscellaneous_services_outlined),
                  text: '服务',
                ),
                const Tab(icon: Icon(Icons.language_outlined), text: 'Caddy'),
                const Tab(icon: Icon(Icons.terminal_outlined), text: 'tmux'),
                Tab(
                  icon: const Icon(Icons.schedule_outlined),
                  text: localized('定时任务'),
                ),
                Tab(
                  icon: const Icon(Icons.shield_outlined),
                  text: localized('防火墙'),
                ),
                const Tab(
                  icon: Icon(Icons.vpn_key_outlined),
                  text: 'SSH',
                ),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  // Same live-CPU process view as the performance monitor.
                  ProcessListView(session: widget.session),
                  DockerManagerPanel(
                    session: widget.session,
                    service: _service,
                    onOpenTerminal: _runInteractive,
                    onOpenConfig: _openSftp,
                    onAskAi: widget.onAskAi == null ? null : _askAi,
                  ),
                  ServiceManagerPanel(
                    session: widget.session,
                    service: _service,
                    onAskAi: widget.onAskAi == null ? null : _askAi,
                  ),
                  CaddyManagerPanel(
                    session: widget.session,
                    service: _service,
                  ),
                  TmuxManagerPanel(
                    session: widget.session,
                    service: _service,
                    snippets: widget.snippets,
                    onOpenTerminal: _runInteractive,
                  ),
                  CronManagerPanel(
                    session: widget.session,
                    service: _service,
                  ),
                  FirewallManagerPanel(
                    session: widget.session,
                    service: _service,
                  ),
                  SshManagerPanel(
                    session: widget.session,
                    service: _service,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
