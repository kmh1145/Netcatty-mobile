import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/vault_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/ssh/host_auth_resolver.dart';
import 'package:netcatty_mobile/infrastructure/ssh/ssh_identity.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/widgets/host_editor.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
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

    test('inherits group username and key auth over root/password defaults',
        () {
      final host = HostProfile({
        'id': 'host-group-defaults',
        'hostname': '192.0.2.35',
        'username': 'root',
        'authMethod': 'password',
        'group': 'prod',
      });
      final groupConfigs = [
        <String, dynamic>{
          'path': 'prod',
          'username': 'ubuntu',
          'authMethod': 'key',
          'identityFileId': 'group-key',
        },
      ];

      final resolved = resolveHostAuth(host, groupConfigs: groupConfigs);
      expect(resolved.username, 'ubuntu');
      expect(resolved.identityFileId, 'group-key');
      expect(resolved.allowKeyAuth, isTrue);
      expect(resolved.allowPasswordAuth, isFalse);
    });

    test('matches synced SSH key by identityFilePaths', () async {
      final host = HostProfile({
        'id': 'host-filepath',
        'hostname': '192.0.2.36',
        'username': 'deploy',
        'identityFilePaths': const ['~/.ssh/id_deploy'],
      });
      final keys = [
        SshKeyProfile({
          'id': 'key-fp',
          'label': 'id_deploy',
          'filePath': r'C:\Users\dev\.ssh\id_deploy',
          'privateKey': unencryptedTestKey,
        }),
      ];

      final resolved = resolveHostAuth(host, keys: keys);
      expect(resolved.identityFileId, 'key-fp');
      expect(resolved.allowKeyAuth, isTrue);

      final pairs = await loadHostIdentities(resolved.effectiveHost, keys);
      expect(pairs, hasLength(1));
      expect(pairs!.single.type, 'ssh-ed25519');
    });
  });

  group('loadHostIdentities key diagnostics', () {
    test('explains desktop reference-only keys with empty privateKey', () {
      final host = HostProfile({
        'id': 'host-ref',
        'hostname': '192.0.2.40',
        'username': 'ubuntu',
        'authMethod': 'key',
        'identityFileId': 'key-ref',
      });
      final keys = [
        SshKeyProfile({
          'id': 'key-ref',
          'label': 'Mac ~/.ssh/id_ed25519',
          'source': 'reference',
          'privateKey': '',
        }),
      ];

      expect(
        () => loadHostIdentities(host, keys, requireKey: true),
        throwsA(
          isA<SshKeyException>().having(
            (e) => e.message,
            'message',
            contains('桌面端本地文件引用'),
          ),
        ),
      );
    });

    test('explains empty non-reference private keys', () {
      final host = HostProfile({
        'id': 'host-empty',
        'hostname': '192.0.2.41',
        'username': 'ubuntu',
        'identityFileId': 'key-empty',
      });
      final keys = [
        SshKeyProfile({
          'id': 'key-empty',
          'label': 'Broken Key',
          'privateKey': '   ',
        }),
      ];

      expect(
        () => loadHostIdentities(host, keys),
        throwsA(
          isA<SshKeyException>().having(
            (e) => e.message,
            'message',
            contains('内容为空'),
          ),
        ),
      );
    });

    test('explains enc:v1: encrypted credential placeholder', () {
      final host = HostProfile({
        'id': 'host-enc',
        'hostname': '192.0.2.42',
        'username': 'ubuntu',
        'identityFileId': 'key-enc',
      });
      final keys = [
        SshKeyProfile({
          'id': 'key-enc',
          'label': 'Encrypted Placeholder',
          'privateKey': 'enc:v1:djEwAAAAAAAAAAAAAAAAAAAA',
        }),
      ];

      expect(
        () => loadHostIdentities(host, keys),
        throwsA(
          isA<SshKeyException>().having(
            (e) => e.message,
            'message',
            contains('桌面端加密占位符'),
          ),
        ),
      );
    });

    test('reports missing bound key or identityFilePaths when requireKey=true',
        () {
      final missingKeyHost = HostProfile({
        'id': 'host-missing-id',
        'hostname': '192.0.2.43',
        'username': 'ubuntu',
        'authMethod': 'key',
        'identityFileId': 'nonexistent',
      });
      expect(
        () => loadHostIdentities(missingKeyHost, const [], requireKey: true),
        throwsA(
          isA<SshKeyException>().having(
            (e) => e.message,
            'message',
            contains('找不到关联的 SSH 私钥'),
          ),
        ),
      );

      final pathOnlyHost = HostProfile({
        'id': 'host-paths-only',
        'hostname': '192.0.2.44',
        'username': 'ubuntu',
        'authMethod': 'key',
        'identityFilePaths': const ['/home/user/.ssh/id_rsa'],
      });
      expect(
        () => loadHostIdentities(pathOnlyHost, const [], requireKey: true),
        throwsA(
          isA<SshKeyException>().having(
            (e) => e.message,
            'message',
            contains('本地路径私钥'),
          ),
        ),
      );
    });
  });

  group('HostEditor desktop identity editing', () {
    testWidgets(
        'preserves identityId on label-only edit and clears it on credential edit',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      final host = HostProfile({
        'id': 'host-edit',
        'label': 'Prod Box',
        'hostname': '192.0.2.60',
        'username': 'root',
        'authMethod': 'password',
        'identityId': 'ident-1',
      });
      final vault = VaultData(
        hosts: [host],
        keys: [
          SshKeyProfile({
            'id': 'key-desktop',
            'label': 'Desktop Key',
            'privateKey': unencryptedTestKey,
          }),
          SshKeyProfile({
            'id': 'key-local',
            'label': 'Mobile Key',
            'privateKey': unencryptedTestKey,
          }),
        ],
        snippets: const [],
        customGroups: const [],
        extras: {
          'identities': [
            {
              'id': 'ident-1',
              'label': 'Ops Identity',
              'username': 'ops',
              'authMethod': 'key',
              'keyId': 'key-desktop',
            },
          ],
        },
      );

      HostProfile? savedLabelOnly;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            vaultRepositoryProvider.overrideWithValue(repository),
            vaultControllerProvider.overrideWith(
              (ref) => _SeededVaultController(repository, vault),
            ),
          ],
          child: PrismAppScope(
            liquidGlassMode: 'none',
            child: MaterialApp(
              home: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    savedLabelOnly =
                        await Navigator.of(context).push<HostProfile>(
                      MaterialPageRoute(
                        builder: (_) => HostEditor(host: host),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Label-only edit preserves identityId.
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('ops'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Prod Box'),
        'Prod Box Renamed',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(savedLabelOnly, isNotNull);
      expect(savedLabelOnly!.label, 'Prod Box Renamed');
      expect(savedLabelOnly!.data['identityId'], 'ident-1');

      // Credential edit (picking Mobile Key) clears identityId & sets authPolicyVersion=1.
      HostProfile? savedCredentialEdit;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            vaultRepositoryProvider.overrideWithValue(repository),
            vaultControllerProvider.overrideWith(
              (ref) => _SeededVaultController(repository, vault),
            ),
          ],
          child: PrismAppScope(
            liquidGlassMode: 'none',
            child: MaterialApp(
              home: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    savedCredentialEdit =
                        await Navigator.of(context).push<HostProfile>(
                      MaterialPageRoute(
                        builder: (_) => HostEditor(host: host),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final keyDropdown = find.text('Desktop Key');
      await tester.scrollUntilVisible(
        keyDropdown,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(keyDropdown, warnIfMissed: false);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mobile Key').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(savedCredentialEdit, isNotNull);
      expect(savedCredentialEdit!.data.containsKey('identityId'), isFalse);
      expect(savedCredentialEdit!.identityFileId, 'key-local');
      expect(savedCredentialEdit!.data['authPolicyVersion'], 1);
      expect(savedCredentialEdit!.username, 'ops');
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

    test('strips totp.uri and groupConfigs.proxyConfig.password from prefs',
        () async {
      final storedSecrets = <String, String>{};
      const channel =
          MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final args = (call.arguments as Map?) ?? const {};
        final key = args['key']?.toString();
        switch (call.method) {
          case 'read':
            return key == null ? null : storedSecrets[key];
          case 'readAll':
            return Map<String, String>.from(storedSecrets);
          case 'write':
            if (key != null) {
              storedSecrets[key] = args['value']?.toString() ?? '';
            }
            return null;
          case 'delete':
            if (key != null) storedSecrets.remove(key);
            return null;
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      SharedPreferences.setMockInitialValues({});
      final repo = await VaultRepository.open();
      final vault = VaultData(
        hosts: [
          HostProfile({
            'id': 'h-totp',
            'label': 'MFA Host',
            'hostname': 'mfa.example.com',
            'username': 'admin',
            'port': 22,
            'totp': {
              'uri': 'otpauth://totp/MFA?secret=GEZDGNBVGY3TQOJQ',
              'autoSubmit': true,
            },
          }),
        ],
        keys: const [],
        snippets: const [],
        customGroups: const ['prod'],
        extras: {
          'groupConfigs': [
            {
              'path': 'prod',
              'proxyConfig': {
                'type': 'socks5',
                'host': 'proxy.example.com',
                'port': 1080,
                'username': 'puser',
                'password': 'group-proxy-secret',
              },
            },
          ],
        },
      );
      await repo.saveVault(vault, remote: true);
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('netcatty_mobile_vault_v1')!;
      expect(raw, isNot(contains('GEZDGNBVGY3TQOJQ')));
      expect(raw, isNot(contains('group-proxy-secret')));
      expect(
        storedSecrets['host.h-totp.totpUri'],
        'otpauth://totp/MFA?secret=GEZDGNBVGY3TQOJQ',
      );

      final reopened = await VaultRepository.open();
      final loaded = await reopened.loadVault();
      expect(
        loaded.hosts.single.totpUri,
        'otpauth://totp/MFA?secret=GEZDGNBVGY3TQOJQ',
      );
      expect(
        (vaultGroupConfigsOf(loaded).single['proxyConfig'] as Map)['password'],
        'group-proxy-secret',
      );

      await reopened.saveVault(
        loaded.copyWith(hosts: const [], extras: const {'groupConfigs': []}),
        remote: true,
      );
      expect(storedSecrets.containsKey('host.h-totp.totpUri'), isFalse);
      expect(
        storedSecrets.keys.any((k) => k.endsWith('.proxyPassword')),
        isFalse,
      );
    });
  });

  test('enc:v1: safeStorage placeholders are sanitized at auth boundaries', () {
    final v10Blob = 'v10${'A' * 32}';
    final placeholder = 'enc:v1:${base64Encode(utf8.encode(v10Blob))}';
    final resolved = resolveHostAuth(
      HostProfile({
        'id': 'h1',
        'label': 'Poisoned',
        'hostname': 'poisoned.example.com',
        'username': 'root',
        'password': placeholder,
        'telnetPassword': placeholder,
        'proxyConfig': {
          'type': 'http',
          'host': 'proxy.example.com',
          'port': 8080,
          'password': placeholder,
        },
        'totp': {'uri': placeholder},
      }),
    );
    expect(resolved.password, isNull);
    expect(resolved.totpUri, isNull);
    expect(
      (resolved.effectiveHost.data['proxyConfig'] as Map)['password'],
      isNull,
    );
    expect(resolved.effectiveHost.data['telnetPassword'], isNull);
  });
}

class _SeededVaultController extends VaultController {
  _SeededVaultController(super.repository, VaultData initial) {
    state = VaultState(data: initial, loading: false);
  }
}
