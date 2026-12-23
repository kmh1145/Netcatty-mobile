import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import 'ssh_service.dart';

/// One established TCP connection on the remote host.
class TcpConnection {
  const TcpConnection({
    required this.localAddress,
    required this.localPort,
    required this.remoteAddress,
    required this.remotePort,
    required this.process,
    required this.inbound,
    required this.rxRate,
    required this.txRate,
  });

  final String localAddress;
  final int localPort;
  final String remoteAddress;
  final int remotePort;

  /// Owning process from `ss -p`, empty when unknown (other users' sockets
  /// without root).
  final String process;

  /// True when the local port is a listening port (someone connected to a
  /// service here); false for connections this host opened.
  final bool inbound;

  /// Bytes per second over the last interval.
  final double rxRate;
  final double txRate;

  double get totalRate => rxRate + txRate;

  /// The service port: the local port for inbound connections, the remote
  /// one for outbound connections.
  int get servicePort => inbound ? localPort : remotePort;
}

/// Connections grouped by service port or by remote address.
class NetworkGroup {
  NetworkGroup(this.key, {this.port, this.address, required this.inbound});

  final String key;
  final int? port;
  final String? address;
  final bool inbound;
  final connections = <TcpConnection>[];
  final processes = <String>{};
  final peers = <String>{};
  final ports = <int>{};
  double rxRate = 0;
  double txRate = 0;

  double get totalRate => rxRate + txRate;

  void add(TcpConnection connection) {
    connections.add(connection);
    rxRate += connection.rxRate;
    txRate += connection.txRate;
    if (connection.process.isNotEmpty) processes.add(connection.process);
    peers.add(connection.remoteAddress);
    ports.add(connection.servicePort);
  }
}

class NetworkSnapshot {
  const NetworkSnapshot({
    required this.connections,
    required this.listening,
    required this.sampledAt,
    required this.liveRates,
    this.unsupported = false,
  });

  final List<TcpConnection> connections;

  /// Listening TCP ports and their process (empty string when unknown).
  final Map<int, String> listening;
  final DateTime sampledAt;

  /// False when `ss` reports no byte counters (old kernels): only counts.
  final bool liveRates;

  /// The host has no `ss` (iproute2).
  final bool unsupported;

  static int Function(NetworkGroup, NetworkGroup) _order(bool byCount) =>
      (a, b) {
        final rate = b.totalRate.compareTo(a.totalRate);
        final count = b.connections.length.compareTo(a.connections.length);
        if (byCount) return count != 0 ? count : rate;
        return rate != 0 ? rate : count;
      };

  double get rxRate =>
      connections.fold(0.0, (sum, connection) => sum + connection.rxRate);
  double get txRate =>
      connections.fold(0.0, (sum, connection) => sum + connection.txRate);
  int get inboundCount =>
      connections.where((connection) => connection.inbound).length;

  /// Inbound connections per local service port, outbound per remote port;
  /// busiest first, or most connections first with [byCount].
  List<NetworkGroup> byPort({bool byCount = false}) {
    final groups = <String, NetworkGroup>{};
    for (final connection in connections) {
      final key =
          '${connection.inbound ? 'in' : 'out'}:${connection.servicePort}';
      final group = groups.putIfAbsent(
        key,
        () => NetworkGroup(
          key,
          port: connection.servicePort,
          inbound: connection.inbound,
        ),
      );
      group.add(connection);
      if (connection.inbound) {
        final owner = listening[connection.localPort] ?? '';
        if (owner.isNotEmpty) group.processes.add(owner);
      }
    }
    return groups.values.toList()..sort(_order(byCount));
  }

  List<NetworkGroup> byRemote({bool byCount = false}) {
    final groups = <String, NetworkGroup>{};
    for (final connection in connections) {
      groups
          .putIfAbsent(
            connection.remoteAddress,
            () => NetworkGroup(
              connection.remoteAddress,
              address: connection.remoteAddress,
              inbound: connection.inbound,
            ),
          )
          .add(connection);
    }
    return groups.values.toList()..sort(_order(byCount));
  }

  /// The same sample limited to [test], for search and direction filters.
  NetworkSnapshot where(bool Function(TcpConnection connection) test) =>
      NetworkSnapshot(
        connections: connections.where(test).toList(growable: false),
        listening: listening,
        sampledAt: sampledAt,
        liveRates: liveRates,
        unsupported: unsupported,
      );
}

/// Live TCP connection table for one session; samples only while watched.
class NetworkMonitor extends ChangeNotifier {
  NetworkMonitor(this.session, {ServerNetworkService? service})
      : service = service ?? ServerNetworkService();

