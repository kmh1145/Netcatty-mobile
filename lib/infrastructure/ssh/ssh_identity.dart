import 'dart:isolate';

import 'package:dartssh2/dartssh2.dart';

import '../../domain/models/host.dart';

/// Finds the stored [SshKeyProfile] referenced by [host.identityFileId].
SshKeyProfile? findHostKeyProfile(
  HostProfile host,
  List<SshKeyProfile> keys,
) {
  final targetId = host.identityFileId?.trim() ?? '';
  if (targetId.isEmpty) return null;
  for (final value in keys) {
    if (value.id.trim() == targetId) return value;
  }
  return null;
}

/// Builds the client identities for [host] from the vault [keys].
///
/// Returns null when the host does not reference a usable private key, so the
/// caller can fall back to password authentication.
List<SSHKeyPair>? buildHostIdentities(
    HostProfile host, List<SshKeyProfile> keys) {
  final identity = findHostKeyProfile(host, keys);
  if (identity == null || identity.privateKey.isEmpty) return null;
  return SSHKeyPair.fromPem(
      identity.privateKey, normalizedPassphrase(identity));
}

/// Returns the key passphrase, or null when the key is not protected.
///
/// dartssh2 rejects any passphrase argument for an unencrypted key, so an empty
/// or whitespace-only stored value has to become null instead of `''`. The key
/// picker stores `''` when the user leaves the optional passphrase field empty,
/// and that value is also already persisted in existing vaults.
///
/// Whitespace-only values are treated as empty. A passphrase made only of
/// spaces cannot be entered reliably on a mobile keyboard, while a passphrase
/// that merely starts or ends with whitespace is preserved untouched.
String? normalizedPassphrase(SshKeyProfile key) {
  final passphrase = key.passphrase;
  if (passphrase == null) return null;
  return passphrase.trim().isEmpty ? null : passphrase;
}

/// Guesses the key type label from a PEM/OpenSSH private key body.
///
/// Returns null when the format is not recognised, so the caller can fall back
/// to a generic label. This is only used for display.
String? detectPrivateKeyType(String privateKey) {
  if (privateKey.contains('BEGIN OPENSSH PRIVATE KEY')) return 'OpenSSH';
  if (privateKey.contains('BEGIN RSA PRIVATE KEY')) return 'RSA';
  if (privateKey.contains('BEGIN EC PRIVATE KEY')) return 'ECDSA';
  if (privateKey.contains('BEGIN DSA PRIVATE KEY')) return 'DSA';
  if (privateKey.contains('BEGIN PRIVATE KEY')) return 'PKCS#8';
  return null;
}

/// Asks the user for the passphrase of [key]. [retry] is true when a previous
/// passphrase (stored or typed) was rejected. Returns null when the user
/// cancels.
typedef KeyPassphraseHandler = Future<String?> Function(
  SshKeyProfile key, {
  required bool retry,
});

