import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../infrastructure/ssh/server_network_service.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';
import 'process_widgets.dart' show formatProcessBytes;

String formatRate(double bytesPerSecond) =>
    '${formatProcessBytes(bytesPerSecond.round())}/s';

String formatEndpoint(String address, int port) =>
    address.contains(':') ? '[$address]:$port' : '$address:$port';

/// Port group title: `:443 · xray` for a service here; `→ 1.2.3.4:443` (or
/// `→ :443` for several targets) for connections this host opened.
String portGroupTitle(NetworkGroup group) {
  final owner = group.processes.isEmpty ? '' : ' · ${group.processes.first}';
  if (group.inbound) return ':${group.port}$owner';
  final target = group.peers.length == 1
      ? formatEndpoint(group.peers.first, group.port!)
      : ':${group.port}';
  return '→ $target$owner';
}

/// Copies a remote address with haptic feedback and a short note.
void copyAddress(BuildContext context, String address) {
  Clipboard.setData(ClipboardData(text: address));
  HapticFeedback.selectionClick();
  final copied = localized('已复制');
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text('$copied $address'),
      duration: const Duration(seconds: 2),
    ));
}

class _Rates extends StatelessWidget {
  const _Rates({required this.rx, required this.tx, required this.live});

  final double rx;
  final double tx;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    const figures = [FontFeature.tabularFigures()];
    if (!live) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text('↓ ${formatRate(rx)}',
            style: const TextStyle(
                fontWeight: FontWeight.w600, fontFeatures: figures)),
        Text('↑ ${formatRate(tx)}',
            style: small?.copyWith(fontFeatures: figures)),
      ],
    );
  }
}

/// One row for a port or remote-address group.
class NetworkGroupTile extends StatelessWidget {
  const NetworkGroupTile({
    super.key,
    required this.group,
    required this.byPort,
    required this.liveRates,
    this.onTap,
  });

  final NetworkGroup group;
  final bool byPort;
  final bool liveRates;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final count = group.connections.length;
    final connectionsLabel = localized('连接数');
    // Outbound port groups list where connections go, not where they come from.
    final peersLabel =
        byPort && !group.inbound ? localized('目标') : localized('来源');
    final portsLabel = localized('端口');
    final ports = (group.ports.toList()..sort()).take(4).join(', ');
    final subtitle = byPort
        ? '$connectionsLabel $count · $peersLabel ${group.peers.length}'
        : '$connectionsLabel $count · $portsLabel $ports'
            '${group.processes.isEmpty ? '' : ' · ${group.processes.join(', ')}'}';
    return InkWell(
      key: ValueKey('network-group-${group.key}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              byPort
                  ? (group.inbound ? Icons.login : Icons.logout)
                  : Icons.public,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    byPort ? portGroupTitle(group) : group.key,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _Rates(rx: group.rxRate, tx: group.txRate, live: liveRates),
          ],
        ),
      ),
    );
  }
}

class TcpConnectionTile extends StatelessWidget {
  const TcpConnectionTile({
    super.key,
    required this.connection,
    required this.liveRates,
  });

  final TcpConnection connection;
  final bool liveRates;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final remote =
        formatEndpoint(connection.remoteAddress, connection.remotePort);
    final direction = connection.inbound
        ? '$remote → :${connection.localPort}'
        : ':${connection.localPort} → $remote';
    return InkWell(
      onLongPress: () => copyAddress(context, connection.remoteAddress),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    direction,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  if (connection.process.isNotEmpty)
                    Text(connection.process, style: small),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _Rates(
              rx: connection.rxRate,
              tx: connection.txRate,
              live: liveRates,
            ),
          ],
        ),
      ),
    );
  }
}

/// Connections of one group, with a copy button for remote addresses.
Future<void> showNetworkGroup(
  BuildContext context,
  NetworkMonitor monitor,
  NetworkGroup group, {
  required bool byPort,
}) =>
    showAppleBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _NetworkGroupSheet(
        monitor: monitor,
        groupKey: group.key,
        byPort: byPort,
      ),
    );

