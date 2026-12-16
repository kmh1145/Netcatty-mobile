import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/ssh/host_connection_info_formatter.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/vault_screen.dart';
import 'package:netcatty_mobile/presentation/widgets/keychain_sheet.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
  });

  test('suggestedPrivateKeyFileName sanitizes label and ensures key extension',
      () {
    final key = SshKeyProfile({
      'id': 'k1',
      'label': 'Prod Bastion / Key',
      'privateKey': '---KEY---',
    });
    expect(suggestedPrivateKeyFileName(key), 'Prod_Bastion_Key.pem');

    final pemKey = SshKeyProfile({
      'id': 'k2',
      'label': 'deploy_id.key',
      'privateKey': '---KEY---',
    });
    expect(suggestedPrivateKeyFileName(pemKey), 'deploy_id.key');
  });

  test(
      'formatHostConnectionInfoForAgent includes IP, port, user, password/key filename and NEVER leaks private key PEM',
      () {
    const secretPem =
        '-----BEGIN OPENSSH PRIVATE KEY-----\nSECRET_PRIVATE_KEY_MATERIAL\n-----END OPENSSH PRIVATE KEY-----';
    const keyPassphrase = 'ultra-secret-passphrase';
    final key = SshKeyProfile({
      'id': 'k-ed',
      'label': 'Prod Key',
      'privateKey': secretPem,
      'passphrase': keyPassphrase,
    });
    final jump = HostProfile.create(
      id: 'h-jump',
      label: 'Bastion',
      hostname: '198.51.100.1',
      port: 2222,
      username: 'jumpuser',
    );
    final keyHost = HostProfile({
      ...HostProfile.create(
        id: 'h-app',
        label: 'App Server',
        hostname: '192.0.2.50',
        port: 2202,
        username: 'ubuntu',
      ).data,
      'authMethod': 'key',
      'identityFileId': 'k-ed',
      'hostChain': ['h-jump'],
    });
    final pwHost = HostProfile({
      ...HostProfile.create(
        id: 'h-pw',
        label: 'DB Box',
        hostname: '192.0.2.80',
        port: 22,
        username: 'dbadmin',
      ).data,
      'authMethod': 'password',
      'password': 'db-pass-value',
    });
    final vault = VaultData(
      hosts: [jump, keyHost, pwHost],
      keys: [key],
      snippets: const [],
      customGroups: const [],
    );

    final keyFormatted = formatHostConnectionInfoForAgent(keyHost, vault);
    expect(keyFormatted, contains('IP: 192.0.2.50'));
    expect(keyFormatted, contains('Port: 2202'));
    expect(keyFormatted, contains('Username: ubuntu'));
    expect(keyFormatted, contains('SSH Key File: Prod_Key.pem'));
    expect(keyFormatted, contains('Jump Host: jumpuser@198.51.100.1:2222'));
    expect(keyFormatted, isNot(contains('SECRET_PRIVATE_KEY_MATERIAL')));
    expect(keyFormatted, isNot(contains('BEGIN OPENSSH PRIVATE KEY')));
    expect(keyFormatted, isNot(contains(keyPassphrase)));

    final pwFormatted = formatHostConnectionInfoForAgent(pwHost, vault);
    expect(pwFormatted, contains('IP: 192.0.2.80'));
    expect(pwFormatted, contains('Username: dbadmin'));
    expect(pwFormatted, contains('Password: db-pass-value'));
  });

  testWidgets(
      'VaultScreen long-press copies connection info without private key & KeychainSheet shows private key export confirmation',
      (tester) async {
    const secretPem =
        '-----BEGIN OPENSSH PRIVATE KEY-----\nPRIVATE_BYTES_DO_NOT_COPY\n-----END OPENSSH PRIVATE KEY-----';
    final key = SshKeyProfile({
      'id': 'k-1',
      'label': 'My Server Key',
      'privateKey': secretPem,
    });
    final host = HostProfile({
      ...HostProfile.create(
        id: 'h-1',
        label: 'Web Node',
        hostname: '192.0.2.15',
        port: 2222,
        username: 'deploy',
      ).data,
      'authMethod': 'key',
      'identityFileId': 'k-1',
    });
    SharedPreferences.setMockInitialValues({});
    final repository = await VaultRepository.open();
    await repository.saveVault(
      VaultData(
        hosts: [host],
        keys: [key],
        snippets: const [],
        customGroups: const [],
      ),
    );

    String? copiedClipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedClipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: const PrismAppScope(
          liquidGlassMode: 'none',
          child: MaterialApp(home: Scaffold(body: VaultScreen())),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Web Node'));
    await tester.pumpAndSettle();
    expect(find.text('复制连接信息'), findsOneWidget);

    await tester.tap(find.text('复制连接信息'));
    await tester.pumpAndSettle();
    expect(copiedClipboard, isNotNull);
    expect(copiedClipboard, contains('IP: 192.0.2.15'));
    expect(copiedClipboard, contains('Port: 2222'));
    expect(copiedClipboard, contains('Username: deploy'));
    expect(copiedClipboard, contains('SSH Key File: My_Server_Key.pem'));
    expect(copiedClipboard, isNot(contains('PRIVATE_BYTES_DO_NOT_COPY')));

    // Verify KeychainSheet private key export button & confirmation dialog.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultRepositoryProvider.overrideWithValue(repository)],
        child: const PrismAppScope(
          liquidGlassMode: 'none',
          child: MaterialApp(home: KeychainSheet()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('key-export-private-k-1')));
    await tester.pumpAndSettle();
    expect(find.text('导出私钥？'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('key-confirm-export-private')),
      findsOneWidget,
    );
  });
}
