import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_key_deploy_service.dart';

void main() {
  group('SshKeyDeployService validation', () {
    test('accepts valid OpenSSH public keys and rejects malformed/injected',
        () {
      const edKey =
          'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl user@host';
      expect(
        SshKeyDeployService.validateAndNormalizePublicKey('  $edKey  '),
        edKey,
      );

      expect(
        () => SshKeyDeployService.validateAndNormalizePublicKey(
          '$edKey\nrm -rf /',
        ),
        throwsFormatException,
      );
      expect(
        () => SshKeyDeployService.validateAndNormalizePublicKey(
          'not-a-key AAAA',
        ),
        throwsFormatException,
      );
      expect(
        () => SshKeyDeployService.validateTargetUsername('deploy'),
        returnsNormally,
      );
      expect(
        () => SshKeyDeployService.validateTargetUsername('bad;rm -rf /'),
        throwsFormatException,
      );
    });

    test('builds idempotent grep-guarded command with POSIX quoting', () {
      const pubKey =
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl o'neil@host";
      final cmd = SshKeyDeployService.buildDeployPublicKeyCommand(
        publicKey: pubKey,
        targetUser: 'deploy',
      );
      expect(cmd, contains('chmod 700'));
      expect(cmd, contains('chmod 600'));
      expect(cmd, contains('grep -qF --'));
      expect(cmd, contains('chown'));
      expect(cmd, contains('getent passwd'));
    });

    test('parses install and duplicate markers', () {
      final installed = SshKeyDeployService.parseDeployOutput(
        '__NETCATTY_KEY_INSTALLED__\n',
        '',
        0,
        targetUser: 'root',
      );
      expect(installed.status, KeyDeployStatus.installed);

      final exists = SshKeyDeployService.parseDeployOutput(
        '__NETCATTY_KEY_EXISTS__\n',
        '',
        0,
        targetUser: 'deploy',
      );
      expect(exists.status, KeyDeployStatus.alreadyPresent);
      expect(exists.targetUser, 'deploy');

      expect(
        () => SshKeyDeployService.parseDeployOutput(
          '',
          'Permission denied',
          1,
          targetUser: 'root',
        ),
        throwsA(isA<KeyDeployException>()),
      );
    });
  });
}
