import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/ssh/server_network_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/presentation/screens/network_connections_screen.dart';
import 'package:xterm2/xterm.dart';

/// Real output of the sampling script (with its 1 s baseline) run against
/// recorded `ss -Htnpi` / `ss -Htlnp` output: an SSH session, a proxied
/// IPv4-mapped connection on 443, an outbound connection without byte
/// counters and a link-local IPv6 session.
const _sample = '''
C0 10.0.0.5:22 1.2.3.4:51234 100000 5000 sshd
C0 [::ffff:10.0.0.5]:443 [::ffff:5.6.7.8]:60000 7000 900000 xray
C0 10.0.0.5:40000 9.9.9.9:443 - - -
C0 [fe80::1%eth0]:22 [fe80::2%eth0]:50000 - - sshd
C 10.0.0.5:22 1.2.3.4:51234 200000 10000 sshd
C [::ffff:10.0.0.5]:443 [::ffff:5.6.7.8]:60000 14000 1800000 xray
C 10.0.0.5:40000 9.9.9.9:443 - - -
C [fe80::1%eth0]:22 [fe80::2%eth0]:50000 - - sshd
L 0.0.0.0:22 sshd
L *:443 xray
L [::]:22 sshd
''';

TcpConnection _to(NetworkSnapshot snapshot, String remote) =>
    snapshot.connections.singleWhere((c) => c.remoteAddress == remote);

void main() {
  test('endpoints: IPv4, bracketed IPv6, mapped IPv4 and zones', () {
    expect(ServerNetworkService.splitEndpoint('10.0.0.5:22'), ('10.0.0.5', 22));
    expect(ServerNetworkService.splitEndpoint('[::ffff:5.6.7.8]:60000'),
        ('5.6.7.8', 60000));
    expect(ServerNetworkService.splitEndpoint('[2001:db8::1]:443'),
        ('2001:db8::1', 443));
    expect(ServerNetworkService.splitEndpoint('[fe80::1%eth0]:22'),
        ('fe80::1', 22));
    expect(ServerNetworkService.splitEndpoint('*:443'), ('*', 443));
    expect(ServerNetworkService.splitEndpoint('0.0.0.0:*'), isNull);
  });

  test('rates come from per-connection byte counters over the baseline', () {
    final snapshot = ServerNetworkService().parse(_sample);
    expect(snapshot.liveRates, isTrue);
    expect(snapshot.connections, hasLength(4));
    final ssh = _to(snapshot, '1.2.3.4');
    expect(ssh.inbound, isTrue);
    expect(ssh.localPort, 22);
    expect(ssh.process, 'sshd');
    expect(ssh.txRate, 100000);
    expect(ssh.rxRate, 5000);
    final proxy = _to(snapshot, '5.6.7.8');
    expect(proxy.localPort, 443);
    expect(proxy.inbound, isTrue);
    expect(proxy.rxRate, 900000);
    expect(proxy.txRate, 7000);
    final outbound = _to(snapshot, '9.9.9.9');
    expect(outbound.inbound, isFalse);
    expect(outbound.servicePort, 443);
    expect(outbound.totalRate, 0);
    expect(snapshot.listening[443], 'xray');
    expect(snapshot.listening[22], 'sshd');
  });

  test('groups by service port and by remote address, busiest first', () {
    final snapshot = ServerNetworkService().parse(_sample);
    final ports = snapshot.byPort();
    expect(ports.first.port, 443);
    expect(ports.first.inbound, isTrue);
    expect(ports.first.processes, {'xray'});
    final ssh = ports.firstWhere((g) => g.inbound && g.port == 22);
    expect(ssh.connections, hasLength(2));
    expect(ssh.peers, {'1.2.3.4', 'fe80::2'});
    final outbound = ports.firstWhere((g) => !g.inbound);
    expect(outbound.port, 443);
    final remotes = snapshot.byRemote();
    expect(remotes.first.key, '5.6.7.8');
    expect(remotes.map((g) => g.key),
        containsAll(['1.2.3.4', '9.9.9.9', 'fe80::2']));
  });

  test('later samples use the previous counters; no ss is reported', () {
    final service = ServerNetworkService();
    final start = DateTime(2026, 1, 1, 12);
    service.parse('C 10.0.0.5:22 1.2.3.4:5 1000 2000 sshd\nL 0.0.0.0:22 sshd',
        sampledAt: start);
    final next = service.parse(
      'C 10.0.0.5:22 1.2.3.4:5 4000 8000 sshd\nL 0.0.0.0:22 sshd',
      sampledAt: start.add(const Duration(seconds: 3)),
    );
    expect(next.liveRates, isTrue);
    expect(next.connections.single.txRate, 1000);
    expect(next.connections.single.rxRate, 2000);
    expect(ServerNetworkService().parse('NOSS=1').unsupported, isTrue);
    expect(ServerNetworkService.networkCommand(baseline: true),
        contains('conns 0; sleep 1'));
  });

  testWidgets('connections page lists ports, remote IPs and searches',
      (tester) async {
    final session = ActiveTerminalSession(
      id: 'net',
      host: HostProfile({'id': 'net', 'label': 'Demo'}),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
    final monitor = NetworkMonitor(session);
    monitor.snapshot = monitor.service.parse(_sample);
    monitor.stop();
    session.networkMonitor = monitor;
    await tester.pumpWidget(
      MaterialApp(home: NetworkConnectionsScreen(session: session)),
    );
    await tester.pump();
    expect(find.text(':443 · xray'), findsOneWidget);
    expect(find.text(':22 · sshd'), findsOneWidget);
    // One target: the outbound group names it.
    expect(find.text('→ 9.9.9.9:443'), findsOneWidget);

    await tester.tap(find.text('来源 IP'));
    await tester.pumpAndSettle();
    expect(find.text('5.6.7.8'), findsOneWidget);
    expect(find.text('1.2.3.4'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('network-search')), '5.6.7');
    await tester.pump();
    expect(find.text('5.6.7.8'), findsOneWidget);
    expect(find.text('1.2.3.4'), findsNothing);

    await tester.tap(find.text('5.6.7.8'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('network-copy-address')), findsOneWidget);
    expect(find.textContaining('5.6.7.8:60000'), findsOneWidget);
  });

  testWidgets('NetworkMonitor.setPaused stops and resumes polling',
      (tester) async {
    final session = ActiveTerminalSession(
      id: 'net-pause',
      host: HostProfile({'id': 'net-pause', 'label': 'NetPause'}),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
    final service = _FakeNetworkService();
    final monitor = NetworkMonitor(session, service: service);
    void listener() {}
    monitor.addListener(listener);
    await tester.pump();
    expect(service.polls, 1);

    monitor.setPaused(true);
    await tester.pump(NetworkMonitor.interval * 3);
    expect(service.polls, 1);

    monitor.setPaused(false);
    await tester.pump();
    expect(service.polls, 2);

    monitor.removeListener(listener);
    monitor.dispose();
    await session.close();
  });
}

class _FakeNetworkService extends ServerNetworkService {
  int polls = 0;

  @override
  Future<NetworkSnapshot> poll(ActiveTerminalSession session) async {
    polls++;
    return parse(_sample);
  }
}