class _NetworkGroupSheet extends StatefulWidget {
  const _NetworkGroupSheet({
    required this.monitor,
    required this.groupKey,
    required this.byPort,
  });

  final NetworkMonitor monitor;
  final String groupKey;
  final bool byPort;

  @override
  State<_NetworkGroupSheet> createState() => _NetworkGroupSheetState();
}

class _NetworkGroupSheetState extends State<_NetworkGroupSheet> {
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

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.monitor.snapshot;
    final groups = snapshot == null
        ? const <NetworkGroup>[]
        : widget.byPort
            ? snapshot.byPort()
            : snapshot.byRemote();
    NetworkGroup? group;
    for (final item in groups) {
      if (item.key == widget.groupKey) group = item;
    }
    final theme = Theme.of(context);
    final live = snapshot?.liveRates ?? false;
    final title = group == null
        ? widget.groupKey
        : widget.byPort
            ? portGroupTitle(group)
            : group.key;
    final connections = [...?group?.connections]
      ..sort((a, b) => b.totalRate.compareTo(a.totalRate));
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.95,
      builder: (context, controller) => ListView(
        controller: controller,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleLarge,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (!widget.byPort)
                  IconButton(
                    key: const ValueKey('network-copy-address'),
                    tooltip: localized('复制 IP'),
                    icon: const Icon(Icons.copy),
                    onPressed: () => copyAddress(context, widget.groupKey),
                  ),
              ],
            ),
          ),
          if (group != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: _Rates(rx: group.rxRate, tx: group.txRate, live: live),
            ),
          if (group == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: LText('这些连接已经断开')),
            )
          else
            for (final connection in connections)
              TcpConnectionTile(connection: connection, liveRates: live),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: LText(
              '长按一条连接可复制对端 IP',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// Busiest ports and remote addresses, for the monitor sheet's network card.
class NetworkTop extends StatelessWidget {
  const NetworkTop({
    super.key,
    required this.monitor,
    required this.onShowAll,
  });

  final NetworkMonitor monitor;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final snapshot = monitor.snapshot;
    final error = monitor.error;
    const bold = TextStyle(fontWeight: FontWeight.w600);
    if (snapshot == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: error == null
            ? const Center(
                child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : LText('无法读取网络连接\n$error'),
      );
    }
    if (snapshot.unsupported) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: LText('服务器没有 ss 命令（iproute2），无法读取连接详情'),
      );
    }
    final ports = snapshot.byPort().take(5).toList();
    final remotes = snapshot.byRemote().take(5).toList();
    return Column(
      key: const ValueKey('network-top'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Row(
          children: [
            Expanded(
              child: LText(
                snapshot.liveRates ? '吞吐最高的端口' : '连接最多的端口',
                style: bold,
              ),
            ),
            TextButton(
              key: const ValueKey('show-all-connections'),
              onPressed: onShowAll,
              child: const LText('全部连接'),
            ),
          ],
        ),
        if (ports.isEmpty) const LText('没有已建立的 TCP 连接'),
        for (final group in ports)
          NetworkGroupTile(
            group: group,
            byPort: true,
            liveRates: snapshot.liveRates,
            onTap: () =>
                showNetworkGroup(context, monitor, group, byPort: true),
          ),
        if (remotes.isNotEmpty) ...[
          const SizedBox(height: 10),
          LText(
            snapshot.liveRates ? '吞吐最高的来源 IP' : '连接最多的来源 IP',
            style: bold,
          ),
          for (final group in remotes)
            NetworkGroupTile(
              group: group,
              byPort: false,
              liveRates: snapshot.liveRates,
              onTap: () =>
                  showNetworkGroup(context, monitor, group, byPort: false),
            ),
        ],
        if (!snapshot.liveRates)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: LText(
              '这台服务器的 ss 不提供每条连接的字节数，只能按连接数排序',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}
