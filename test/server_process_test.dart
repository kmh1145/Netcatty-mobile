import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/server_process.dart';
import 'package:netcatty_mobile/infrastructure/ssh/server_process_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:netcatty_mobile/presentation/screens/process_list_screen.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:xterm2/xterm.dart';

const _first = '''
SELF=500
CORES=2
MEMKB=1000000
TOTAL0=1000
T0 1 100
T0 200 50
T0 300 10
TOTAL=1200
T 1 101
T 200 150
T 300 10
T 500 0
T 501 1
P     1     0 root     Ss    0.0  0.1  10000  160000   0 5-03:04:05 /sbin/init splash
P     2     0 root     S     0.0  0.0      0       0   0 5-03:04:05 [kthreadd]
P    20     2 root     I<    0.0  0.0      0       0 -20 5-03:04:05 [kworker/0:0H-events_highpri]
P   200     1 www-data R    45.0  2.5 250000  900000   0      01:02 /usr/bin/python3 /opt/app.py --port 80
P   300     1 mysql    Sl    1.0 30.0 300000 2000000   5   02:00:00 /usr/sbin/mysqld
P   500   499 root     S     0.0  0.0   1000    2000   0      00:01 sh -c sampler
P   501   500 root     R     0.0  0.0   1000    2000   0      00:00 ps -eo pid=
''';

ServerProcess _byPid(ProcessSnapshot snapshot, int pid) =>
    snapshot.processes.singleWhere((process) => process.pid == pid);

class _FakeService extends ServerProcessService {
  final sent = <String>[];
  int polls = 0;

  @override
  Future<ProcessSnapshot> poll(ActiveTerminalSession session) async {
    polls++;
    return parse(_first);
  }

  @override
  Future<void> signal(
    ActiveTerminalSession session,
    int pid,
    ProcessSignal signal,
  ) async {
    sent.add('$pid ${signal.name}');
  }
}

