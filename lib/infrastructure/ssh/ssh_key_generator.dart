import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dartssh2/dartssh2.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/ssh_message.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/utils/bcrypt.dart';
import 'package:pointycastle/export.dart';

import '../../domain/models/host.dart';
import 'ssh_identity.dart';

enum SshKeyAlgorithm { ed25519, rsa2048, rsa4096 }

class GeneratedSshKeyPair {
  const GeneratedSshKeyPair({
    required this.privateKeyPem,
    required this.publicKey,
    required this.fingerprint,
    required this.algorithm,
    required this.typeLabel,
    required this.keySize,
    required this.comment,
  });

  final String privateKeyPem;
  final String publicKey;
  final String fingerprint;
  final SshKeyAlgorithm algorithm;
  final String typeLabel;
  final int keySize;
  final String comment;
}

String sanitizeSshKeyComment(String comment) =>
    comment.replaceAll(RegExp(r'[\r\n\x00]'), ' ').trim();

/// Generates an OpenSSH-format SSH key pair in a background isolate.
Future<GeneratedSshKeyPair> generateSshKeyPair({
  required SshKeyAlgorithm algorithm,
  String comment = '',
  String passphrase = '',
}) {
  final sanitizedComment = sanitizeSshKeyComment(comment);
  return Isolate.run(
    () => _generateSshKeyPairSync(
      algorithm: algorithm,
      comment: sanitizedComment,
      passphrase: passphrase,
    ),
  );
}

Future<GeneratedSshKeyPair> _generateSshKeyPairSync({
  required SshKeyAlgorithm algorithm,
  required String comment,
  required String passphrase,
}) async {
  final OpenSSHKeyPair pair;
  final String typeLabel;
  final int keySize;

  switch (algorithm) {
    case SshKeyAlgorithm.ed25519:
      final seed = _randomBytes(32);
      final keyPair = await Ed25519().newKeyPairFromSeed(seed);
      final pub = Uint8List.fromList((await keyPair.extractPublicKey()).bytes);
      final priv64 = Uint8List(64)
        ..setRange(0, 32, seed)
        ..setRange(32, 64, pub);
      pair = OpenSSHEd25519KeyPair(pub, priv64, comment);
      typeLabel = 'ED25519';
      keySize = 256;
    case SshKeyAlgorithm.rsa2048:
    case SshKeyAlgorithm.rsa4096:
      final bitLength = algorithm == SshKeyAlgorithm.rsa4096 ? 4096 : 2048;
      final random = FortunaRandom()..seed(KeyParameter(_randomBytes(32)));
      final generator = RSAKeyGenerator()
        ..init(
          ParametersWithRandom(
            RSAKeyGeneratorParameters(BigInt.from(65537), bitLength, 64),
            random,
          ),
        );
      final generated = generator.generateKeyPair();
      final priv = generated.privateKey;
      final pub = generated.publicKey;
      var p = priv.p!;
      var q = priv.q!;
      if (p < q) {
        final tmp = p;
        p = q;
        q = tmp;
      }
      final iqmp = q.modInverse(p);
      pair = OpenSSHRsaKeyPair(
        priv.n!,
        pub.publicExponent!,
        priv.privateExponent!,
        iqmp,
        p,
        q,
        comment,
      );
      typeLabel = 'RSA $bitLength';
      keySize = bitLength;
  }

  final pubBlob = pair.toPublicKey().encode();
  final pubLine =
      '${pair.name} ${base64Encode(pubBlob)}${comment.isNotEmpty ? ' $comment' : ''}';
  final fingerprint = computeSshKeyFingerprintFromBlob(pubBlob);

  final String privateKeyPem;
  if (passphrase.isEmpty) {
    privateKeyPem = pair.toPem();
  } else {
    privateKeyPem = _encodeEncryptedOpenSshPem(
      pair: pair,
      publicKeyBlob: pubBlob,
      passphrase: passphrase,
    );
  }

  return GeneratedSshKeyPair(
    privateKeyPem: privateKeyPem,
    publicKey: pubLine,
    fingerprint: fingerprint,
    algorithm: algorithm,
    typeLabel: typeLabel,
    keySize: keySize,
    comment: comment,
  );
}

