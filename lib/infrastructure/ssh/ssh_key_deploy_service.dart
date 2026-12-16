import 'dart:async';
import 'dart:convert';

import '../../domain/models/host.dart';
import 'ssh_service.dart';
import 'system_management_service.dart';

enum KeyDeployStatus { installed, alreadyPresent }

class KeyDeployResult {
  const KeyDeployResult({
    required this.status,
    required this.targetUser,
    required this.detail,
  });

  final KeyDeployStatus status;
  final String targetUser;
  final String detail;
}

class KeyDeployException implements Exception {
  const KeyDeployException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SshKeyDeployService {
  const SshKeyDeployService();

  static const _installedMarker = '__NETCATTY_KEY_INSTALLED__';
  static const _existsMarker = '__NETCATTY_KEY_EXISTS__';

  static final _publicKeyPattern = RegExp(
    r'^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(?:256|384|521)|'
    r'sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)'
    r'\s+[A-Za-z0-9+/=]+(?:\s+[^\r\n]*)?$',
  );
  static final _usernamePattern = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_.-]*\$?$');

  /// Validates and normalizes an OpenSSH `.pub` single-line public key.
  static String validateAndNormalizePublicKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('\n') ||
        trimmed.contains('\r') ||
        trimmed.contains('\x00') ||
        !_publicKeyPattern.hasMatch(trimmed)) {
      throw const FormatException('公钥格式无效');
    }
    return trimmed;
  }

  /// Validates an optional target Unix username for key installation.
  static String? validateTargetUsername(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (!_usernamePattern.hasMatch(trimmed) || trimmed.length > 64) {
      throw const FormatException('目标用户名格式无效');
    }
    return trimmed;
  }

  /// Builds an idempotent, injection-safe POSIX shell command to install
  /// [publicKey] into `~/.ssh/authorized_keys` (or [targetUser]'s home
  /// directory when specified, fixing ownership with `chown` when running as
  /// root).
  static String buildDeployPublicKeyCommand({
    required String publicKey,
    String? targetUser,
  }) {
    final normalizedKey = validateAndNormalizePublicKey(publicKey);
    final normalizedUser = validateTargetUsername(targetUser);
    final tokens = normalizedKey.split(RegExp(r'\s+'));
    final keyBody = '${tokens[0]} ${tokens[1]}';
    final quotedKey = shellQuote(normalizedKey);
    final quotedBody = shellQuote(keyBody);

    final lines = <String>[
      'umask 077',
      'target_user=${normalizedUser == null ? '' : shellQuote(normalizedUser)}',
      if (normalizedUser != null) ...[
        r'target_home=$(getent passwd "$target_user" 2>/dev/null | cut -d: -f6)',
        'if [ -z "\$target_home" ] && [ -r /etc/passwd ]; then target_home=\$(awk -F: -v u="\$target_user" \'\$1==u {print \$6; exit}\' /etc/passwd); fi',
        r'if [ -z "$target_home" ]; then echo "Cannot resolve home directory for $target_user" >&2; exit 2; fi',
      ] else
        r'target_home=$HOME',
      r'if [ -z "$target_home" ]; then echo "HOME is empty" >&2; exit 2; fi',
      r'ssh_dir="$target_home/.ssh"',
      r'auth_file="$ssh_dir/authorized_keys"',
      r'mkdir -p "$ssh_dir" && chmod 700 "$ssh_dir"',
      r'touch "$auth_file" && chmod 600 "$auth_file"',
      'if grep -qF -- $quotedBody "\$auth_file"; then '
          'echo $_existsMarker; '
          'else '
          'if [ -s "\$auth_file" ] && [ -n "\$(tail -c 1 "\$auth_file" 2>/dev/null)" ]; then printf \'\\n\' >> "\$auth_file"; fi; '
          'printf \'%s\\n\' $quotedKey >> "\$auth_file" && echo $_installedMarker; '
          'fi',
      if (normalizedUser != null)
        r'if [ "$(id -u)" -eq 0 ] && [ "$target_user" != "$(id -un)" ]; then '
            r'target_group=$(id -gn "$target_user" 2>/dev/null); '
            r'if [ -n "$target_group" ]; then '
            r'chown "$target_user:$target_group" "$ssh_dir" "$auth_file"; '
            r'else '
            r'chown "$target_user" "$ssh_dir" "$auth_file"; '
            r'fi; '
            r'fi',
    ];
    return 'sh -c ${shellQuote(lines.join('; '))}';
  }

  /// Parses the stdout/stderr/exitCode returned by [buildDeployPublicKeyCommand].
  static KeyDeployResult parseDeployOutput(
    String stdout,
    String stderr,
    int? exitCode, {
    required String targetUser,
  }) {
    if (exitCode != null && exitCode != 0) {
      final err = stderr.trim().isNotEmpty ? stderr.trim() : stdout.trim();
      throw KeyDeployException(
        err.isEmpty ? '部署公钥失败（退出码 $exitCode）' : '部署公钥失败：$err',
      );
    }
    if (stdout.contains(_existsMarker)) {
      return KeyDeployResult(
        status: KeyDeployStatus.alreadyPresent,
        targetUser: targetUser,
        detail: '公钥已存在，无需重复写入',
      );
    }
    if (stdout.contains(_installedMarker)) {
      return KeyDeployResult(
        status: KeyDeployStatus.installed,
        targetUser: targetUser,
        detail: '公钥已成功部署到服务器',
      );
    }
    final err = stderr.trim().isNotEmpty ? stderr.trim() : stdout.trim();
    throw KeyDeployException(
      err.isEmpty ? '部署公钥失败：未收到确认输出' : '部署公钥失败：$err',
    );
  }

  Future<KeyDeployResult> deployPublicKey({
    required HostProfile host,
    required String publicKey,
    String? targetUser,
    ActiveTerminalSession? activeSession,
    SshService? sshService,
    List<HostProfile> allHosts = const [],
    List<SshKeyProfile> keys = const [],
    List<Map<String, dynamic>> identities = const [],
    List<Map<String, dynamic>> groupConfigs = const [],
    List<ProxyProfile> proxyProfiles = const [],
    HostKeyVerifier? verifyHostKey,
    KeyboardInteractiveHandler? keyboardInteractive,
    KeyPassphraseHandler? requestPassphrase,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final normalizedTargetUser = validateTargetUsername(targetUser);
    final command = buildDeployPublicKeyCommand(
      publicKey: publicKey,
      targetUser: normalizedTargetUser,
    );
    final displayUser = normalizedTargetUser ??
        (host.username.isEmpty ? 'root' : host.username);

    if (activeSession != null &&
        activeSession.connected &&
        activeSession.isSsh &&
        activeSession.sshClient != null) {
      final session =
          await activeSession.sshClient!.execute(command).timeout(timeout);
      try {
        final stdoutFuture =
            const Utf8Decoder(allowMalformed: true).bind(session.stdout).join();
        final stderrFuture =
            const Utf8Decoder(allowMalformed: true).bind(session.stderr).join();
        await session.done.timeout(timeout);
        final output = await Future.wait([stdoutFuture, stderrFuture]);
        return parseDeployOutput(
          output[0],
          output[1],
          session.exitCode,
          targetUser: displayUser,
        );
      } finally {
        session.close();
      }
    }

    if (sshService == null || verifyHostKey == null) {
      throw const KeyDeployException('当前主机没有可用的 SSH 连接');
    }

    final result = await sshService.runCommandOnHost(
      host: host,
      command: command,
      allHosts: allHosts,
      keys: keys,
      identities: identities,
      groupConfigs: groupConfigs,
      proxyProfiles: proxyProfiles,
      verifyHostKey: verifyHostKey,
      keyboardInteractive: keyboardInteractive,
      requestPassphrase: requestPassphrase,
      timeout: timeout,
    );
    return parseDeployOutput(
      result.stdout,
      result.stderr,
      result.exitCode,
      targetUser: displayUser,
    );
  }
}
