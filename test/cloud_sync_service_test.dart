@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'fixtures/desktop_v2_vault.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/infrastructure/sync/cloud_sync_service.dart';
import 'package:netcatty_mobile/infrastructure/sync/convergent_sync_adapter.dart';
import 'package:netcatty_mobile/infrastructure/sync/netcatty_crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final secureValues = <String, String>{};

  setUp(() {
    secureValues.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
      final arguments = Map<String, dynamic>.from(call.arguments as Map);
      final key = arguments['key']?.toString();
      switch (call.method) {
        case 'write':
          secureValues[key!] = arguments['value'].toString();
          return null;
        case 'read':
          return secureValues[key];
        case 'delete':
          secureValues.remove(key);
          return null;
        case 'deleteAll':
          secureValues.clear();
          return null;
        case 'readAll':
          return Map<String, String>.from(secureValues);
        case 'containsKey':
          return secureValues.containsKey(key);
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
  });

  test('unretained Gist writes never report success or advance the checkpoint',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.githubGist,
        endpoint: '',
        secret: 'test-token',
        resourceId: 'lost-write'));
    await repository.saveMasterPassword('sync-password');
    final file = await NetcattyCrypto.encrypt(
        vault: VaultData.empty(),
        password: 'sync-password',
        deviceId: 'pc',
        deviceName: 'PC',
        appVersion: 'test');
    var writes = 0;
    final client = MockClient((request) async {
      if (request.method == 'PATCH') {
        writes++;
        return http.Response('{}', 200);
      }
      return http.Response(
          jsonEncode({
            'files': {
              'netcatty-vault.json': {
                'content': jsonEncode(file.toJson()),
                'truncated': false,
              }
            }
          }),
          200); // No ETag, and the provider silently loses every write.
    });
    final service = CloudSyncService(repository,
        client: client, deviceId: 'phone', appVersion: 'test');
    await expectLater(
        service.synchronize(VaultData.empty().copyWith(customGroups: ['New'])),
        throwsA(isA<CloudSyncConflictException>()));
    expect(writes, 3);
    expect(await repository.loadSyncVersionCheckpoint(), isNull);
    expect((await repository.loadVault()).customGroups, isEmpty);
  });

  test(
      'a corrupt baseline stops writes rather than treating old data as a first sync',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.githubGist,
        endpoint: '',
        secret: 'test-token',
        resourceId: 'corrupt-base'));
    await repository.saveMasterPassword('sync-password');
    await repository.saveSyncVersionCheckpoint(const SyncVersionCheckpoint(
      target: 'github:corrupt-base',
      version: 1,
      vaultFingerprint: 'test',
      encryptedBase: {'meta': {}, 'payload': 'invalid'},
    ));
    var requests = 0;
    final service =
        CloudSyncService(repository, client: MockClient((request) async {
      requests++;
      return http.Response('{}', 200);
    }), deviceId: 'phone', appVersion: 'test');
    await expectLater(service.synchronize(VaultData.empty()), throwsStateError);
    expect(requests, 0);
  });

  test('v2 retry reuses durable causal writes after a lost upload response',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.githubGist,
        endpoint: '',
        secret: 'test-token',
        resourceId: 'recovery'));
    await repository.saveMasterPassword('sync-password');
    var file = await NetcattyCrypto.encrypt(
        vault: _desktopV2Vault(),
        password: 'sync-password',
        deviceId: 'pc',
        deviceName: 'PC',
        appVersion: 'test');
    await _seedCheckpoint(repository, file, 'github:recovery');
    var writes = 0;
    final client = MockClient((request) async {
      if (request.method == 'PATCH') {
        writes++;
        final json = jsonDecode(request.body) as Map;
        file = SyncedVaultFile.fromJson(
            jsonDecode(json['files']['netcatty-vault.json']['content'])
                as Map<String, dynamic>);
        throw http.ClientException('response lost');
      }
      return http.Response(
          jsonEncode({
            'files': {
              'netcatty-vault.json': {
                'content': jsonEncode(file.toJson()),
                'truncated': false,
              }
            }
          }),
          200,
          headers: {'etag': '"revision-$writes"'});
    });
    final local = _desktopV2Vault().copyWith(customGroups: ['Added']);
    final service = CloudSyncService(repository,
        client: client, deviceId: 'phone', appVersion: 'test');
    await expectLater(
        service.synchronize(local), throwsA(isA<http.ClientException>()));
    expect(await repository.loadPendingSyncReplica(), isNotNull);
    expect((await repository.loadSyncVersionCheckpoint())?.version, 1);
    final result = await service.synchronize(local);
    expect(writes, 1,
        reason: 'Same changes must not mint new dots or upload again');
    expect(result.vault.customGroups, ['Added']);
    await result.acknowledge!();
    expect(await repository.loadPendingSyncReplica(), isNull);
    expect(await repository.loadSyncVersionCheckpoint(), isNotNull);
  });

  test('unchanged Gist is revalidated with If-None-Match instead of downloaded',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.githubGist,
      endpoint: '',
      username: 'octocat',
      secret: 'token',
      resourceId: 'gist-1',
    ));
    await repository.saveMasterPassword('sync-password');
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: VaultData.empty(),
      password: 'sync-password',
      deviceId: 'remote-device',
      deviceName: 'Remote',
      appVersion: '1.3.0',
      previousVersion: 6,
    );
    final ifNoneMatch = <String?>[];
    var fullBodies = 0;
    final client = MockClient((request) async {
      ifNoneMatch.add(request.headers['if-none-match']);
      if (request.headers['if-none-match'] == '"rev-7"') {
        return http.Response('', 304);
      }
      fullBodies++;
      return http.Response(
        jsonEncode({
          'files': {
            'netcatty-vault.json': {
              'content': jsonEncode(remoteFile.toJson()),
              'truncated': false,
            },
          },
        }),
        200,
        headers: {'etag': '"rev-7"'},
      );
    });
    final service = CloudSyncService(
      repository,
      client: client,
      deviceId: 'local-device',
      appVersion: '1.3.1',
    );

    final first = await service.inspectVersions(VaultData.empty());
    final second = await service.inspectVersions(VaultData.empty());

    expect(ifNoneMatch, [null, '"rev-7"']);
    expect(fullBodies, 1);
    expect(first.cloudVersion, 7);
    expect(second.cloudVersion, 7);
  });

  test('Gist revision history does not count against the vault size limit',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.githubGist,
      endpoint: '',
      username: 'octocat',
      secret: 'token',
      resourceId: 'gist-1',
    ));
    await repository.saveMasterPassword('sync-password');
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: VaultData.empty(),
      password: 'sync-password',
      deviceId: 'remote-device',
      deviceName: 'Remote',
      appVersion: '1.3.0',
      previousVersion: 3,
    );
    var files = <String, dynamic>{
      'netcatty-vault.json': {
        'content': jsonEncode(remoteFile.toJson()),
        'truncated': false,
      },
    };
    // Every automatic sync adds a revision; thousands of them make the API
    // response far larger than the encrypted vault itself.
    final history = jsonEncode([
      for (var index = 0; index < 9000; index++)
        {'version': '$index'.padLeft(40, '0'), 'padding': 'x' * 1000},
    ]);
    expect(history.length, greaterThan(9 * 1024 * 1024));
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        return http.Response(
          '{"history":$history,"files":${jsonEncode(files)}}',
          200,
          headers: {'etag': '"revision-1"'},
        );
      }
      if (request.method == 'PATCH') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        files = body['files'] as Map<String, dynamic>;
        return http.Response('{}', 200);
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'local-device',
      appVersion: '1.3.1',
      maxResponseBytes: 8 * 1024 * 1024,
    ).push(VaultData.empty().copyWith(customGroups: ['Added']));

    expect(result.versions.cloudVersion, 5);
  });

  test('Gist update verifies the revision without If-Match on PATCH', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.githubGist,
      endpoint: '',
      username: 'octocat',
      secret: 'token',
      resourceId: 'gist-1',
    ));
    await repository.saveMasterPassword('sync-password');

    final remoteVault = VaultData.empty();
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: remoteVault,
      password: 'sync-password',
      deviceId: 'remote-device',
      deviceName: 'Remote',
      appVersion: '1.3.0',
      previousVersion: 3,
    );
    var gistResponse = jsonEncode({
      'files': {
        'netcatty-vault.json': {
          'content': jsonEncode(remoteFile.toJson()),
          'truncated': false,
        },
      },
    });
    var getCount = 0;
    var patchCount = 0;
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        getCount++;
        return http.Response(
          gistResponse,
          200,
          headers: {'etag': '"revision-1"'},
        );
      }
      if (request.method == 'PATCH') {
        patchCount++;
        expect(request.headers.containsKey('if-match'), isFalse);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final files = body['files'] as Map<String, dynamic>;
        final vaultFile = jsonDecode(
          (files['netcatty-vault.json'] as Map<String, dynamic>)['content']
              as String,
        ) as Map<String, dynamic>;
        expect((vaultFile['meta'] as Map<String, dynamic>)['version'], 5);
        gistResponse = jsonEncode({'files': files});
        return http.Response('{}', 200);
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });
    final local = VaultData.empty().copyWith(hosts: [
      HostProfile.create(
        id: 'host-1',
        label: 'Server',
        hostname: 'server.example.com',
        username: 'root',
      ),
    ]);

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'local-device',
      appVersion: '1.3.1',
    ).push(local);

    expect(getCount, 3,
        reason: 'download, revision preflight, read-back verification');
    expect(patchCount, 1);
    expect(result.versions.localVersion, 5);
    expect(result.versions.cloudVersion, 5);
    expect(result.versions.hasLocalChanges, isFalse);
    expect(await repository.loadSyncVersionCheckpoint(), isNull,
        reason: 'Do not checkpoint before local apply succeeds');
    await result.acknowledge!();
    final checkpoint = await repository.loadSyncVersionCheckpoint();
    expect(checkpoint?.target, 'github:gist-1');
    expect(checkpoint?.version, 5);
    expect(checkpoint?.encryptedBase, isNotNull);
  });

  test(
      'first v2 contact adopts an empty device but blocks stale nonempty data without a base',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.githubGist,
        endpoint: '',
        secret: 'test-token',
        resourceId: 'bootstrap'));
    await repository.saveMasterPassword('sync-password');
    final original = _desktopV2Vault();
    final deleted = updateConvergentSyncPayload(
        remote: original,
        desired: original.copyWith(hosts: []),
        deviceId: 'desktop-device',
        timestamp: 200);
    final file = await NetcattyCrypto.encrypt(
        vault: deleted,
        password: 'sync-password',
        deviceId: 'pc',
        deviceName: 'PC',
        appVersion: 'test');
    var writes = 0;
    final service = CloudSyncService(repository,
        deviceId: 'phone',
        appVersion: 'test', client: MockClient((request) async {
      if (request.method != 'GET') writes++;
      return http.Response(
          jsonEncode({
            'files': {
              'netcatty-vault.json': {
                'content': jsonEncode(file.toJson()),
                'truncated': false
              }
            }
          }),
          200);
    }));
    await expectLater(service.synchronize(original), throwsStateError);
    expect(await repository.loadSyncVersionCheckpoint(), isNull);
    final adopted = await service.synchronize(VaultData.empty());
    expect(adopted.vault.hosts, isEmpty);
    expect(writes, 0);
    await adopted.acknowledge!();
    expect(await repository.loadSyncVersionCheckpoint(), isNotNull);
  });

  test('version inspection marks a local edit as the next pending version',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    const connection = SyncConnection(
      type: SyncProviderType.githubGist,
      endpoint: '',
      secret: 'token',
      resourceId: 'gist-2',
    );
    await repository.saveSyncConnection(connection);
    await repository.saveMasterPassword('sync-password');
    final original = VaultData.empty();
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: original,
      password: 'sync-password',
      deviceId: 'remote-device',
      deviceName: 'Remote',
      appVersion: '1.3.0',
      previousVersion: 6,
    );
    var currentFile = remoteFile;
    final initialClient = MockClient((request) async {
      if (request.method == 'PATCH') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final files = body['files'] as Map<String, dynamic>;
        currentFile = SyncedVaultFile.fromJson(
          jsonDecode(
            (files['netcatty-vault.json'] as Map<String, dynamic>)['content']
                as String,
          ) as Map<String, dynamic>,
        );
        return http.Response('{}', 200);
      }
      return http.Response(
        jsonEncode({
          'files': {
            'netcatty-vault.json': {
              'content': jsonEncode(currentFile.toJson()),
              'truncated': false,
            },
          },
        }),
        200,
        headers: {'etag': '"revision-${currentFile.meta['version']}"'},
      );
    });
    final service = CloudSyncService(
      repository,
      client: initialClient,
      deviceId: 'local-device',
      appVersion: '1.3.1',
    );
    final synchronized = await service.pullAndMerge(original);
    await synchronized.acknowledge!();
    final edited = synchronized.vault.copyWith(customGroups: ['Production']);

    final versions = await service.inspectVersions(edited);

    expect(versions.baseVersion, 7);
    expect(versions.localVersion, 8);
    expect(versions.cloudVersion, 7);
    expect(versions.hasLocalChanges, isTrue);
  });

  test('future convergent cloud format fails closed without writing', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.githubGist,
      endpoint: '',
      secret: 'token',
      resourceId: 'gist-v2',
    ));
    await repository.saveMasterPassword('sync-password');
    final encrypted = await NetcattyCrypto.encrypt(
      vault: VaultData.empty(),
      password: 'sync-password',
      deviceId: 'desktop-device',
      deviceName: 'Desktop',
      appVersion: '1.4.1',
    );
    final v2 = SyncedVaultFile(
      meta: {...encrypted.meta, 'syncSchemaVersion': 3},
      payload: encrypted.payload,
    );
    var writes = 0;
    final client = MockClient((request) async {
      if (request.method != 'GET') writes++;
      return http.Response(
        jsonEncode({
          'files': {
            'netcatty-vault.json': {
              'content': jsonEncode(v2.toJson()),
              'truncated': false,
            },
          },
        }),
        200,
        headers: {'etag': '"v2"'},
      );
    });

    await expectLater(
      CloudSyncService(repository, client: client)
          .synchronize(VaultData.empty()),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('停止写入'),
        ),
      ),
    );
    expect(writes, 0);
  });

  test('desktop host and key deletions are not uploaded back from mobile',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.githubGist,
      endpoint: '',
      secret: 'token',
      resourceId: 'gist-desktop-deletion',
    ));
    await repository.saveMasterPassword('sync-password');
    final local = VaultData.empty().copyWith(
      hosts: [
        HostProfile.create(
          id: 'deleted-host',
          label: 'Deleted on desktop',
          hostname: 'deleted.example.com',
          username: 'root',
        ),
      ],
      keys: [
        SshKeyProfile({
          'id': 'deleted-key',
          'label': 'Deleted key',
          'privateKey': 'secret',
        }),
      ],
    );
    final baseFile = await NetcattyCrypto.encrypt(
      vault: local,
      password: 'sync-password',
      deviceId: 'mobile-device',
      deviceName: 'Mobile',
      appVersion: '1.4.0',
      previousVersion: 3,
    );
    await repository.saveSyncVersionCheckpoint(
      SyncVersionCheckpoint(
        target: 'github:gist-desktop-deletion',
        version: 4,
        vaultFingerprint: 'existing-base',
        encryptedBase: baseFile.toJson(),
      ),
    );
    final desktopSnapshot = local.copyWith(hosts: [], keys: []);
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: desktopSnapshot,
      password: 'sync-password',
      deviceId: 'desktop-device',
      deviceName: 'Desktop',
      appVersion: '1.4.0',
      previousVersion: 4,
    );
    var gistResponse = jsonEncode({
      'files': {
        'netcatty-vault.json': {
          'content': jsonEncode(remoteFile.toJson()),
          'truncated': false,
        },
      },
    });
    VaultData? uploadedVault;
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        return http.Response(
          gistResponse,
          200,
          headers: {'etag': '"desktop-deletion"'},
        );
      }
      if (request.method == 'PATCH') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final files = body['files'] as Map<String, dynamic>;
        final encrypted = SyncedVaultFile.fromJson(
          jsonDecode(
            (files['netcatty-vault.json'] as Map<String, dynamic>)['content']
                as String,
          ) as Map<String, dynamic>,
        );
        uploadedVault = await NetcattyCrypto.decrypt(
          encrypted,
          'sync-password',
        );
        gistResponse = jsonEncode({'files': files});
        return http.Response('{}', 200);
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-device',
      appVersion: '1.4.0',
    ).pullAndMerge(local);

    expect(result.vault.hosts, isEmpty);
    expect(result.vault.keys, isEmpty);
    expect(uploadedVault?.hosts, isEmpty);
    expect(uploadedVault?.keys, isEmpty);
    final deletions =
        ((uploadedVault!.extras['syncMeta'] as Map)['deletions'] as List)
            .cast<Map>();
    expect(
      deletions.map((entry) => '${entry['entityType']}:${entry['id']}'),
      containsAll(['hosts:deleted-host', 'keys:deleted-key']),
    );
  });

  test('Gist sync reads and preserves desktop convergent v2 vaults', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.githubGist,
      endpoint: '',
      secret: 'token',
      resourceId: 'gist-desktop-v2',
    ));
    await repository.saveMasterPassword('sync-password');
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: _desktopV2Vault(),
      password: 'sync-password',
      deviceId: 'desktop-device',
      deviceName: 'Desktop',
      appVersion: '1.4.1',
      previousVersion: 4,
    );
    var gistResponse = jsonEncode({
      'files': {
        'netcatty-vault.json': {
          'content': jsonEncode(remoteFile.toJson()),
          'truncated': false,
        },
      },
    });
    SyncedVaultFile? uploaded;
    var getCount = 0;
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        getCount++;
        return http.Response(
          gistResponse,
          200,
          headers: {'etag': '"desktop-v2"'},
        );
      }
      if (request.method == 'PATCH') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final files = body['files'] as Map<String, dynamic>;
        uploaded = SyncedVaultFile.fromJson(
          jsonDecode(
            (files['netcatty-vault.json'] as Map<String, dynamic>)['content']
                as String,
          ) as Map<String, dynamic>,
        );
        gistResponse = jsonEncode({'files': files});
        return http.Response('{}', 200);
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });
    final local = VaultData.fromJson({
      ..._desktopV2Vault().toJson(legacySyncSnapshot: true),
      'customGroups': ['Mobile'],
    });

    await _seedCheckpoint(repository, remoteFile, 'github:gist-desktop-v2');

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-device',
      appVersion: '1.4.1',
    ).synchronize(local);

    expect(getCount, 3,
        reason: 'download, revision preflight, read-back verification');
    expect(result.vault.customGroups, contains('Mobile'));
    expect(uploaded?.meta['syncSchemaVersion'], 2);
    final roundTrip = await NetcattyCrypto.decrypt(
      uploaded!,
      'sync-password',
    );
    expect(roundTrip.customGroups, contains('Mobile'));
    validateConvergentSyncPayload(roundTrip);
  });

  test('WebDAV upload uses the desktop temp PUT and MOVE replacement flow',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.webdav,
      endpoint: 'dav.example.com/netcatty',
      username: '同步用户',
      secret: '应用密码',
    ));
    await repository.saveMasterPassword('sync-password');

    final remoteFile = await NetcattyCrypto.encrypt(
      vault: VaultData.empty(),
      password: 'sync-password',
      deviceId: 'desktop-device',
      deviceName: 'Desktop',
      appVersion: '1.3.4',
      previousVersion: 3,
    );
    var canonical = <int>[...utf8.encode(jsonEncode(remoteFile.toJson()))];
    List<int>? temporary;
    var moveCount = 0;
    final expectedAuthorization =
        'Basic ${base64Encode(utf8.encode('同步用户:应用密码'))}';
    final client = MockClient((request) async {
      expect(request.url.scheme, 'https');
      expect(request.headers['authorization'], expectedAuthorization);
      expect(request.headers.containsKey('if-match'), isFalse);
      expect(request.headers.containsKey('if-none-match'), isFalse);
      if (request.method == 'GET' &&
          request.url.path.endsWith('netcatty-vault.json')) {
        return http.Response.bytes(canonical, 200, headers: {
          'content-type': 'application/json; charset=utf-8',
          'etag': '"desktop-revision"',
        });
      }
      if (request.method == 'GET' && request.url.path.endsWith('.tmp')) {
        return http.Response('', 404);
      }
      if (request.method == 'PUT' && request.url.path.endsWith('.tmp')) {
        temporary = List<int>.from(request.bodyBytes);
        return http.Response('', 201);
      }
      if (request.method == 'MOVE') {
        moveCount++;
        expect(request.headers['overwrite'], 'T');
        expect(
          request.headers['destination'],
          'https://dav.example.com/netcatty/netcatty-vault.json',
        );
        canonical = temporary!;
        return http.Response('', 201);
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });
    final local = VaultData.empty().copyWith(hosts: [
      HostProfile.create(
        id: 'mobile-host',
        label: 'Mobile server',
        hostname: 'mobile.example.com',
        username: 'root',
      ),
    ]);

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-device',
      appVersion: '1.3.4',
    ).push(local);

    expect(moveCount, 1);
    expect(result.vault.hosts.single.id, 'mobile-host');
    final uploaded = SyncedVaultFile.fromJson(
      jsonDecode(utf8.decode(canonical)) as Map<String, dynamic>,
    );
    expect(uploaded.meta['version'], 5);
  });

  test('WebDAV sync reads and preserves desktop convergent v2 vaults',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.webdav,
      endpoint: 'https://dav.example.com/netcatty/',
      username: 'user',
      secret: 'password',
    ));
    await repository.saveMasterPassword('sync-password');
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: _desktopV2Vault(),
      password: 'sync-password',
      deviceId: 'desktop-device',
      deviceName: 'Desktop',
      appVersion: '1.4.1',
      previousVersion: 4,
    );
    var canonical = <int>[...utf8.encode(jsonEncode(remoteFile.toJson()))];
    List<int>? temporary;
    SyncedVaultFile? uploaded;
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('.tmp')) {
        return http.Response('', 404);
      }
      if (request.method == 'GET' &&
          request.url.path.endsWith('netcatty-vault.json')) {
        return http.Response.bytes(
          canonical,
          200,
          headers: {'etag': '"desktop-v2"'},
        );
      }
      if (request.method == 'PUT' && request.url.path.endsWith('.tmp')) {
        temporary = List<int>.from(request.bodyBytes);
        uploaded = SyncedVaultFile.fromJson(
          jsonDecode(utf8.decode(temporary!)) as Map<String, dynamic>,
        );
        return http.Response('', 201);
      }
      if (request.method == 'MOVE') {
        canonical = temporary!;
        return http.Response('', 201);
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });
    final local = VaultData.fromJson({
      ..._desktopV2Vault().toJson(legacySyncSnapshot: true),
      'customGroups': ['Mobile'],
    });

    await _seedCheckpoint(repository, remoteFile,
        'webdav:https://dav.example.com/netcatty/netcatty-vault.json');

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-device',
      appVersion: '1.4.1',
    ).synchronize(local);

    expect(result.vault.customGroups, contains('Mobile'));
    expect(uploaded?.meta['syncSchemaVersion'], 2);
    final roundTrip = await NetcattyCrypto.decrypt(
      uploaded!,
      'sync-password',
    );
    expect(roundTrip.customGroups, contains('Mobile'));
    validateConvergentSyncPayload(roundTrip);
  });

  test('WebDAV fallback pads a shorter vault for non-truncating servers',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveSyncConnection(const SyncConnection(
      type: SyncProviderType.webdav,
      endpoint: 'https://dav.example.com/netcatty/',
      username: 'user',
      secret: 'password',
    ));
    await repository.saveMasterPassword('sync-password');

    final remoteFile = await NetcattyCrypto.encrypt(
      vault: VaultData.empty(),
      password: 'sync-password',
      deviceId: 'desktop-device',
      deviceName: 'Desktop',
      appVersion: '1.3.4',
      previousVersion: 1,
    );
    final cleanRemote = utf8.encode(jsonEncode(remoteFile.toJson()));
    var canonical = <int>[...cleanRemote, ...List<int>.filled(4096, 0x20)];
    final originalLength = canonical.length;
    var canonicalPutLength = 0;
    var canonicalPutCount = 0;
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('.tmp')) {
        return http.Response('', 404);
      }
      if (request.method == 'PUT' && request.url.path.endsWith('.tmp')) {
        return http.Response('', 201);
      }
      if (request.method == 'MOVE') return http.Response('', 405);
      if (request.method == 'DELETE') return http.Response('', 204);
      if (request.method == 'GET') {
        return http.Response.bytes(canonical, 200, headers: {
          'content-type': 'application/json; charset=utf-8',
        });
      }
      if (request.method == 'PUT') {
        final bytes = request.bodyBytes;
        canonicalPutLength = bytes.length;
        canonicalPutCount++;
        canonical = List<int>.from(bytes);
        return http.Response('', 204);
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });
    final local = VaultData.empty().copyWith(customGroups: ['Mobile']);

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-device',
      appVersion: '1.3.4',
    ).push(local);

    expect(result.vault.customGroups, contains('Mobile'));
    expect(canonicalPutCount, 1);
    expect(canonicalPutLength, greaterThanOrEqualTo(originalLength));
    expect(
      utf8.decode(canonical).trimRight().endsWith('}'),
      isTrue,
    );
  });

  test('S3 sync signs and uploads the desktop-compatible vault object',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    const connection = SyncConnection(
      type: SyncProviderType.s3,
      endpoint: 'https://minio.example.com/storage',
      region: 'us-east-1',
      bucket: 'netcatty',
      accessKeyId: 'mobile-access-key',
      secret: 'mobile-secret-key',
      sessionToken: 'temporary-session-token',
      prefix: '/vaults/user/',
    );
    await repository.saveSyncConnection(connection);
    await repository.saveMasterPassword('sync-password');

    http.Request? uploaded;
    final client = MockClient((request) async {
      expect(
        request.url.path,
        '/storage/netcatty/vaults/user/netcatty-vault.json',
      );
      expect(
        request.headers['authorization'],
        startsWith('AWS4-HMAC-SHA256 Credential=mobile-access-key/'),
      );
      expect(
          request.headers['x-amz-security-token'], 'temporary-session-token');
      expect(request.headers['x-amz-content-sha256'], isNotEmpty);
      if (request.method == 'GET') {
        return uploaded == null
            ? http.Response('', 404)
            : http.Response(uploaded!.body, 200,
                headers: {'etag': '"s3-revision"'});
      }
      if (request.method == 'PUT') {
        uploaded = request;
        return http.Response('', 200, headers: {'etag': '"s3-revision"'});
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });
    final local = VaultData.empty().copyWith(customGroups: ['S3']);

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-device',
      appVersion: '1.3.6',
    ).push(local);

    expect(uploaded, isNotNull);
    final encrypted = SyncedVaultFile.fromJson(
      jsonDecode(uploaded!.body) as Map<String, dynamic>,
    );
    expect(encrypted.meta['version'], 1);
    expect(result.versions.cloudVersion, 1);
    await result.acknowledge!();
    expect(
      (await repository.loadSyncVersionCheckpoint())?.target,
      's3:https://minio.example.com/storage|netcatty|/vaults/user/',
    );

    final stored = await repository.loadSyncConnection();
    expect(stored?.sessionToken, 'temporary-session-token');
    final preferences = await SharedPreferences.getInstance();
    final serialized = preferences.getString('netcatty_mobile_sync_v1') ?? '';
    expect(serialized, isNot(contains('mobile-secret-key')));
    expect(serialized, isNot(contains('temporary-session-token')));
  });

  test('S3 sync reads and preserves desktop convergent v2 vaults', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    const connection = SyncConnection(
      type: SyncProviderType.s3,
      endpoint: 'https://minio.example.com',
      region: 'us-east-1',
      bucket: 'netcatty',
      accessKeyId: 'access',
      secret: 'secret',
    );
    await repository.saveSyncConnection(connection);
    await repository.saveMasterPassword('sync-password');
    final remoteFile = await NetcattyCrypto.encrypt(
      vault: _desktopV2Vault(),
      password: 'sync-password',
      deviceId: 'desktop-device',
      deviceName: 'Desktop',
      appVersion: '1.4.1',
      previousVersion: 4,
    );
    SyncedVaultFile? uploaded;
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        return http.Response(
          jsonEncode((uploaded ?? remoteFile).toJson()),
          200,
          headers: {'etag': '"desktop-v2"'},
        );
      }
      if (request.method == 'PUT') {
        uploaded = SyncedVaultFile.fromJson(
          jsonDecode(request.body) as Map<String, dynamic>,
        );
        return http.Response('', 200, headers: {'etag': '"mobile-v2"'});
      }
      fail('Unexpected ${request.method} request to ${request.url}');
    });
    final local = VaultData.fromJson({
      ..._desktopV2Vault().toJson(legacySyncSnapshot: true),
      'customGroups': ['Mobile'],
    });

    await _seedCheckpoint(
        repository, remoteFile, 's3:https://minio.example.com|netcatty|');

    final result = await CloudSyncService(
      repository,
      client: client,
      deviceId: 'mobile-device',
      appVersion: '1.4.1',
    ).synchronize(local);

    expect(result.vault.customGroups, contains('Mobile'));
    expect(uploaded?.meta['syncSchemaVersion'], 2);
    final roundTrip = await NetcattyCrypto.decrypt(
      uploaded!,
      'sync-password',
    );
    expect(roundTrip.customGroups, contains('Mobile'));
    validateConvergentSyncPayload(roundTrip);
  });

  test('S3 virtual-host mode signs a bucket host connection test', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    const connection = SyncConnection(
      type: SyncProviderType.s3,
      endpoint: 's3.example.com/api',
      region: 'eu-west-1',
      bucket: 'vault-bucket',
      accessKeyId: 'access',
      secret: 'secret',
      forcePathStyle: false,
    );
    final client = MockClient((request) async {
      expect(request.method, 'HEAD');
      expect(request.url.host, 'vault-bucket.s3.example.com');
      expect(request.url.path, '/api');
      expect(request.headers['authorization'], contains('/eu-west-1/s3/'));
      return http.Response('', 200);
    });

    await CloudSyncService(repository, client: client)
        .testS3Connection(connection);
  });

  group('forcePull and forcePush', () {
    test(
        'forcePull overwrites local edits with cloud v2 backup, preserves local device data, and recovers from corrupt checkpoint',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.webdav,
        endpoint: 'https://dav.example.com/netcatty',
        username: 'alice',
        secret: 'pw',
      ));
      await repository.saveMasterPassword('sync-password');
      await repository.saveSyncVersionCheckpoint(const SyncVersionCheckpoint(
        target: 'webdav:https://dav.example.com/netcatty/netcatty-vault.json',
        version: 1,
        vaultFingerprint: 'corrupt',
        encryptedBase: {'meta': {}, 'payload': 'not-valid'},
      ));
      await repository.savePendingSyncReplica(const {'target': 'stale'});

      final remoteVault = VaultData.fromJson({
        ..._desktopV2Vault().toJson(),
        'desktopFlag': {'retained': true},
      });
      final remoteFile = await NetcattyCrypto.encrypt(
        vault: remoteVault,
        password: 'sync-password',
        deviceId: 'desktop-device',
        deviceName: 'Desktop',
        appVersion: '1.7.0',
        previousVersion: 6,
      );
      var writes = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode(remoteFile.toJson()),
            200,
            headers: {'etag': '"v7"'},
          );
        }
        writes++;
        return http.Response('', 204);
      });

      final localVault = VaultData.fromJson({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'LocallyEdited',
            'lastConnectedAt': 99999,
          },
          {
            'id': 'local-only',
            'label': 'ShouldBeDiscarded',
          },
        ],
        'keys': <dynamic>[],
        'snippets': <dynamic>[],
        'customGroups': ['LocalGroup'],
        'knownHosts': [
          {
            'hostname': 'example.com',
            'port': 22,
            'keyType': 'ssh-ed25519',
            'fingerprint': 'SHA256:local',
            'acceptedAt': 1234,
          },
        ],
      });

      final service = CloudSyncService(
        repository,
        client: client,
        deviceId: 'mobile-device',
        appVersion: '1.7.1',
      );
      final result = await service.forcePull(localVault);

      expect(writes, 0);
      expect(result.message, '强制拉取完成');
      expect(result.vault.hosts.map((h) => h.id).toList(), ['host-1']);
      expect(result.vault.hosts.single.label, 'Desktop');
      expect(result.vault.hosts.single.lastConnectedAt, 99999);
      expect(result.vault.customGroups, isEmpty);
      expect(result.vault.extras['desktopFlag'], {'retained': true});
      expect(
          result.vault.extras['knownHosts'], localVault.extras['knownHosts']);
      expect(result.vault.extras.containsKey('convergentSync'), isFalse);
      expect(result.versions.cloudVersion, 7);
      expect(result.versions.baseVersion, 7);
      expect(result.versions.hasLocalChanges, isFalse);

      await result.acknowledge!();
      expect(await repository.loadPendingSyncReplica(), isNull);
      final checkpoint = await repository.loadSyncVersionCheckpoint();
      expect(checkpoint?.version, 7);
    });

    test('forcePull throws when cloud has no backup without losing local vault',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.webdav,
        endpoint: 'https://dav.example.com/netcatty',
        username: 'alice',
        secret: 'pw',
      ));
      await repository.saveMasterPassword('sync-password');

      final client = MockClient((request) async => http.Response('', 404));
      final service = CloudSyncService(repository, client: client);
      final local = VaultData.empty().copyWith(customGroups: ['KeepMe']);

      await expectLater(
        service.forcePull(local),
        throwsA(isA<StateError>()),
      );
      expect(local.customGroups, ['KeepMe']);
    });

    test(
        'forcePush overwrites conflicting v1 remote directly even with bulk shrink',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.s3,
        endpoint: 'https://minio.example.com',
        region: 'us-east-1',
        bucket: 'netcatty',
        accessKeyId: 'access',
        secret: 'secret',
      ));
      await repository.saveMasterPassword('sync-password');

      final largeRemote = VaultData.empty().copyWith(
        hosts: [
          for (var i = 0; i < 12; i++)
            HostProfile.create(
              id: 'remote-$i',
              label: 'Remote $i',
              hostname: '10.0.0.$i',
              username: 'root',
            ),
        ],
        customGroups: ['RemoteOnlyGroup'],
      );
      var storedRemote = await NetcattyCrypto.encrypt(
        vault: largeRemote,
        password: 'sync-password',
        deviceId: 'desktop',
        deviceName: 'Desktop',
        appVersion: '1.7.0',
        previousVersion: 9,
      );
      var getCount = 0;
      var putCount = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          getCount++;
          return http.Response(
            jsonEncode(storedRemote.toJson()),
            200,
            headers: {'etag': '"etag-$getCount"'},
          );
        }
        if (request.method == 'PUT') {
          putCount++;
          storedRemote = SyncedVaultFile.fromJson(
            jsonDecode(request.body) as Map<String, dynamic>,
          );
          return http.Response('', 200, headers: {'etag': '"etag-written"'});
        }
        fail('Unexpected ${request.method}');
      });

      final local = VaultData.empty().copyWith(customGroups: ['ForcedLocal']);
      final service = CloudSyncService(
        repository,
        client: client,
        deviceId: 'mobile-device',
        appVersion: '1.7.1',
      );
      final result = await service.forcePush(local);
      await result.acknowledge!();

      expect(putCount, 1);
      expect(result.message, '强制推送完成');
      expect(result.versions.cloudVersion, 11);
      expect(storedRemote.meta['version'], 11);

      final decrypted =
          await NetcattyCrypto.decrypt(storedRemote, 'sync-password');
      expect(decrypted.hosts, isEmpty);
      expect(decrypted.customGroups, ['ForcedLocal']);
      final checkpoint = await repository.loadSyncVersionCheckpoint();
      expect(checkpoint?.version, 11);
    });

    test(
        'forcePush against v2 vault preserves schemaVersion 2 and tombstones remote-only items',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.githubGist,
        endpoint: '',
        secret: 'token',
        resourceId: 'gist-v2',
      ));
      await repository.saveMasterPassword('sync-password');

      // Remote has host-1 ('Desktop'), customGroups ['RemoteOnly'], settings {'theme': 'dark'}.
      final initialRemote = updateConvergentSyncPayload(
        remote: _desktopV2Vault(),
        desired: VaultData.fromJson({
          ..._desktopV2Vault().toJson(legacySyncSnapshot: true),
          'customGroups': ['RemoteOnly'],
          'settings': {'theme': 'dark'},
        }),
        deviceId: 'desktop-device',
        timestamp: 200,
      );
      var storedRemote = await NetcattyCrypto.encrypt(
        vault: initialRemote,
        password: 'sync-password',
        deviceId: 'desktop-device',
        deviceName: 'Desktop',
        appVersion: '1.7.0',
        previousVersion: 4,
      );

      final client = MockClient((request) async {
        if (request.method == 'PATCH') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          storedRemote = SyncedVaultFile.fromJson(
            jsonDecode(
                    body['files']['netcatty-vault.json']['content'] as String)
                as Map<String, dynamic>,
          );
          return http.Response(
            jsonEncode({
              'files': {
                'netcatty-vault.json': {
                  'content': jsonEncode(storedRemote.toJson()),
                  'truncated': false,
                },
              },
            }),
            200,
            headers: {'etag': '"rev-patched"'},
          );
        }
        return http.Response(
          jsonEncode({
            'files': {
              'netcatty-vault.json': {
                'content': jsonEncode(storedRemote.toJson()),
                'truncated': false,
              },
            },
          }),
          200,
          headers: {'etag': '"rev-get"'},
        );
      });

      // Local deletes host-1, RemoteOnly group, and settings; adds host-2.
      final local = VaultData.empty().copyWith(
        hosts: [
          HostProfile({'id': 'host-2', 'label': 'MobileOnly'}),
        ],
      );
      final service = CloudSyncService(
        repository,
        client: client,
        deviceId: 'mobile-device',
        appVersion: '1.7.1',
      );
      final result = await service.forcePush(local);
      await result.acknowledge!();

      expect(storedRemote.meta['syncSchemaVersion'], 2);
      expect(result.versions.cloudVersion, 6);
      final decrypted =
          await NetcattyCrypto.decrypt(storedRemote, 'sync-password');
      validateConvergentSyncPayload(decrypted);
      expect(decrypted.hosts.map((h) => h.id).toList(), ['host-2']);
      expect(decrypted.customGroups, isEmpty);
      expect(decrypted.extras['settings'], isNull);
    });

    test('forcePush recovers and overwrites a corrupted remote backup',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.webdav,
        endpoint: 'https://dav.example.com/netcatty',
        username: 'alice',
        secret: 'pw',
      ));
      await repository.saveMasterPassword('sync-password');

      String remoteBody = '<<<not json>>>';
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(remoteBody, 200);
        }
        if (request.method == 'MOVE') {
          return http.Response('', 204);
        }
        if (request.method == 'PUT') {
          remoteBody = request.body;
          return http.Response('', 204);
        }
        if (request.method == 'DELETE') {
          return http.Response('', 204);
        }
        fail('Unexpected ${request.method}');
      });

      final local = VaultData.empty().copyWith(customGroups: ['Recovered']);
      final service = CloudSyncService(
        repository,
        client: client,
        deviceId: 'mobile-device',
        appVersion: '1.7.1',
      );
      final result = await service.forcePush(local);
      await result.acknowledge!();

      final stored = SyncedVaultFile.fromJson(
        jsonDecode(remoteBody) as Map<String, dynamic>,
      );
      final decrypted = await NetcattyCrypto.decrypt(stored, 'sync-password');
      expect(decrypted.customGroups, ['Recovered']);
      expect(result.versions.cloudVersion, 1);
    });
  });

  group('local pendingSyncReplica fast encryption', () {
    test('v2 pendingSyncReplica uses RAW-KEY (no PBKDF2) and recovers cleanly',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.githubGist,
        endpoint: '',
        username: 'octocat',
        secret: 'token',
        resourceId: 'gist-raw',
      ));
      await repository.saveMasterPassword('sync-password');
      var file = await NetcattyCrypto.encrypt(
        vault: _desktopV2Vault(),
        password: 'sync-password',
        deviceId: 'pc',
        deviceName: 'PC',
        appVersion: 'test',
      );
      await _seedCheckpoint(repository, file, 'github:gist-raw');
      var writes = 0;
      final client = MockClient((request) async {
        if (request.method == 'PATCH') {
          writes++;
          final json = jsonDecode(request.body) as Map;
          file = SyncedVaultFile.fromJson(
              jsonDecode(json['files']['netcatty-vault.json']['content'])
                  as Map<String, dynamic>);
          throw http.ClientException('response lost');
        }
        return http.Response(
          jsonEncode({
            'files': {
              'netcatty-vault.json': {
                'content': jsonEncode(file.toJson()),
                'truncated': false,
              }
            }
          }),
          200,
          headers: {'etag': '"rev-$writes"'},
        );
      });
      final local = _desktopV2Vault().copyWith(customGroups: ['FastReplica']);
      final service = CloudSyncService(
        repository,
        client: client,
        deviceId: 'phone',
        appVersion: 'test',
      );
      await expectLater(
        service.synchronize(local),
        throwsA(isA<http.ClientException>()),
      );
      final pending = await repository.loadPendingSyncReplica();
      expect(pending, isNotNull);
      final meta = (pending!['file'] as Map)['meta'] as Map;
      expect(meta['kdf'], 'RAW-KEY');

      final recovered = await service.synchronize(local);
      expect(writes, 1);
      expect(recovered.vault.customGroups, ['FastReplica']);
      await recovered.acknowledge!();
      expect(await repository.loadPendingSyncReplica(), isNull);
    });

    test('legacy PBKDF2 pendingSyncReplica remains readable on upgrade',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = await VaultRepository.open();
      await repository.saveSyncConnection(const SyncConnection(
        type: SyncProviderType.githubGist,
        endpoint: '',
        username: 'octocat',
        secret: 'token',
        resourceId: 'gist-legacy',
      ));
      await repository.saveMasterPassword('sync-password');
      final remoteVault = _desktopV2Vault();
      var file = await NetcattyCrypto.encrypt(
        vault: remoteVault,
        password: 'sync-password',
        deviceId: 'pc',
        deviceName: 'PC',
        appVersion: 'test',
      );
      await _seedCheckpoint(repository, file, 'github:gist-legacy');
      final replica = applyConvergentLocalChanges(
        replica: remoteVault,
        baseline: remoteVault,
        local: remoteVault.copyWith(customGroups: ['LegacyPending']),
        deviceId: 'phone',
      );
      final legacyBundle = await NetcattyCrypto.encrypt(
        vault: VaultData.empty().copyWith(extras: {
          'replica': replica.toJson(),
          'baseline': remoteVault.toJson(),
        }),
        password: 'sync-password',
        deviceId: 'phone',
        deviceName: 'Phone',
        appVersion: 'test',
      );
      await repository.savePendingSyncReplica({
        'target': 'github:gist-legacy',
        'file': legacyBundle.toJson(),
      });
      final client = MockClient((request) async {
        if (request.method == 'PATCH') {
          final json = jsonDecode(request.body) as Map;
          file = SyncedVaultFile.fromJson(
              jsonDecode(json['files']['netcatty-vault.json']['content'])
                  as Map<String, dynamic>);
          return http.Response(
            jsonEncode({
              'files': {
                'netcatty-vault.json': {
                  'content': jsonEncode(file.toJson()),
                  'truncated': false,
                }
              }
            }),
            200,
            headers: {'etag': '"rev-2"'},
          );
        }
        return http.Response(
          jsonEncode({
            'files': {
              'netcatty-vault.json': {
                'content': jsonEncode(file.toJson()),
                'truncated': false,
              }
            }
          }),
          200,
          headers: {'etag': '"rev-1"'},
        );
      });
      final service = CloudSyncService(
        repository,
        client: client,
        deviceId: 'phone',
        appVersion: 'test',
      );
      final result = await service.synchronize(
        remoteVault.copyWith(customGroups: ['LegacyPending']),
      );
      expect(result.vault.customGroups, ['LegacyPending']);
      await result.acknowledge!();
      expect(await repository.loadPendingSyncReplica(), isNull);
    });
  });
}

Future<void> _seedCheckpoint(
        VaultRepository repository, SyncedVaultFile file, String target) =>
    repository.saveSyncVersionCheckpoint(SyncVersionCheckpoint(
      target: target,
      version: file.meta['version'] as int,
      vaultFingerprint: 'fixture-baseline',
      encryptedBase: file.toJson(),
    ));

VaultData _desktopV2Vault() => desktopV2Vault();
