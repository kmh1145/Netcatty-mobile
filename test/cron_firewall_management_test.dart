import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/system_management.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/system_management_service.dart';
import 'package:netcatty_mobile/presentation/widgets/system_management/cron_manager_panel.dart';
import 'package:netcatty_mobile/presentation/widgets/system_management/firewall_manager_panel.dart';
import 'package:xterm2/xterm.dart';

void main() {
  group('Cron validation, descriptions & parsing', () {
    test('validates 5-field expressions and @macros cleanly', () {
      expect(validateCronExpression('0 3 * * *'), isNull);
      expect(validateCronExpression('*/15 8-18 * jan-dec mon-fri'), isNull);
      expect(validateCronExpression('@reboot'), isNull);
      expect(validateCronExpression('@daily'), isNull);

      expect(validateCronExpression(''), isNotNull);
      expect(validateCronExpression('65 3 * * *'), isNotNull);
      expect(validateCronExpression('0 3 * *'), isNotNull);
      expect(validateCronExpression('@bogus'), isNotNull);
      expect(validateCronExpression('0 3 * * *\nrm -rf /'), isNotNull);
    });

    test('produces readable Chinese and English schedule descriptions', () {
      expect(describeCronSchedule('0 3 * * *'), '每天 03:00');
      expect(
        describeCronSchedule('0 3 * * *', english: true),
        'Every day at 03:00',
      );
      expect(describeCronSchedule('*/5 * * * *'), '每 5 分钟');
      expect(
        describeCronSchedule('*/5 * * * *', english: true),
        'Every 5 minutes',
      );
      expect(describeCronSchedule('@reboot'), '系统启动时执行');
      expect(
        describeCronSchedule('@reboot', english: true),
        'At system reboot',
      );
      expect(describeCronSchedule('30 2 * * 0'), '每周日 02:30');
    });

    test('parses user & system crontabs while preserving env & comments', () {
      const rawUser = '''
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# Regular descriptive comment
0 3 * * * /usr/local/bin/backup.sh
# */10 * * * * /usr/local/bin/disabled.sh
@reboot /opt/start.sh
''';
      final jobs = SystemManagementService.parseUserCrontab(rawUser);
      expect(jobs, hasLength(3));
      expect(jobs[0].enabled, isTrue);
      expect(jobs[0].schedule, '0 3 * * *');
      expect(jobs[0].command, '/usr/local/bin/backup.sh');
      expect(jobs[1].enabled, isFalse);
      expect(jobs[1].schedule, '*/10 * * * *');
      expect(jobs[2].schedule, '@reboot');

      final disabledFirst = SystemManagementService.applyUserCrontabMutation(
        rawUser,
        existing: jobs[0],
        schedule: jobs[0].schedule,
        command: jobs[0].command,
        enabled: false,
      );
      expect(disabledFirst, contains('SHELL=/bin/bash'));
      expect(disabledFirst, contains('# Regular descriptive comment'));
      expect(disabledFirst, contains('# 0 3 * * * /usr/local/bin/backup.sh'));

      final added = SystemManagementService.applyUserCrontabMutation(
        rawUser,
        schedule: '15 4 * * *',
        command: 'echo "hi"',
        enabled: true,
      );
      expect(added, contains('15 4 * * * echo "hi"'));

      final cmd = SystemManagementService.buildAtomicCrontabInstallCommand(
        added,
      );
      expect(cmd, contains('mktemp'));
      expect(cmd, contains('crontab -'));
      expect(cmd, contains(r'{ s=$?; rm -f "$bak" "$new"; exit $s; }'));

      const rawSystem = '''
__NETCATTY_CRON_FILE__:/etc/crontab
17 * * * * root cd / && run-parts --report /etc/cron.hourly
__NETCATTY_CRON_FILE__:/etc/cron.d/certbot
0 */12 * * * root certbot renew
''';
      final sysJobs = SystemManagementService.parseSystemCrontabs(rawSystem);
      expect(sysJobs, hasLength(2));
      expect(sysJobs[0].user, 'root');
      expect(sysJobs[0].sourceFile, '/etc/crontab');
      expect(sysJobs[0].isUserEditable, isFalse);
      expect(sysJobs[1].sourceFile, '/etc/cron.d/certbot');
    });
  });

  group('Firewall parsing, SSH lockout detection & escaping', () {
    test('parses ufw status & detects SSH port lockout risk', () {
      const detectOut = '''
__UFW_PRESENT__=1
__FWD_PRESENT__=0
__UFW_VERBOSE__
Status: inactive
Default: deny (incoming), allow (outgoing), disabled (routed)
__UFW_NUMBERED__
[ 1] 80/tcp                     ALLOW IN    Anywhere
[ 2] 2222/tcp                   ALLOW IN    Anywhere
''';
      final statusCustomPort =
          SystemManagementService.parseFirewallStatusOutput(
        detectOut,
        sshPort: 2222,
      );
      expect(statusCustomPort.backend, FirewallBackend.ufw);
      expect(statusCustomPort.active, isFalse);
      expect(statusCustomPort.defaultIncoming, 'deny');
      expect(statusCustomPort.rules, hasLength(2));
      expect(statusCustomPort.rules[0].touchesSshPort(2222), isFalse);
      expect(statusCustomPort.rules[1].touchesSshPort(2222), isTrue);
      expect(statusCustomPort.hasSshLockoutRisk, isFalse);

      // Same rules, but SSH runs on 2200 -> enabling UFW risks SSH lockout.
      final riskyStatus = SystemManagementService.parseFirewallStatusOutput(
        detectOut,
        sshPort: 2200,
      );
      expect(riskyStatus.hasSshLockoutRisk, isTrue);
    });

    test('parses firewalld status and builds safe escaped commands', () {
      const detectOut = '''
__UFW_PRESENT__=0
__FWD_PRESENT__=1
__FWD_STATE__
running
__FWD_DEFAULT_ZONE__
public
__FWD_ACTIVE_ZONES__
public
  interfaces: eth0
__FWD_LIST_ALL__
public (active)
  target: default
  services: ssh dhcpv6-client
  ports: 8080/tcp 9000-9010/udp
  rich rules:
    rule family="ipv4" source address="10.0.0.5" port port="3306" protocol="tcp" drop
''';
      final status = SystemManagementService.parseFirewallStatusOutput(
        detectOut,
        sshPort: 22,
      );
      expect(status.backend, FirewallBackend.firewalld);
      expect(status.active, isTrue);
      expect(status.activeZone, 'public');
      expect(status.rules, hasLength(5));
      expect(status.rules.first.touchesSshPort(22), isTrue);
      expect(status.hasSshLockoutRisk, isFalse);

      // Valid rule command generation.
      final ufwCmd = SystemManagementService.buildAddFirewallRuleCommand(
        backend: FirewallBackend.ufw,
        mode: FirewallRuleMode.port,
        action: FirewallAction.allow,
        port: '443',
        protocol: 'tcp',
      );
      expect(ufwCmd, "ufw allow '443/tcp'");

      // Injection rejection.
      expect(
        () => SystemManagementService.buildAddFirewallRuleCommand(
          backend: FirewallBackend.ufw,
          mode: FirewallRuleMode.port,
          action: FirewallAction.allow,
          port: '80; rm -rf /',
        ),
        throwsFormatException,
      );
      expect(
        () => SystemManagementService.buildAddFirewallRuleCommand(
          backend: FirewallBackend.firewalld,
          mode: FirewallRuleMode.source,
          action: FirewallAction.deny,
          sourceIp: '1.2.3.4 && id',
        ),
        throwsFormatException,
      );
    });
  });

  group('Cron & Firewall UI widgets', () {
    testWidgets('CronJobEditDialog validates invalid cron input live',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: CronJobEditDialog()),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('cron-schedule-field')),
        '99 99 * * *',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cron-save-button')));
      await tester.pump();

      expect(find.textContaining('字段无效'), findsOneWidget);
      expect(find.text('执行命令不能为空'), findsOneWidget);
    });

    testWidgets(
        'FirewallManagerPanel triggers high-risk confirmation for SSH lockout & SSH rule delete',
        (tester) async {
      final session = ActiveTerminalSession(
        id: 'fw-sess-1',
        host: HostProfile.create(
          id: 'h-fw',
          label: 'FW Host',
          hostname: '10.0.0.2',
          port: 22,
          username: 'root',
        ),
        terminal: Terminal(),
        verifyHostKey: (_, __, ___) async => true,
        keyboardInteractive: null,
      );
      final fakeService = _FakeFirewallSystemService(
        FirewallStatus(
          backend: FirewallBackend.ufw,
          installed: true,
          active: false,
          defaultIncoming: 'deny',
          sshPort: 22,
          rules: const [
            FirewallRule(
              id: 'r-ssh',
              index: 1,
              action: FirewallAction.allow,
              port: '22',
              protocol: 'tcp',
              raw: '[ 1] 22/tcp ALLOW IN Anywhere',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FirewallManagerPanel(
              session: session,
              service: fakeService,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('UFW'), findsOneWidget);
      // Delete SSH rule -> must show high-risk warning dialog and NOT delete until confirmed.
      await tester.tap(find.byKey(const ValueKey('firewall-delete-r-ssh')));
      await tester.pumpAndSettle();
      expect(find.text('高危警告：正在删除 SSH 相关规则'), findsOneWidget);
      expect(fakeService.deletedCalled, isFalse);

      await tester.tap(find.byKey(const ValueKey('firewall-confirm-delete')));
      await tester.pumpAndSettle();
      expect(fakeService.deletedCalled, isTrue);
    });
  });
}

class _FakeFirewallSystemService extends SystemManagementService {
  _FakeFirewallSystemService(this._status);

  FirewallStatus _status;
  bool deletedCalled = false;

  @override
  Future<FirewallStatus> firewallStatus(ActiveTerminalSession session) async =>
      _status;

  @override
  Future<void> deleteFirewallRule(
    ActiveTerminalSession session, {
    required FirewallStatus status,
    required FirewallRule rule,
  }) async {
    deletedCalled = true;
    _status = FirewallStatus(
      backend: _status.backend,
      installed: _status.installed,
      active: _status.active,
      defaultIncoming: _status.defaultIncoming,
      rules: _status.rules.where((r) => r.id != rule.id).toList(),
      sshPort: _status.sshPort,
    );
  }
}
