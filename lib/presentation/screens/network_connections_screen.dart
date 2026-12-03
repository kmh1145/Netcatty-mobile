import 'package:flutter/material.dart';

import '../../infrastructure/ssh/server_network_service.dart';
import '../../infrastructure/ssh/ssh_service.dart';
import '../localization/localized_widgets.dart';
import '../widgets/network_widgets.dart';

/// All TCP connections of a session, by port, by remote address, or one by
/// one, with live throughput.
class NetworkConnectionsScreen extends StatefulWidget {
  const NetworkConnectionsScreen({super.key, required this.session});

  final ActiveTerminalSession session;

  @override
  State<NetworkConnectionsScreen> createState() =>
      _NetworkConnectionsScreenState();
}

class _NetworkConnectionsScreenState extends State<NetworkConnectionsScreen> {
  late final NetworkMonitor monitor =
      widget.session.networkMonitor ??= NetworkMonitor(widget.session);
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

  bool _matches(TcpConnection connection) {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return true;
    return connection.remoteAddress.toLowerCase().contains(query) ||
        connection.localAddress.toLowerCase().contains(query) ||
        '${connection.localPort}' == query ||
        '${connection.remotePort}' == query ||
        connection.process.toLowerCase().contains(query);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snapshot = monitor.snapshot;
    final error = monitor.error;
    final host = widget.session.host.label.trim().isEmpty
        ? widget.session.host.hostname
        : widget.session.host.label;
    final filtered = snapshot == null
        ? null
        : NetworkSnapshot(
            connections: snapshot.connections.where(_matches).toList(),
            listening: snapshot.listening,
            sampledAt: snapshot.sampledAt,
            liveRates: snapshot.liveRates,
          );
    final live = snapshot?.liveRates ?? false;
    final connectionsLabel = localized('TCP 连接');
    final listeningLabel = localized('监听端口');
    Widget body(Widget Function(NetworkSnapshot snapshot) builder) {
      if (snapshot == null) {
        return error == null
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: LText(
                    '无法读取网络连接\n$error',
                    textAlign: TextAlign.center,
                  ),
                ),
              );
      }
      if (snapshot.unsupported) {
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: LText('服务器没有 ss 命令（iproute2），无法读取连接详情'),
          ),
        );
      }
      return RefreshIndicator(
        onRefresh: monitor.refresh,
        child: builder(filtered!),
      );
    }

    Widget empty() => ListView(
          children: const [
            SizedBox(height: 80),
            Center(child: LText('没有匹配的连接')),
          ],
        );

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const LText('网络连接'),
              Text(host, style: theme.textTheme.bodySmall),
            ],
          ),
          bottom: TabBar(
            tabs: [
              Tab(text: localized('端口')),
              Tab(text: localized('来源 IP')),
              Tab(text: localized('连接明细')),
            ],
          ),
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                key: const ValueKey('network-search'),
                onChanged: (value) => setState(() => _query = value),
                autocorrect: false,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  hintText: localized('搜索 IP、端口或进程'),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            if (snapshot != null && !snapshot.unsupported)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$connectionsLabel ${snapshot.connections.length} · '
                        '$listeningLabel ${snapshot.listening.length}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    if (!live)
                      LText('只能显示连接数', style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                children: [
                  body((value) {
                    final groups = value.byPort();
                    if (groups.isEmpty) return empty();
                    return ListView.builder(
                      key: const ValueKey('network-ports'),
                      itemCount: groups.length,
                      itemBuilder: (context, index) => NetworkGroupTile(
                        group: groups[index],
                        byPort: true,
                        liveRates: live,
                        onTap: () => showNetworkGroup(
                          context,
                          monitor,
                          groups[index],
                          byPort: true,
                        ),
                      ),
                    );
                  }),
                  body((value) {
                    final groups = value.byRemote();
                    if (groups.isEmpty) return empty();
                    return ListView.builder(
                      key: const ValueKey('network-remotes'),
                      itemCount: groups.length,
                      itemBuilder: (context, index) => NetworkGroupTile(
                        group: groups[index],
                        byPort: false,
                        liveRates: live,
                        onTap: () => showNetworkGroup(
                          context,
                          monitor,
                          groups[index],
                          byPort: false,
                        ),
                      ),
                    );
                  }),
                  body((value) {
                    final connections = [...value.connections]
                      ..sort((a, b) => b.totalRate.compareTo(a.totalRate));
                    if (connections.isEmpty) return empty();
                    return ListView.builder(
                      key: const ValueKey('network-connections'),
                      itemCount: connections.length,
                      itemBuilder: (context, index) => TcpConnectionTile(
                        connection: connections[index],
                        liveRates: live,
                      ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