void main() {
  group('ServerProcessService.parse', () {
    test('measures CPU over the baseline second, per core like top', () {
      final snapshot = ServerProcessService().parse(_first);
      expect(snapshot.liveCpu, isTrue);
      // 200 jiffies over 2 cores = 100 per core.
      expect(_byPid(snapshot, 200).cpuPercent, closeTo(100, 0.01));
      expect(_byPid(snapshot, 1).cpuPercent, closeTo(1, 0.01));
      expect(_byPid(snapshot, 300).cpuPercent, 0);
    });

    test('reads memory, names, owners, nice and run time', () {
      final snapshot = ServerProcessService().parse(_first);
      final python = _byPid(snapshot, 200);
      expect(python.name, 'python3');
      expect(python.user, 'www-data');
      expect(python.command, '/usr/bin/python3 /opt/app.py --port 80');
      expect(python.rssBytes, 250000 * 1024);
      expect(python.memPercent, closeTo(25, 0.01));
      expect(python.elapsedSeconds, 62);
      expect(python.status, ProcessStatus.running);
      final init = _byPid(snapshot, 1);
      expect(init.name, 'init');
      expect(init.elapsedSeconds, 5 * 86400 + 3 * 3600 + 4 * 60 + 5);
      expect(_byPid(snapshot, 300).nice, 5);
      expect(_byPid(snapshot, 300).elapsedSeconds, 7200);
      expect(_byPid(snapshot, 20).nice, -20);
      expect(_byPid(snapshot, 20).status, ProcessStatus.idle);
    });

    test('hides the sampler itself and flags kernel threads', () {
      final snapshot = ServerProcessService().parse(_first);
      final pids = snapshot.processes.map((process) => process.pid).toSet();
      expect(pids, {1, 2, 20, 200, 300});
      expect(_byPid(snapshot, 2).kernelThread, isTrue);
      expect(_byPid(snapshot, 20).kernelThread, isTrue);
      expect(_byPid(snapshot, 20).name, 'kworker/0:0H-events_highpri');
      expect(_byPid(snapshot, 1).kernelThread, isFalse);
    });

    test('ranks top processes by CPU and by memory', () {
      final snapshot = ServerProcessService().parse(_first);
      expect(snapshot.topByCpu(2).map((process) => process.pid), [200, 1]);
      expect(snapshot.topByMemory(2).map((process) => process.pid), [300, 200]);
    });

    test('later samples use the previous ticks', () {
      final service = ServerProcessService();
      service.parse(_first);
      final next = service.parse('''
SELF=600
CORES=2
MEMKB=1000000
TOTAL=1400
T 200 170
T 300 110
P   200     1 www-data R    45.0  2.5 250000  900000   0      01:05 /usr/bin/python3 /opt/app.py
P   300     1 mysql    Sl    1.0 30.0 300000 2000000   0   02:00:03 /usr/sbin/mysqld
''');
      expect(_byPid(next, 200).cpuPercent, closeTo(20, 0.01));
      expect(_byPid(next, 300).cpuPercent, closeTo(100, 0.01));
    });

    test('falls back to /proc when ps has no -o (BusyBox)', () {
      final snapshot = ServerProcessService().parse('''
SELF=10
CORES=1
MEMKB=2000
PAGEKB=4
F 1 0 S 100 4096000 0 init
F 3 2 I 0 0 -20 kworker/u2:0 (events)
''');
      expect(snapshot.liveCpu, isFalse);
      final init = _byPid(snapshot, 1);
      expect(init.name, 'init');
      expect(init.user, '');
      expect(init.rssBytes, 400 * 1024);
      expect(init.memPercent, closeTo(20, 0.01));
      final worker = _byPid(snapshot, 3);
      expect(worker.kernelThread, isTrue);
      expect(worker.command, '[kworker/u2:0 (events)]');
    });

    test('takes a one-second baseline only when needed', () {
      expect(ServerProcessService.processCommand(baseline: true),
          contains('ticks 0; sleep 1'));
      expect(ServerProcessService.processCommand(baseline: false),
          isNot(contains('sleep 1')));
    });
  });

  test('names and run times come from ps output', () {
    expect(ServerProcess.nameFromCommand('sshd: root@pts/0'), 'sshd');
    expect(ServerProcess.nameFromCommand('/usr/sbin/nginx -g daemon on;'),
        'nginx');
    expect(ServerProcess.nameFromCommand('nginx: worker process'), 'nginx');
    expect(ServerProcess.nameFromCommand('[kworker/1:2]'), 'kworker/1:2');
    expect(ServerProcess.parseElapsed('59:59'), 3599);
    expect(ServerProcess.parseElapsed('bogus'), isNull);
  });

  testWidgets('process page searches, filters and kills after confirming',
      (tester) async {
    final session = ActiveTerminalSession(
      id: 'proc',
      host: HostProfile({'id': 'proc', 'label': 'Demo'}),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
    final service = _FakeService();
    final monitor = ProcessMonitor(session, service: service);
    monitor.snapshot = service.parse(_first);
    monitor.stop();
    session.processMonitor = monitor;
    await tester.pumpWidget(
      MaterialApp(home: ProcessListScreen(session: session)),
    );
    await tester.pump();

    expect(find.text('python3'), findsOneWidget);
    expect(find.text('mysqld'), findsOneWidget);
    // Sorted by CPU: python3 above mysqld.
    expect(
      tester.getTopLeft(find.text('python3')).dy,
      lessThan(tester.getTopLeft(find.text('mysqld')).dy),
    );
    // Kernel threads are hidden until asked for.
    expect(find.text('kthreadd'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('process-kernel')));
    await tester.pump();
    expect(find.text('kthreadd'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('process-sort-memory')));
    await tester.pump();
    expect(
      tester.getTopLeft(find.text('mysqld')).dy,
      lessThan(tester.getTopLeft(find.text('python3')).dy),
    );

    await tester.enterText(
        find.byKey(const ValueKey('process-search')), 'mysql');
    await tester.pump();
    expect(find.text('python3'), findsNothing);
    expect(find.text('mysqld'), findsOneWidget);

    await tester.tap(find.text('mysqld'));
    await tester.pumpAndSettle();
    expect(find.text('/usr/sbin/mysqld'), findsWidgets);
    await tester.ensureVisible(find.byKey(const ValueKey('process-kill')));
    await tester.tap(find.byKey(const ValueKey('process-kill')));
    await tester.pumpAndSettle();
    expect(service.sent, isEmpty);
    await tester.tap(find.byKey(const ValueKey('process-confirm')));
    await tester.pumpAndSettle();
    expect(service.sent, ['300 KILL']);
    expect(find.byKey(const ValueKey('process-message')), findsOneWidget);
  });

  testWidgets(
      'process screen title and hostname sit left-aligned by back button',
      (tester) async {
    NetcattyLocalizations.use('zh-CN');
    final session = ActiveTerminalSession(
      id: 'proc-align',
      host: HostProfile({'id': 'proc-align', 'label': 'Prod-Box'}),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
    final service = _FakeService();
    final monitor = ProcessMonitor(session, service: service);
    monitor.snapshot = service.parse(_first);
    monitor.stop();
    session.processMonitor = monitor;

    await tester.pumpWidget(
      MaterialApp(
        theme: NetcattyTheme.build(Brightness.dark, NetcattyTheme.defaultId),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ProcessListScreen(session: session),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.centerTitle, isFalse);

    final backRect = tester.getRect(find.byType(BackButton));
    final titleLeft = tester.getTopLeft(find.text('进程')).dx;
    final hostLeft = tester.getTopLeft(find.text('Prod-Box')).dx;
    expect(titleLeft, closeTo(hostLeft, 0.5));
    expect(titleLeft, greaterThanOrEqualTo(backRect.right - 1.0));
    expect(titleLeft, lessThan(120.0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('ProcessMonitor.setPaused stops and resumes polling',
      (tester) async {
    final session = ActiveTerminalSession(
      id: 'proc-pause',
      host: HostProfile({'id': 'proc-pause', 'label': 'PauseTest'}),
      terminal: Terminal(),
      verifyHostKey: (_, __, ___) async => true,
      keyboardInteractive: null,
    );
    final service = _FakeService();
    final monitor = ProcessMonitor(session, service: service);
    void listener() {}
    monitor.addListener(listener);
    await tester.pump();
    expect(service.polls, 1);

    monitor.setPaused(true);
    await tester.pump(ProcessMonitor.interval * 3);
    expect(service.polls, 1);

    monitor.setPaused(false);
    await tester.pump();
    expect(service.polls, 2);

    monitor.removeListener(listener);
    monitor.dispose();
    await session.close();
  });
}
