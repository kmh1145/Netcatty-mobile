import 'dart:async';
import 'dart:io';

import '../../domain/models/host.dart';
import 'host_auth_resolver.dart';
import 'ssh_service.dart';

enum HostProbeStatus { idle, probing, online, unreachable, proxied }

class HostProbeResult {
  const HostProbeResult({
    required this.status,
    this.latencyMs,
    this.checkedAt,
    this.note,
  });

  final HostProbeStatus status;
  final int? latencyMs;
  final DateTime? checkedAt;
  final String? note;
}

typedef TcpSocketConnector = Future<void> Function(
  String host,
  int port,
  Duration timeout,
);

Future<void> defaultTcpSocketConnector(
  String host,
  int port,
  Duration timeout,
) async {
  final socket = await Socket.connect(host, port, timeout: timeout);
  socket.destroy();
}

/// Performs lightweight TCP handshake RTT measurements without establishing
/// an SSH handshake. Hosts configured behind jump hosts or proxies are marked
/// as [HostProbeStatus.proxied] instead of sending misleading direct probes.
class HostProbeService {
  const HostProbeService({
    this.connector = defaultTcpSocketConnector,
  });

  final TcpSocketConnector connector;

  Future<HostProbeResult> probeHost(
    HostProfile host, {
    List<Map<String, dynamic>> groupConfigs = const [],
    List<ProxyProfile> proxyProfiles = const [],
    List<SshKeyProfile> keys = const [],
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    final resolved = resolveHostAuth(
      host,
      groupConfigs: groupConfigs,
      proxyProfiles: proxyProfiles,
      keys: keys,
    ).effectiveHost;

    final now = DateTime.now();
    if (resolved.hostChainIds.isNotEmpty) {
      return HostProbeResult(
        status: HostProbeStatus.proxied,
        checkedAt: now,
        note: 'jump',
      );
    }
    final hasProxyConfig = resolved.proxyConfig != null &&
        resolved.proxyConfig!.host.isNotEmpty &&
        resolved.proxyConfig!.port > 0;
    if (hasProxyConfig || (resolved.proxyProfileId ?? '').isNotEmpty) {
      return HostProbeResult(
        status: HostProbeStatus.proxied,
        checkedAt: now,
        note: 'proxy',
      );
    }
    if (resolved.protocol == HostProtocol.mosh) {
      return HostProbeResult(
        status: HostProbeStatus.proxied,
        checkedAt: now,
        note: 'mosh',
      );
    }

    final target = bareHostname(resolved.hostname);
    final port = resolved.port > 0 ? resolved.port : 22;
    if (target.isEmpty) {
      return HostProbeResult(
        status: HostProbeStatus.unreachable,
        checkedAt: now,
      );
    }

    final sw = Stopwatch()..start();
    try {
      await connector(target, port, timeout).timeout(timeout);
      sw.stop();
      return HostProbeResult(
        status: HostProbeStatus.online,
        latencyMs: sw.elapsedMilliseconds.clamp(1, 999999),
        checkedAt: DateTime.now(),
      );
    } on Object {
      sw.stop();
      return HostProbeResult(
        status: HostProbeStatus.unreachable,
        checkedAt: DateTime.now(),
      );
    }
  }
}
