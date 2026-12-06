import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/hostkey/hostkey_rsa.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/ssh/rsa_key_pair_variants.dart';

import 'ssh_identity_test.dart' show unencryptedTestKey;
import 'ssh_key_passphrase_test.dart' show encryptedTestKey, testPassphrase;

String _toHex(Uint8List bytes) =>
    [for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0')].join();

void main() {
  group('FIPS 180-4 SHA-1 and SHA-512', () {
    test('matches NIST FIPS 180-4 test vectors', () {
      final inputs = <String>[
        '',
        'abc',
        'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
        'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu',
      ];
      const expectedSha1 = <String>[
        'da39a3ee5e6b4b0d3255bfef95601890afd80709',
        'a9993e364706816aba3e25717850c26c9cd0d89d',
        '84983e441c3bd26ebaae4aa1f95129e5e54670f1',
        'a49b2446a02c645bf419f995b67091253a04a259',
      ];
      const expectedSha512 = <String>[
        'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce'
            '47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e',
        'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a'
            '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f',
        '204a8fc6dda82f0a0ced7beb8e08a41657c16ef468b228a8279be331a703c335'
            '96fd15c13b1b07f9aa1d3bea57789ca031ad85c7a71dd70354ec631238ca3445',
        '8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018'
            '501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909',
      ];

      for (var i = 0; i < inputs.length; i++) {
        final bytes = Uint8List.fromList(utf8.encode(inputs[i]));
        expect(_toHex(sha1Digest(bytes)), expectedSha1[i]);
        expect(_toHex(sha512Digest(bytes)), expectedSha512[i]);
      }
    });
  });

  group('expandIdentitiesForAuth', () {
    test('returns null when input is null', () {
      expect(expandIdentitiesForAuth(null), isNull);
    });

    test('expands RsaPrivateKey to rsa-sha2-256, rsa-sha2-512, and ssh-rsa',
        () {
      final base = SSHKeyPair.fromPem(encryptedTestKey, testPassphrase);
      final expanded = expandIdentitiesForAuth(base)!;

      expect(
        expanded.map((k) => k.type).toList(),
        ['rsa-sha2-256', 'rsa-sha2-512', 'ssh-rsa'],
      );

      final challenge =
          Uint8List.fromList(utf8.encode('netcatty-rsa-challenge'));
      for (final key in expanded) {
        final sig = key.sign(challenge) as SSHRsaSignature;
        expect(sig.type, key.type);
        final pub = key.toPublicKey() as SSHRsaPublicKey;
        expect(pub.verify(challenge, sig), isTrue);
      }
    });

    test('expands OpenSSHRsaKeyPair and verifies all three signature types',
        () {
      final rsa = SSHKeyPair.fromPem(encryptedTestKey, testPassphrase).single
          as RsaPrivateKey;
      final openSshPem = OpenSSHRsaKeyPair(
        rsa.n,
        rsa.e,
        rsa.d,
        rsa.coefficient,
        rsa.p,
        rsa.q,
        'test-openssh-rsa',
      ).toPem();
      final base = SSHKeyPair.fromPem(openSshPem);
      expect(base.single, isA<OpenSSHRsaKeyPair>());

      final expanded = expandIdentitiesForAuth(base)!;
      expect(
        expanded.map((k) => k.type).toList(),
        ['rsa-sha2-256', 'rsa-sha2-512', 'ssh-rsa'],
      );

      final challenge =
          Uint8List.fromList(utf8.encode('openssh-rsa-auth-challenge'));
      for (final key in expanded) {
        final sig = key.sign(challenge) as SSHRsaSignature;
        expect(sig.type, key.type);
        final pub = key.toPublicKey() as SSHRsaPublicKey;
        expect(pub.verify(challenge, sig), isTrue);
      }
    });

    test('keeps Ed25519 keys unchanged', () {
      final ed25519 = SSHKeyPair.fromPem(unencryptedTestKey);
      final expanded = expandIdentitiesForAuth(ed25519)!;

      expect(expanded, hasLength(1));
      expect(expanded.single, same(ed25519.single));
      expect(expanded.single.type, 'ssh-ed25519');
    });
  });
}