String _encodeEncryptedOpenSshPem({
  required OpenSSHKeyPair pair,
  required Uint8List publicKeyBlob,
  required String passphrase,
}) {
  const cipherType = SSHCipherType.aes256ctr;
  const kdfRounds = 16;
  final salt = _randomBytes(16);
  final checkInt = Random.secure().nextInt(0xFFFFFFFF);

  final writer = SSHMessageWriter();
  writer.writeUint32(checkInt);
  writer.writeUint32(checkInt);
  writer.writeUtf8(pair.name);
  pair.writeTo(writer);

  // OpenSSH pads the unencrypted private section to cipher.blockSize (16).
  for (var pad = 1; writer.length % cipherType.blockSize != 0; pad++) {
    writer.writeUint8(pad);
  }
  final plainBlob = writer.takeBytes();

  final passphraseBytes = Uint8List.fromList(utf8.encode(passphrase));
  final kdfHash = Uint8List(cipherType.keySize + cipherType.ivSize);
  bcrypt_pbkdf(
    passphraseBytes,
    passphraseBytes.length,
    salt,
    salt.length,
    kdfHash,
    kdfHash.length,
    kdfRounds,
  );
  final key = Uint8List.view(kdfHash.buffer, 0, cipherType.keySize);
  final iv = Uint8List.view(
    kdfHash.buffer,
    cipherType.keySize,
    cipherType.ivSize,
  );

  final cipher = cipherType.createCipher(key, iv, forEncryption: true);
  final encryptedBlob = Uint8List(plainBlob.length);
  for (var offset = 0; offset < plainBlob.length; offset += cipher.blockSize) {
    cipher.processBlock(plainBlob, offset, encryptedBlob, offset);
  }

  return OpenSSHKeyPairs(
    cipherName: cipherType.name,
    kdfName: 'bcrypt',
    kdfOptions: OpenSSHBcryptKdfOptions(salt, kdfRounds),
    publicKeys: [publicKeyBlob],
    privateKeyBlob: encryptedBlob,
  ).toPem();
}

Uint8List _randomBytes(int length) {
  final rng = Random.secure();
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

/// Computes an OpenSSH-style `SHA256:...` fingerprint from public key wire bytes.
String computeSshKeyFingerprintFromBlob(Uint8List publicKeyBlob) {
  final digest = SHA256Digest().process(publicKeyBlob);
  return 'SHA256:${base64Encode(digest).replaceAll('=', '')}';
}

/// Computes `SHA256:...` fingerprint from a `.pub` public key line.
String? computeSshKeyFingerprint(String publicKeyLine) {
  final parts = publicKeyLine.trim().split(RegExp(r'\s+'));
  if (parts.length < 2) return null;
  try {
    final blob = base64Decode(parts[1]);
    return computeSshKeyFingerprintFromBlob(blob);
  } on Object {
    return null;
  }
}

/// Extracts the OpenSSH `.pub` line from a stored [SshKeyProfile].
///
/// Uses [SshKeyProfile.publicKey] when present; otherwise decodes the private
/// key (on a background isolate if encrypted) and derives the public key line.
Future<String> extractPublicKeyFromProfile(
  SshKeyProfile key, {
  String? passphrase,
}) async {
  final stored = key.publicKey?.trim() ?? '';
  if (stored.isNotEmpty) return stored;
  final pem = normalizePrivateKeyText(key.privateKey);
  if (pem.isEmpty) {
    throw const SshKeyException('该私钥不含私钥内容（可能为桌面端本地文件引用），请在「SSH 密钥」中重新导入');
  }
  final effectivePassphrase = passphrase ?? normalizedPassphrase(key);
  final encrypted = SSHKeyPair.isEncryptedPem(pem);
  final List<SSHKeyPair> pairs;
  if (encrypted) {
    if (effectivePassphrase == null || effectivePassphrase.isEmpty) {
      throw const SshKeyException('请输入私钥口令以导出公钥');
    }
    pairs = await Isolate.run(
      () => SSHKeyPair.fromPem(pem, effectivePassphrase),
    );
  } else {
    pairs = SSHKeyPair.fromPem(pem);
  }
  if (pairs.isEmpty) {
    throw const SshKeyException('私钥内容无法识别，请重新导入私钥文件');
  }
  final pair = pairs.first;
  final blob = pair.toPublicKey().encode();
  final comment = key.comment?.trim() ?? '';
  return '${pair.name} ${base64Encode(blob)}${comment.isNotEmpty ? ' $comment' : ''}';
}