  final ActiveTerminalSession session;
  final ServerNetworkService service;
  NetworkSnapshot? snapshot;
  Object? error;
  bool polling = false;
  bool _stopped = false;
  bool _paused = false;
  Timer? _timer;

  static const interval = Duration(seconds: 3);

  /// Busy proxies can hold thousands of connections; sample them less often.
  Duration get _nextInterval {
    final count = snapshot?.connections.length ?? 0;
    if (count > 3000) return const Duration(seconds: 15);
    if (count > 1000) return const Duration(seconds: 8);
    return interval;
  }

  void setPaused(bool paused) {
    if (_paused == paused || _stopped) return;
    _paused = paused;
    if (paused) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (hasListeners && !polling) {
      unawaited(refresh());
    }
  }

  @override
  void addListener(VoidCallback listener) {
    final wasWatched = hasListeners;
    super.addListener(listener);
    if (!wasWatched && !_stopped && !_paused) {
      _timer?.cancel();
      _timer = null;
      unawaited(refresh());
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> refresh() async {
    if (_stopped || _paused || polling) return;
    if (!session.connected) {
      stop();
      return;
    }
    polling = true;
    try {
      final value = await service.poll(session);
      if (_stopped) return;
      snapshot = value;
      error = null;
    } catch (e) {
      if (!_stopped) error = e;
    } finally {
      polling = false;
      if (!_stopped) {
        notifyListeners();
        _timer?.cancel();
        _timer = hasListeners && !_paused
            ? Timer(_nextInterval, () => unawaited(refresh()))
            : null;
      }
    }
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

class ServerNetworkService {
  final _previous = <String, (int, int)>{};
  DateTime? _previousAt;

  static const _baselineMaxAge = Duration(seconds: 15);

  Future<NetworkSnapshot> poll(ActiveTerminalSession session) async {
    final client = session.sshClient;
    if (client == null) throw UnsupportedError('网络连接仅支持 SSH 连接');
    final previous = _previousAt;
    final baseline = previous == null ||
        DateTime.now().difference(previous) > _baselineMaxAge;
    final raw = await _execute(client, networkCommand(baseline: baseline));
    return parse(raw);
  }

  static String networkCommand({required bool baseline}) =>
      _networkScript.replaceFirst(
        '__BASELINE__',
        baseline ? 'conns 0; sleep 1' : ':',
      );

  /// Splits `addr:port`, `[v6]:port` and `addr%iface:port`; maps
  /// IPv4-mapped IPv6 addresses back to IPv4.
  static (String, int)? splitEndpoint(String text) {
    final colon = text.lastIndexOf(':');
    if (colon <= 0) return null;
    final port = int.tryParse(text.substring(colon + 1));
    if (port == null) return null;
    var host = text.substring(0, colon);
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    final zone = host.indexOf('%');
    if (zone > 0) host = host.substring(0, zone);
    if (host.startsWith('::ffff:') && host.contains('.')) {
      host = host.substring(7);
    }
    return (host, port);
  }

  NetworkSnapshot parse(String raw, {DateTime? sampledAt}) {
    final now = sampledAt ?? DateTime.now();
    final current = <String, (int, int)>{};
    final baseline = <String, (int, int)>{};
    final rows = <(String, String, String, String)>[];
    final listening = <int, String>{};
    var hasBaseline = false;
    var countersSeen = false;
    for (final line in const LineSplitter().convert(raw)) {
      if (line.startsWith('NOSS=')) {
        return NetworkSnapshot(
          connections: const [],
          listening: const {},
          sampledAt: now,
          liveRates: false,
          unsupported: true,
        );
      }
      final parts = line.split(' ');
      if (parts.first == 'L' && parts.length >= 3) {
        final endpoint = splitEndpoint(parts[1]);
        if (endpoint == null) continue;
        final process = parts.sublist(2).join(' ');
        final existing = listening[endpoint.$2];
        if (existing == null || existing.isEmpty) {
          listening[endpoint.$2] = process == '-' ? '' : process;
        }
        continue;
      }
      if ((parts.first == 'C' || parts.first == 'C0') && parts.length >= 6) {
        final key = '${parts[1]}|${parts[2]}';
        final sent = int.tryParse(parts[3]);
        final received = int.tryParse(parts[4]);
        if (parts.first == 'C0') {
          hasBaseline = true;
          if (sent != null && received != null) {
            baseline[key] = (sent, received);
          }
          continue;
        }
        if (sent != null && received != null) {
          countersSeen = true;
          current[key] = (sent, received);
        }
        rows.add((parts[1], parts[2], key, parts.sublist(5).join(' ')));
      }
    }

    final previous = hasBaseline ? baseline : Map.of(_previous);
    final previousAt = _previousAt;
    final seconds = hasBaseline
        ? 1.0
        : previousAt == null
            ? 0.0
            : now.difference(previousAt).inMilliseconds / 1000;
    _previous
      ..clear()
      ..addAll(current);
    _previousAt = now;

    final connections = <TcpConnection>[];
    for (final (local, remote, key, process) in rows) {
      final localEndpoint = splitEndpoint(local);
      final remoteEndpoint = splitEndpoint(remote);
      if (localEndpoint == null || remoteEndpoint == null) continue;
      var rx = 0.0;
      var tx = 0.0;
      final before = previous[key];
      final after = current[key];
      if (seconds > 0 && before != null && after != null) {
        tx = ((after.$1 - before.$1) / seconds)
            .clamp(0, double.infinity)
            .toDouble();
        rx = ((after.$2 - before.$2) / seconds)
            .clamp(0, double.infinity)
            .toDouble();
      }
      connections.add(TcpConnection(
        localAddress: localEndpoint.$1,
        localPort: localEndpoint.$2,
        remoteAddress: remoteEndpoint.$1,
        remotePort: remoteEndpoint.$2,
        process: process == '-' ? '' : process,
        inbound: listening.containsKey(localEndpoint.$2),
        rxRate: rx,
        txRate: tx,
      ));
    }
    return NetworkSnapshot(
      connections: connections,
      listening: listening,
      sampledAt: now,
      liveRates: countersSeen && (hasBaseline || previousAt != null),
    );
  }

  static Future<String> _execute(SSHClient client, String command) async {
    final process = await client.execute(command);
    const decoder = Utf8Decoder(allowMalformed: true);
    final stdout = decoder.bind(process.stdout).join();
    final stderr = decoder.bind(process.stderr).join();
    try {
      final values = await Future.wait<String>([stdout, stderr])
          .timeout(const Duration(seconds: 15));
      await process.done.timeout(const Duration(seconds: 2));
      final output = values[0];
      final failed = process.exitCode != null && process.exitCode != 0;
      if (failed && output.isEmpty) {
        final error = values[1].trim();
        throw StateError(error.isEmpty ? '远程命令失败' : error);
      }
      return output;
    } on TimeoutException {
      process.close();
      throw TimeoutException('读取网络连接超时');
    }
  }
}

/// `C`/`C0 local peer bytes_sent bytes_received process` per established
/// TCP socket (`-` when unknown), and `L local process` per listening port.
/// `ss -i` prints counters on an indented line after each socket.
const _networkScript = r'''LC_ALL=C sh -c '
if ! command -v ss >/dev/null 2>&1; then echo "NOSS=1"; exit 0; fi
conns() {
  ss -Htnpi state established 2>/dev/null | awk -v tag="$1" "
    /^[ \t]/ {
      if (k != \"\") {
        s=\"-\"; r=\"-\"
        if (match(\$0, /bytes_sent:[0-9]+/)) s=substr(\$0, RSTART+11, RLENGTH-11)
        else if (match(\$0, /bytes_acked:[0-9]+/)) s=substr(\$0, RSTART+12, RLENGTH-12)
        if (match(\$0, /bytes_received:[0-9]+/)) r=substr(\$0, RSTART+15, RLENGTH-15)
        print \"C\" tag \" \" k \" \" s \" \" r \" \" p
        k=\"\"
      }
      next
    }
    {
      if (k != \"\") print \"C\" tag \" \" k \" - - \" p
      a=\"\"; b=\"\"; k=\"\"; p=\"-\"
      for (i=1; i<=NF; i++) if (\$i ~ /:[0-9]+\$/) { if (a == \"\") a=\$i; else if (b == \"\") b=\$i }
      if (a != \"\" && b != \"\") k=a \" \" b
      if (match(\$0, /users:\\(\\(\"[^\"]*\"/)) p=substr(\$0, RSTART+9, RLENGTH-10)
    }
    END { if (k != \"\") print \"C\" tag \" \" k \" - - \" p }"
}
__BASELINE__
conns ""
ss -Htlnp 2>/dev/null | awk "{
  p=\"-\"
  if (match(\$0, /users:\\(\\(\"[^\"]*\"/)) p=substr(\$0, RSTART+9, RLENGTH-10)
  for (i=1; i<=NF; i++) if (\$i ~ /:[0-9]+\$/) { print \"L \" \$i \" \" p; break }
}"
'
''';
