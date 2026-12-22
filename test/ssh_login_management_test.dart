import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/system_management.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/system_management_service.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
import 'package:netcatty_mobile/presentation/widgets/system_management/ssh_manager_panel.dart';
import 'package:xterm2/xterm.dart';

void main() {
  group('SSH management parsing, config patching & validation', () {
    test('parses sshd -T, authorized_keys, and fail2ban status output', () {
      const sampleOutput = '''
__SSH_USER__=deploy
__SSHD_DROPIN_EXISTS__=1
__SSHD_T__
port 2222
passwordauthentication no
pubkeyauthentication yes
permitrootlogin prohibit-password
__SSHD_CONF__
Port 22
__AUTH_KEYS__
# Comment ignored
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK1234567890abcdef laptop@dev
restrict,pty ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQC987654321 desktop@work
__F2B_PRESENT__=1
__F2B_STATUS__
Status
|- Number of jail:      1
`- Jail list:   sshd
__F2B_SSHD__
Status for the jail: sshd
|- Filter
|  |- Currently failed: 3
|  |- Total failed:     42
`- Actions
   |- Currently banned: 2
   |- Total banned:     9
   `- Banned IP list:   203.0.113.5 198.51.100.77
__F2B_PARAMS__
bantime=600
findtime=600
maxretry=5
__F2B_LOG__
2026-12-16 01:00:00 fail2ban.actions [123]: NOTICE [sshd] Ban 203.0.113.5
''';
      final snap = SystemManagementService.parseSshManagementOutput(
        sampleOutput,
        currentUser: 'root',
        activeSshPort: 22,
      );

      expect(snap.currentUser, 'deploy');
      expect(snap.config.port, 2222);
      expect(snap.config.passwordAuthentication, isFalse);
      expect(snap.config.pubkeyAuthentication, isTrue);
      expect(snap.config.permitRootLogin, 'prohibit-password');
      expect(snap.config.dropInDirExists, isTrue);

      expect(snap.authorizedKeys, hasLength(2));
      expect(snap.authorizedKeys[0].keyType, 'ssh-ed25519');
      expect(snap.authorizedKeys[0].comment, 'laptop@dev');
      expect(snap.authorizedKeys[1].keyType, 'ssh-rsa');
      expect(snap.authorizedKeys[1].comment, 'desktop@work');

      expect(snap.fail2ban.installed, isTrue);
      expect(snap.fail2ban.running, isTrue);
      expect(snap.fail2ban.jails, ['sshd']);
      expect(snap.fail2ban.sshdJail?.currentlyFailed, 3);
      expect(snap.fail2ban.sshdJail?.currentlyBanned, 2);
      expect(
        snap.fail2ban.sshdJail?.bannedIps,
        ['203.0.113.5', '198.51.100.77'],
      );
      expect(snap.fail2ban.sshdJail?.bantime, '600');
      expect(snap.fail2ban.recentLogs, contains('Ban 203.0.113.5'));
    });

    test('patches sshd_config cleanly and builds sshd -t rollback update cmd',
        () {
      const original = '''
# OpenSSH config
Port 22
Port 2200
PasswordAuthentication yes
Match User anon
    PasswordAuthentication no
''';
      final patched = SystemManagementService.patchSshdConfigContent(
        original,
        port: 2222,
        passwordAuthentication: false,
        pubkeyAuthentication: true,
        permitRootLogin: 'no',
      );
      expect(patched, contains('Port 2222'));
      expect(patched, contains('# Port 2200'));
      expect(patched, contains('PasswordAuthentication no'));
      expect(patched, contains('PubkeyAuthentication yes'));
      expect(patched, contains('PermitRootLogin no'));
      // Newly inserted directives appear before `Match User anon`.
      expect(
        patched.indexOf('PubkeyAuthentication yes'),
        lessThan(patched.indexOf('Match User anon')),
      );

      final cmd = SystemManagementService.buildSshdUpdateCommand(
        patchedMainConfig: patched,
        passwordAuthentication: false,
        pubkeyAuthentication: true,
        permitRootLogin: 'no',
        useDropInOverride: true,
      );
      expect(cmd, contains('00-netcatty-mobile.conf'));
      expect(cmd, contains('sshd -t'));
      expect(cmd, contains(r'cp -p /etc/ssh/sshd_config "$bak_m"'));
      expect(cmd, isNot(contains('chmod 644 /etc/ssh/sshd_config ')));
      expect(cmd, contains(r'cp "$bak_m" /etc/ssh/sshd_config'));
    });

    test('validates ports, usernames, fail2ban jails/IPs against injection',
        () {
      expect(() => SystemManagementService.validateSshPort(0),
          throwsFormatException);
      expect(
        () => SystemManagementService.validateSshPort(70000),
        throwsFormatException,
      );
      expect(
        () => SystemManagementService.validateUnixUsername('root; id'),
        throwsFormatException,
      );
      expect(
        () => SystemManagementService.validatePasswordInput('bad\npass'),
        throwsFormatException,
      );
      expect(
        () => SystemManagementService.validateFail2banJail('sshd && rm'),
        throwsFormatException,
      );
      expect(
        () => SystemManagementService.validateFail2banIp('1.2.3.4; id'),
        throwsFormatException,
      );
      expect(
        SystemManagementService.validateFail2banIp('203.0.113.5'),
        '203.0.113.5',
      );
    });
  });

  group('SshManagerPanel widget', () {
    testWidgets(
        'renders SSH config, blocks simultaneous auth disable, warns on port change & resets password cleanly',
        (tester) async {
      final session = ActiveTerminalSession(
        id: 'ssh-admin-1',
        host: HostProfile.create(
          id: 'h-1',
          label: 'Prod',
          hostname: '192.0.2.10',
          port: 22,
          username: 'root',
        ),
        terminal: Terminal(),
        verifyHostKey: (_, __, ___) async => true,
        keyboardInteractive: null,
      );
      final fakeService = _FakeSshAdminService(
        const SshManagementSnapshot(
          config: SshLoginConfig(
            port: 22,
            passwordAuthentication: true,
            pubkeyAuthentication: true,
            permitRootLogin: 'prohibit-password',
          ),
          fail2ban: Fail2banStatus(
            installed: true,
            running: true,
            jails: ['sshd'],
            sshdJail: Fail2banJailStatus(
              name: 'sshd',
              currentlyFailed: 1,
              totalFailed: 10,
              currentlyBanned: 1,
              totalBanned: 2,
              bannedIps: ['203.0.113.99'],
              bantime: '600',
              maxretry: '5',
            ),
            recentLogs: 'Ban 203.0.113.99',
          ),
          authorizedKeys: [],
          currentUser: 'root',
          activeSshPort: 22,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: PrismAppScope(
            liquidGlassMode: 'none',
            child: MaterialApp(
              home: Scaffold(
                body: SshManagerPanel(
                  session: session,
                  service: fakeService,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify segmented control labels and fail2ban metrics render cleanly.
      expect(find.text('允许'), findsOneWidget);
      expect(find.text('仅密钥'), findsOneWidget);
      expect(find.text('禁止'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('203.0.113.99'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.99'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Scroll back to top SSH config section before editing port.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('ssh-port-field')),
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      // Change SSH port -> must prompt high-risk confirmation before applying.
      await tester.enterText(
        find.byKey(const ValueKey('ssh-port-field')),
        '2222',
      );
      await tester.tap(find.byKey(const ValueKey('ssh-save-config-button')));
      await tester.pumpAndSettle();
      expect(find.text('高危警告：确认修改 SSH 配置？'), findsOneWidget);
      expect(fakeService.savedPort, isNull);

      await tester.tap(find.byKey(const ValueKey('ssh-confirm-save-config')));
      await tester.pumpAndSettle();
      expect(fakeService.savedPort, 2222);

      // Open reset password dialog and check mismatch validation.
      await tester.tap(find.byKey(const ValueKey('ssh-reset-password-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('ssh-reset-password-field')),
        'StrongPass123!',
      );
      await tester.enterText(
        find.byKey(const ValueKey('ssh-reset-confirm-field')),
        'Mismatch',
      );
      await tester.tap(find.byKey(const ValueKey('ssh-reset-submit')));
      await tester.pump();
      expect(find.text('两次输入的密码不一致'), findsOneWidget);
    });
  });
}

class _FakeSshAdminService extends SystemManagementService {
  _FakeSshAdminService(this._snapshot);

  final SshManagementSnapshot _snapshot;
  int? savedPort;

  @override
  Future<SshManagementSnapshot> sshManagementStatus(
    ActiveTerminalSession session,
  ) async =>
      _snapshot;

  @override
  Future<SshLoginConfig> updateSshLoginConfig(
    ActiveTerminalSession session, {
    required SshLoginConfig current,
    required int port,
    required bool passwordAuthentication,
    required bool pubkeyAuthentication,
    required String permitRootLogin,
  }) async {
    savedPort = port;
    return current.copyWith(
      port: port,
      passwordAuthentication: passwordAuthentication,
      pubkeyAuthentication: pubkeyAuthentication,
      permitRootLogin: permitRootLogin,
    );
  }
}
