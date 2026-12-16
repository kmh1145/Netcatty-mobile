import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/hostkey/hostkey_ed25519.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/hostkey/hostkey_rsa.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_key_generator.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('generates unencrypted Ed25519 OpenSSH key pair and round-trips',
      () async {
    final generated = await generateSshKeyPair(
      algorithm: SshKeyAlgorithm.ed25519,
      comment: 'test@netcatty',
    );
    expect(generated.typeLabel, 'ED25519');
    expect(generated.keySize, 256);
    expect(generated.publicKey, startsWith('ssh-ed25519 '));
    expect(generated.publicKey, endsWith(' test@netcatty'));
    expect(generated.fingerprint, startsWith('SHA256:'));
    expect(
      generated.privateKeyPem,
      contains('-----BEGIN OPENSSH PRIVATE KEY-----'),
    );
    expect(SSHKeyPair.isEncryptedPem(generated.privateKeyPem), isFalse);

    final pairs = SSHKeyPair.fromPem(generated.privateKeyPem);
    expect(pairs, hasLength(1));
    final challenge = Uint8List.fromList(utf8.encode('hello'));
    final sig = pairs.first.sign(challenge) as SSHEd25519Signature;
    final pub = pairs.first.toPublicKey() as SSHEd25519PublicKey;
    expect(pub.verify(challenge, sig), isTrue);
    expect(
      computeSshKeyFingerprint(generated.publicKey),
      generated.fingerprint,
    );
  });

  test('generates passphrase-encrypted Ed25519 key pair', () async {
    final generated = await generateSshKeyPair(
      algorithm: SshKeyAlgorithm.ed25519,
      comment: 'locked@netcatty',
      passphrase: 'correct-horse-battery',
    );
    expect(SSHKeyPair.isEncryptedPem(generated.privateKeyPem), isTrue);
    expect(
      () => SSHKeyPair.fromPem(generated.privateKeyPem, 'wrong-passphrase'),
      throwsA(anything),
    );
    final pairs = SSHKeyPair.fromPem(
      generated.privateKeyPem,
      'correct-horse-battery',
    );
    expect(pairs, hasLength(1));
    expect(
      base64Encode(pairs.first.toPublicKey().encode()),
      generated.publicKey.split(' ')[1],
    );
  });

  test('generates RSA 2048 and RSA 4096 OpenSSH key pairs', () async {
    final rsa2048 = await generateSshKeyPair(
      algorithm: SshKeyAlgorithm.rsa2048,
      comment: 'rsa2048@netcatty',
      passphrase: 'secret',
    );
    expect(rsa2048.typeLabel, 'RSA 2048');
    expect(rsa2048.publicKey, startsWith('ssh-rsa '));
    expect(SSHKeyPair.isEncryptedPem(rsa2048.privateKeyPem), isTrue);
    final rsa2048Pairs = SSHKeyPair.fromPem(rsa2048.privateKeyPem, 'secret');
    expect(rsa2048Pairs, hasLength(1));
    final challenge = Uint8List.fromList(utf8.encode('rsa-test'));
    final sig = rsa2048Pairs.first.sign(challenge) as SSHRsaSignature;
    final pub = rsa2048Pairs.first.toPublicKey() as SSHRsaPublicKey;
    expect(pub.verify(challenge, sig), isTrue);
    expect(
      base64Encode(pub.encode()),
      rsa2048.publicKey.split(' ')[1],
    );

    final rsa4096 = await generateSshKeyPair(
      algorithm: SshKeyAlgorithm.rsa4096,
    );
    expect(rsa4096.typeLabel, 'RSA 4096');
    expect(rsa4096.keySize, 4096);
    expect(SSHKeyPair.isEncryptedPem(rsa4096.privateKeyPem), isFalse);
    final rsa4096Pairs = SSHKeyPair.fromPem(rsa4096.privateKeyPem);
    expect(rsa4096Pairs, hasLength(1));
  });

  test('VaultRepository splits generated key secrets into secure storage',
      () async {
    SharedPreferences.setMockInitialValues({});
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final store = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      secureStorageChannel,
      (call) async {
        final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
        switch (call.method) {
          case 'read':
            return store[args['key']];
          case 'readAll':
            return Map<String, String>.from(store);
          case 'write':
            store[args['key'] as String] = args['value'] as String;
            return null;
          case 'delete':
            store.remove(args['key']);
            return null;
          default:
            return null;
        }
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });

    final generated = await generateSshKeyPair(
      algorithm: SshKeyAlgorithm.ed25519,
      passphrase: 'vault-passphrase',
    );
    final keyProfile = SshKeyProfile({
      'id': 'gen-key-1',
      'label': 'Generated Key',
      'type': generated.typeLabel,
      'privateKey': generated.privateKeyPem,
      'publicKey': generated.publicKey,
      'fingerprint': generated.fingerprint,
      'passphrase': 'vault-passphrase',
      'source': 'generated',
    });

    final repo = await VaultRepository.open();
    await repo.saveVault(
      VaultData(
        hosts: [],
        keys: [keyProfile],
        snippets: [],
        customGroups: [],
      ),
    );

    expect(store['key.gen-key-1.private'], generated.privateKeyPem);
    expect(store['key.gen-key-1.passphrase'], 'vault-passphrase');
    final rawPrefs = repo.preferences.getString('netcatty_mobile_vault_v1')!;
    expect(rawPrefs, isNot(contains('OPENSSH PRIVATE KEY')));
    expect(rawPrefs, isNot(contains('vault-passphrase')));
    expect(rawPrefs, contains(generated.publicKey));

    final reloaded = await repo.loadVault();
    expect(reloaded.keys.single.privateKey, generated.privateKeyPem);
    expect(reloaded.keys.single.passphrase, 'vault-passphrase');
    expect(reloaded.keys.single.publicKey, generated.publicKey);
  });
}