/// A private key problem the user can act on, with a readable message.
class SshKeyException implements Exception {
  const SshKeyException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Cleans up private key text pasted or synced from other devices: strips a
/// UTF-8 BOM, normalises CRLF/CR line endings, expands literal `\n` escapes
/// (seen when a key was copied out of JSON) and trims surrounding whitespace.
String normalizePrivateKeyText(String text) {
  var value = text.replaceFirst('\uFEFF', '');
  if (!value.contains('\n') && value.contains(r'\n')) {
    value = value.replaceAll(r'\r\n', '\n').replaceAll(r'\n', '\n');
  }
  value = value.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = value.split('\n').map((line) => line.trim()).toList();
  final beginIndex = lines.indexWhere(
    (line) =>
        line.startsWith('-----BEGIN ') && line.endsWith('PRIVATE KEY-----'),
  );
  if (beginIndex >= 0) {
    final endIndex = lines.indexWhere(
      (line) =>
          line.startsWith('-----END ') && line.endsWith('PRIVATE KEY-----'),
      beginIndex + 1,
    );
    if (endIndex > beginIndex) {
      return lines.sublist(beginIndex, endIndex + 1).join('\n').trim();
    }
  }
  return lines.join('\n').trim();
}

/// Rejects key formats dartssh2 cannot read with a message that says how to
/// convert them, instead of a bare "Unsupported key type".
void _ensureSupportedKeyFormat(String pem) {
  if (pem.startsWith('enc:v1:')) {
    throw const SshKeyException(
      '私钥为桌面端加密占位符，移动端无法解密；请在桌面端重新同步或在移动端重新导入',
    );
  }
  if (pem.startsWith('PuTTY-User-Key-File')) {
    throw const SshKeyException(
      '暂不支持 PuTTY 私钥（.ppk），请用 PuTTYgen 导出为 OpenSSH 格式后重新导入',
    );
  }
  if (pem.contains('BEGIN ENCRYPTED PRIVATE KEY') ||
      pem.contains('BEGIN PRIVATE KEY')) {
    throw const SshKeyException(
      '暂不支持 PKCS#8 私钥，请执行 ssh-keygen -p -f <私钥文件> 转换为 OpenSSH 格式后重新导入',
    );
  }
  if (!pem.contains('PRIVATE KEY-----')) {
    throw const SshKeyException('私钥内容无法识别，请重新导入私钥文件');
  }
}

/// Resolves the client identities for [host], asking for the passphrase of an
/// encrypted key through [requestPassphrase] when none is stored or the stored
/// one is wrong.
///
/// [passphraseCache] keeps passphrases the user typed in memory (never on
/// disk) so reconnects and extra tabs in the same app session don't ask again.
///
/// Decrypting an OpenSSH key runs bcrypt_pbkdf, which takes seconds in pure
/// Dart on a phone, so encrypted keys are decoded on a background isolate to
/// keep the UI responsive.
Future<List<SSHKeyPair>?> loadHostIdentities(
  HostProfile host,
  List<SshKeyProfile> keys, {
  KeyPassphraseHandler? requestPassphrase,
  Map<String, String>? passphraseCache,
  bool requireKey = false,
}) async {
  final identity = findHostKeyProfile(host, keys);
  if (identity == null) {
    if (!requireKey) return null;
    if ((host.identityFileId ?? '').trim().isNotEmpty) {
      throw const SshKeyException('找不到关联的 SSH 私钥，请在主机设置中重新选择或导入私钥');
    }
    if (host.data['identityFilePaths'] is List &&
        (host.data['identityFilePaths'] as List).isNotEmpty) {
      throw const SshKeyException(
        '该主机使用桌面端本地路径私钥，移动端无法读取；请在「SSH 密钥」中导入私钥后绑定',
      );
    }
    throw const SshKeyException('当前主机已设为私钥认证，但未绑定可用私钥，请在主机设置中选择或导入私钥');
  }
  if (identity.privateKey.trim().isEmpty) {
    if (identity.data['source'] == 'reference') {
      throw SshKeyException(
        '私钥「${identity.label}」为桌面端本地文件引用，不含私钥内容；请在桌面端改为导入私钥，或在移动端重新导入',
      );
    }
    throw SshKeyException(
      '私钥「${identity.label}」内容为空，请在「SSH 密钥」中重新导入',
    );
  }
  final pem = normalizePrivateKeyText(identity.privateKey);
  _ensureSupportedKeyFormat(pem);

  if (!_isEncryptedKey(pem)) {
    try {
      return SSHKeyPair.fromPem(pem);
    } on Object catch (error) {
      throw SshKeyException('私钥解析失败：$error');
    }
  }

  var passphrase =
      passphraseCache?[identity.id] ?? normalizedPassphrase(identity);
  var retry = false;
  for (var attempt = 0; attempt < 5; attempt++) {
    if (passphrase == null) {
      if (requestPassphrase == null) {
        throw const SshKeyException('该私钥已加密，请在密钥设置中填写口令');
      }
      passphrase = await requestPassphrase(identity, retry: retry);
      if (passphrase == null) {
        throw const SshKeyException('已取消输入私钥口令');
      }
    }
    final result = await decodeEncryptedKeyInBackground(pem, passphrase);
    if (result.pairs != null) {
      passphraseCache?[identity.id] = passphrase;
      return result.pairs;
    }
    if (!result.wrongPassphrase) {
      throw SshKeyException('私钥解析失败：${result.error}');
    }
    passphraseCache?.remove(identity.id);
    passphrase = null;
    retry = true;
  }
  throw const SshKeyException('私钥口令错误次数过多');
}

bool _isEncryptedKey(String pem) {
  try {
    return SSHKeyPair.isEncryptedPem(pem);
  } on Object catch (error) {
    throw SshKeyException('私钥格式无法识别：$error');
  }
}

/// Decodes an encrypted key off the UI isolate. Errors are returned rather
/// than thrown so their type survives the isolate boundary.
Future<({List<SSHKeyPair>? pairs, bool wrongPassphrase, String? error})>
    decodeEncryptedKeyInBackground(String pem, String passphrase) {
  return Isolate.run(() {
    try {
      return (
        pairs: SSHKeyPair.fromPem(pem, passphrase),
        wrongPassphrase: false,
        error: null,
      );
    } on SSHKeyDecodeError catch (error) {
      // Covers SSHKeyDecryptError (OpenSSH check-int mismatch) and the
      // garbage ASN.1 a wrong passphrase produces for legacy PEM keys.
      return (pairs: null, wrongPassphrase: true, error: error.toString());
    } on Object catch (error) {
      return (pairs: null, wrongPassphrase: false, error: error.toString());
    }
  });
}
