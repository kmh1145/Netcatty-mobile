import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/ssh/host_auth_resolver.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_identity.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ssh_identity_test.dart' show unencryptedTestKey;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('resolveHostAuth', () {
    test('resolves key identity referenced by host.identityId', () async {
      final host = HostProfile({
        'id': 'host-1',
        'label': 'prod',
        'hostname': '192.0.2.10',
        'username': 'root',
        'authMethod': 'password',
        'identityId': 'ident-key',
      });
      final keys = [
        SshKeyProfile({
          'id': 'key-1',
          'label': 'deploy-key',
          'privateKey': unencryptedTestKey,
        }),
      ];
      final identities = [
        <String, dynamic>{
          'id': 'ident-key',
          'label': 'Deploy key identity',
          'username': 'deploy',
          'authMethod': 'key',
          'keyId': 'key-1',
        },
      ];

      final resolved = resolveHostAuth(host, identities: identities);
      expect(resolved.username, 'deploy');
      expect(resolved.identityFileId, 'key-1');
      expect(resolved.allowKeyAuth, isTrue);
      expect(resolved.allowPasswordAuth, isFalse);

      final pairs = await loadHostIdentities(resolved.effectiveHost, keys);
      expect(pairs, hasLength(1));
      expect(pairs!.single.type, 'ssh-ed25519');
    });

    test('resolves password identity referenced by host.identityId', () {
      final host = HostProfile({
        'id': 'host-1',
        'hostname': '192.0.2.10',
        'username': 'root',
        'identityId': 'ident-pw',
        'identityFileId': 'key-unused',
      });
      final identities = [
        <String, dynamic>{
          'id': 'ident-pw',
          'username': 'ops',
          'authMethod': 'password',
          'password': 'secret-password',
        },
      ];

      final resolved = resolveHostAuth(host, identities: identities);
      expect(resolved.username, 'ops');
      expect(resolved.password, 'secret-password');
      expect(resolved.identityFileId, isNull);
      expect(resolved.allowKeyAuth, isFalse);
      expect(resolved.allowPasswordAuth, isTrue);
    });

    test('inherits identityId and settings from ancestor groupConfigs', () {
      final host = HostProfile({
        'id': 'host-1',
        'hostname': '192.0.2.20',
        'username': 'root',
        'group': 'prod/web',
      });
      final groupConfigs = [
        <String, dynamic>{
          'path': 'prod',
          'identityId': 'ident-prod',
          'port': 2222,
          'startupCommand': 'cd /srv',
        },
        <String, dynamic>{
          'path': 'prod/web',
          'proxyProfileId': 'proxy-1',
        },
      ];
      final identities = [
        <String, dynamic>{
          'id': 'ident-prod',
          'username': 'webadmin',
          'authMethod': 'key',
          'keyId': 'key-prod',
        },
      ];
      final proxies = [
        ProxyProfile({'id': 'proxy-1', 'label': 'Corp SOCKS'}),
      ];

      final resolved = resolveHostAuth(
        host,
        identities: identities,
        groupConfigs: groupConfigs,
        proxyProfiles: proxies,
      );
      expect(resolved.username, 'webadmin');
      expect(resolved.identityFileId, 'key-prod');
      expect(resolved.allowKeyAuth, isTrue);
      expect(resolved.effectiveHost.port, 2222);
      expect(resolved.effectiveHost.startupCommand, 'cd /srv');
      expect(resolved.effectiveHost.proxyProfileId, 'proxy-1');
    });

    test('empty host identityId opts out of group identity inheritance', () {
      final host = HostProfile({
        'id': 'host-1',
        'hostname': '192.0.2.21',
        'username': 'custom-user',
        'group': 'prod',
        'identityId': '',
        'authMethod': 'key',
        'authPolicyVersion': 1,
        'identityFileId': 'host-key',
      });
      final groupConfigs = [
        <String, dynamic>{
          'path': 'prod',
          'identityId': 'ident-prod',
        },
      ];
      final identities = [
        <String, dynamic>{
          'id': 'ident-prod',
          'username': 'group-user',
          'authMethod': 'password',
          'password': 'group-password',
        },
      ];

      final resolved = resolveHostAuth(
        host,
        identities: identities,
        groupConfigs: groupConfigs,
      );
      expect(resolved.username, 'custom-user');
      expect(resolved.identityFileId, 'host-key');
      expect(resolved.password, isNull);
      expect(resolved.allowKeyAuth, isTrue);
    });

    test('allows key fallback for legacy unversioned authMethod=password', () {
      final host = HostProfile({
        'id': 'host-legacy',
        'hostname': '192.0.2.30',
        'username': 'ubuntu',
        'authMethod': 'password',
        'identityFileId': 'key-1',
      });

      final resolved = resolveHostAuth(host);
      expect(resolved.allowKeyAuth, isTrue);
      expect(resolved.identityFileId, 'key-1');
    });

    test('respects explicit authPolicyVersion=1 password-only hosts', () {
      final host = HostProfile({
        'id': 'host-v1-pw',
        'hostname': '192.0.2.31',
        'username': 'ubuntu',
        'authMethod': 'password',
        'authPolicyVersion': 1,
        'identityFileId': 'key-1',
        'password': 'pw',
      });

      final resolved = resolveHostAuth(host);
      expect(resolved.allowKeyAuth, isFalse);
      expect(resolved.identityFileId, isNull);
      expect(resolved.allowPasswordAuth, isTrue);
      expect(resolved.password, 'pw');
    });

    test('allows key authentication for certificate authMethod', () {
      final host = HostProfile({
        'id': 'host-cert',
        'hostname': '192.0.2.32',
        'username': 'ubuntu',
        'authMethod': 'certificate',
        'authPolicyVersion': 1,
        'identityFileId': 'cert-key',
      });

      final resolved = resolveHostAuth(host);
      expect(resolved.allowKeyAuth, isTrue);
      expect(resolved.allowPasswordAuth, isFalse);
      expect(resolved.identityFileId, 'cert-key');
    });
  });

  group('VaultRepository identity and group secret hydration', () {
    test('strips identity/group passwords from prefs and restores on load',
        () async {
      const secureStorageChannel =
          MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      final storedSecrets = <String, String>{};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map? ?? {});
        switch (call.method) {
          case 'write':
            storedSecrets[args['key'] as String] = args['value'] as String;
            return null;
          case 'read':
            return storedSecrets[args['key'] as String];
          case 'readAll':
            return Map<String, String>.from(storedSecrets);
          case 'delete':
            storedSecrets.remove(args['key'] as String);
            return null;
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureStorageChannel, null);
      });

      SharedPreferences.setMockInitialValues({});
      final repo = await VaultRepository.open();
      final vault = VaultData(
        hosts: [
          HostProfile({
            'id': 'h1',
            'hostname': '192.0.2.50',
            'username': 'root',
            'group': 'prod/db',
            'identityId': 'id-1',
          }),
        ],
        keys: const [],
        snippets: const [],
        customGroups: const ['prod', 'prod/db'],
        extras: {
          'identities': [
            {
              'id': 'id-1',
              'label': 'Prod identity',
              'username': 'dbadmin',
              'authMethod': 'password',
              'password': 'ident-secret',
            },
          ],
          'groupConfigs': [
            {
              'path': 'prod/db',
              'password': 'group-secret',
              'telnetPassword': 'telnet-secret',
            },
          ],
        },
      );

      await repo.saveVault(vault, remote: true);
      final prefs = await SharedPreferences.getInstance();
      final rawJson =
          jsonDecode(prefs.getString('netcatty_mobile_vault_v1')!) as Map;
      final extrasRaw = rawJson;
      expect(
        (extrasRaw['identities'] as List).single['password'],
        isNull,
      );
      expect(
        (extrasRaw['groupConfigs'] as List).single['password'],
        isNull,
      );
      expect(
        (extrasRaw['groupConfigs'] as List).single['telnetPassword'],
        isNull,
      );
      expect(storedSecrets['identity.id-1.password'], 'ident-secret');

      // Re-open repository to verify cold load restores secrets from storage.
      final reopened = await VaultRepository.open();
      final loaded = await reopened.loadVault();
      final loadedIdentities = vaultIdentitiesOf(loaded);
      final loadedGroups = vaultGroupConfigsOf(loaded);
      expect(loadedIdentities.single['password'], 'ident-secret');
      expect(loadedGroups.single['password'], 'group-secret');
      expect(loadedGroups.single['telnetPassword'], 'telnet-secret');
    });
  });
}
