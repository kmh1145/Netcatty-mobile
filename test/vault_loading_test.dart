import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/settings_controller.dart';
import 'package:netcatty_mobile/application/vault_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/vault_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('vault metadata and snippets are available before secret hydration',
      () async {
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Cached server',
            'hostname': '192.0.2.10',
            'username': 'root',
          },
        ],
        'keys': const [],
        'snippets': [
          {
            'id': 'snippet-1',
            'label': 'Disk usage',
            'command': 'df -h',
          },
        ],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();

    final preview = repository.loadVaultPreview();
    final controller = VaultController(repository);

    expect(preview?.hosts.single.label, 'Cached server');
    expect(preview?.snippets.single.command, 'df -h');
    expect(controller.state.loading, isTrue);
    expect(controller.state.data?.hosts.single.label, 'Cached server');
    expect(controller.state.data?.snippets.single.command, 'df -h');
  });

  test('snippet edits do not wait for or rewrite platform secrets', () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final unblockReads = Completer<Object?>();
    var secureStorageCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
      secureStorageCalls++;
      if (call.method == 'read' || call.method == 'readAll') {
        return unblockReads.future;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Slow keychain server',
            'hostname': '192.0.2.10',
            'username': 'root',
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    final loading = controller.load();
    await Future<void>.delayed(Duration.zero);
    expect(secureStorageCalls, greaterThan(0));

    await controller
        .upsertSnippet(CommandSnippet({
          'id': 'snippet-fast',
          'label': 'Fast edit',
          'command': 'uptime',
        }))
        .timeout(const Duration(milliseconds: 500));

    expect(controller.state.data?.snippets.single.id, 'snippet-fast');
    expect(
      secureStorageCalls,
      1,
      reason: 'only the active hydration may read, in one batched call',
    );
    unblockReads.complete(<String, String>{});
    await loading;
    expect(controller.state.data?.snippets.single.id, 'snippet-fast');
    expect(repository.loadVaultPreview()?.snippets.single.id, 'snippet-fast');
  });

  test('host edits keep custom group tabs synchronized', () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Server',
            'hostname': '192.0.2.10',
            'username': 'root',
            'group': 'Old group',
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': ['Old group'],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();

    final edited = controller.state.data!.hosts.single.copyWith(
      group: 'New group',
    );
    await controller.upsertHost(edited);

    expect(controller.state.data!.customGroups, ['New group']);
    expect(repository.loadVaultPreview()!.customGroups, ['New group']);
  });

  test('deleting the last host removes its unused group tab', () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Server',
            'hostname': '192.0.2.10',
            'username': 'root',
            'group': 'Temporary',
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': ['Temporary'],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();

    await controller.deleteHost('host-1');

    expect(controller.state.data!.hosts, isEmpty);
    expect(controller.state.data!.customGroups, isEmpty);
  });

  test('host edits only touch keychain entries that changed', () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'readAll') {
        return <String, String>{
          'host.host-1.password': 'secret-1',
          'host.host-2.password': 'secret-2',
        };
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          for (final id in ['host-1', 'host-2'])
            {
              'id': id,
              'label': id,
              'hostname': '192.0.2.10',
              'username': 'root',
            },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();
    expect(calls, ['readAll']);
    expect(controller.state.data!.hosts.first.password, 'secret-1');

    calls.clear();
    final host = controller.state.data!.hosts.first;
    await controller.upsertHost(host.copyWith(label: 'Renamed'));
    expect(calls, isEmpty, reason: 'no secret changed');

    await controller.upsertHost(
      HostProfile({...host.data, 'password': 'secret-new'}),
    );
    expect(calls, ['write']);
  });

  test('a late connection timestamp does not revert a host edit', () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Before edit',
            'hostname': '192.0.2.10',
            'username': 'root',
            'proxyConfig': {'type': 'http', 'host': '127.0.0.1', 'port': 8080},
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();
    final connectedCopy = controller.state.data!.hosts.single;

    final edited = HostProfile({...connectedCopy.data, 'label': 'After edit'})
      ..data.remove('proxyConfig');
    await Future.wait([
      controller.upsertHost(edited),
      controller.markConnected(connectedCopy),
    ]);

    final stored = repository.loadVaultPreview()!.hosts.single;
    expect(stored.label, 'After edit');
    expect(stored.proxyConfig, isNull);
    expect(stored.data['lastConnectedAt'], isNotNull);
    expect(controller.state.data!.hosts.single.label, 'After edit');
  });

  test('detected system info is stored without scheduling a cloud upload',
      () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Server',
            'hostname': '192.0.2.10',
            'username': 'root',
            'updatedAt': 1,
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();
    var localChanges = 0;
    final subscription = repository.localChanges.listen((_) => localChanges++);
    addTearDown(subscription.cancel);

    const fields = {'os': 'linux', 'distro': 'debian'};
    await controller.recordSystemInfo('host-1', fields);
    await controller.recordSystemInfo('host-1', fields);
    await Future<void>.delayed(Duration.zero);

    final stored = repository.loadVaultPreview()!.hosts.single;
    expect(stored.data['distro'], 'debian');
    expect(stored.data['updatedAt'], 1);
    expect(localChanges, 0);
  });

  test('concurrent upsertHost and upsertSnippet preserve both edits', () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Before',
            'hostname': '192.0.2.10',
            'username': 'root',
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();

    final host = controller.state.data!.hosts.single;
    await Future.wait([
      controller.upsertHost(host.copyWith(label: 'After')),
      controller.upsertSnippet(CommandSnippet({
        'id': 'snippet-1',
        'label': 'Status',
        'command': 'uptime',
      })),
    ]);

    final data = controller.state.data!;
    expect(data.hosts.single.label, 'After');
    expect(data.snippets.single.id, 'snippet-1');
  });

  test(
      'recordKnownHost preserves concurrent host edit and emits no localChanges',
      () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Original',
            'hostname': '192.0.2.10',
            'username': 'root',
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();

    var localChanges = 0;
    final sub = repository.localChanges.listen((_) => localChanges++);
    addTearDown(sub.cancel);

    final host = controller.state.data!.hosts.single;
    await controller.upsertHost(host.copyWith(label: 'Edited During Dialog'));
    await Future<void>.delayed(Duration.zero);
    final beforeKnownHost = localChanges;

    await controller.recordKnownHost(
      hostname: '192.0.2.10',
      port: 22,
      algorithm: 'ssh-ed25519',
      fingerprint: 'SHA256:abc',
    );
    await Future<void>.delayed(Duration.zero);

    expect(controller.state.data!.hosts.single.label, 'Edited During Dialog');
    final known = controller.state.data!.extras['knownHosts'] as List;
    expect(known, hasLength(1));
    expect((known.single as Map)['fingerprint'], 'SHA256:abc');
    expect(localChanges, beforeKnownHost);
  });

  test(
      'saveVault writes new secrets before committing JSON and deletes orphan secrets only afterwards',
      () async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final events = <String>[];
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': jsonEncode({
        'hosts': [
          {
            'id': 'host-1',
            'label': 'Old',
            'hostname': '192.0.2.1',
            'username': 'root',
          },
        ],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
      }),
    });
    final prefs = await SharedPreferences.getInstance();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
      final key = (call.arguments as Map?)?['key']?.toString() ?? '';
      if (call.method == 'readAll') {
        return <String, String>{'host.host-1.password': 'old-pass'};
      }
      if (call.method == 'write') {
        events.add('write:$key');
      } else if (call.method == 'delete') {
        final storedNow = prefs.getString('netcatty_mobile_vault_v1') ?? '';
        final hasNew = storedNow.contains('host-2');
        events.add('delete:$key:jsonCommitted=$hasNew');
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    final repository = await VaultRepository.open();
    final loaded = await repository.loadVault();
    final next = loaded.copyWith(
      hosts: [
        HostProfile({
          'id': 'host-2',
          'label': 'New',
          'hostname': '192.0.2.2',
          'username': 'root',
          'password': 'new-pass',
        }),
      ],
    );
    await repository.saveVault(next);

    final writeIdx = events.indexOf('write:host.host-2.password');
    final deleteEntry =
        events.firstWhere((e) => e.startsWith('delete:host.host-1.password'));
    final deleteIdx = events.indexOf(deleteEntry);
    expect(writeIdx, greaterThanOrEqualTo(0));
    expect(deleteIdx, greaterThan(writeIdx));
    expect(deleteEntry, endsWith('jsonCommitted=true'));
    expect(repository.hasVaultBackup, isTrue);
  });

  testWidgets(
      'corrupted vault blocks writes, shows error state in VaultScreen, and restores from backup',
      (tester) async {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
    });
    final backupJson = jsonEncode({
      'hosts': [
        {
          'id': 'host-backup',
          'label': 'Recovered server',
          'hostname': '192.0.2.99',
          'username': 'root',
        },
      ],
      'keys': const [],
      'snippets': const [],
      'customGroups': const [],
    });
    SharedPreferences.setMockInitialValues({
      'netcatty_mobile_vault_v1': '{broken-json',
      'netcatty_mobile_vault_v1_bak': backupJson,
    });
    final repository = await VaultRepository.open();
    final controller = VaultController(repository);
    await controller.load();

    expect(controller.state.error, isNotNull);
    expect(controller.state.data, isNull);
    await expectLater(
      controller.upsertSnippet(CommandSnippet({
        'id': 's1',
        'label': 'Test',
        'command': 'ls',
      })),
      throwsA(anything),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: Scaffold(body: VaultScreen())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('无法读取保险库'), findsOneWidget);
    expect(find.byKey(const ValueKey('vault-restore-backup')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('vault-restore-backup')));
    await tester.pumpAndSettle();

    expect(find.text('无法读取保险库'), findsNothing);
    expect(find.text('Recovered server'), findsOneWidget);
  });

  test('concurrent SettingsController toggles retain both changes', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    final controller = SettingsController(repository);

    await Future.wait([
      controller.updateHostTapConnects(false),
      controller.updateTerminalTapToKeyboard(false),
    ]);

    expect(controller.state.hostTapConnects, isFalse);
    expect(controller.state.terminalTapToKeyboard, isFalse);
    final reloaded = await repository.loadSettings();
    expect(reloaded.hostTapConnects, isFalse);
    expect(reloaded.terminalTapToKeyboard, isFalse);
  });
}
