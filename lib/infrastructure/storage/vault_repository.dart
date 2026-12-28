import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models/host.dart';
import '../../domain/models/settings.dart';
import '../../domain/models/vault.dart';
import 'background_image_service.dart';
import '../ai/ai_workspace.dart';
import '../ssh/host_auth_resolver.dart';
import '../sync/netcatty_crypto.dart';

final vaultRepositoryProvider = Provider<VaultRepository>(
  (ref) => throw StateError('VaultRepository has not been initialized'),
);

enum VaultChangeOrigin { local, remote }

class VaultChange {
  const VaultChange(this.vault, this.origin);

  final VaultData vault;
  final VaultChangeOrigin origin;
}

class VaultRepository {
  VaultRepository._(
    this._preferences,
    this._secureStorage,
    this._backgroundImageService,
  );

  static const _vaultKey = 'netcatty_mobile_vault_v1';
  static const _vaultBackupKey = 'netcatty_mobile_vault_v1_bak';
  static const _settingsKey = 'netcatty_mobile_settings_v1';
  static const _syncKey = 'netcatty_mobile_sync_v1';
  static const _syncVersionKey = 'netcatty_mobile_sync_version_v1';
  static const _syncReplicaKey = 'netcatty_mobile_pending_sync_v2';
  static const _masterPasswordKey = 'netcatty.mobile.sync.masterPassword';
  static const _localReplicaKey = 'netcatty.mobile.sync.localReplicaKey';
  static const _aiApiKey = 'netcatty.mobile.ai.apiKey';
  static const _deviceIdKey = 'netcatty_mobile_device_id_v1';
  Uint8List? _cachedLocalReplicaKey;

  final SharedPreferences _preferences;
  SharedPreferences get preferences => _preferences;
  final FlutterSecureStorage _secureStorage;
  final BackgroundImageService _backgroundImageService;
  final _changes = StreamController<VaultChange>.broadcast();
  late final aiWorkspace = AiWorkspace(
    read: (key) =>
        _secureStorage.read(key: 'netcatty.mobile.ai.workspace.$key'),
    write: (key, value) => value == null
        ? _secureStorage.delete(key: 'netcatty.mobile.ai.workspace.$key')
        : _secureStorage.write(
            key: 'netcatty.mobile.ai.workspace.$key', value: value),
  );
  VaultData? _cachedVault;
  Future<VaultData>? _vaultLoad;
  bool _vaultSecretsLoaded = false;

  /// Keychain contents of vault secrets (host./key./proxy. entries) as last
  /// read or written, or null while unknown. saveVault() uses it to skip
  /// unchanged values: it used to rewrite every secret of every host on each
  /// edit, hundreds of sequential keychain calls that made saves slow enough
  /// for a second edit to start from stale data and overwrite the first.
  Map<String, String>? _persistedSecrets;

  static bool _isVaultSecretKey(String key) =>
      key.startsWith('host.') ||
      key.startsWith('key.') ||
      key.startsWith('proxy.') ||
      key.startsWith('identity.') ||
      key.startsWith('group.');

  static String _groupSecretPrefix(String path) =>
      'group.${base64Url.encode(utf8.encode(path))}';

  static Future<VaultRepository> open({
    BackgroundImageService? backgroundImageService,
  }) async {
    final repository = VaultRepository._(
      await SharedPreferences.getInstance(),
      const FlutterSecureStorage(
        aOptions: AndroidOptions(encryptedSharedPreferences: true),
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.first_unlock_this_device,
        ),
      ),
      backgroundImageService ?? BackgroundImageService(),
    );
    repository.loadVaultPreview();
    return repository;
  }

  Stream<VaultData> get changes => _changes.stream.map((event) => event.vault);

  /// Emits only user-originated mutations. Cloud sync listens to this stream
  /// so applying a downloaded vault never schedules an upload loop.
  Stream<VaultData> get localChanges => _changes.stream
      .where((event) => event.origin == VaultChangeOrigin.local)
      .map((event) => event.vault);

  /// Returns the non-secret part of the vault directly from the in-memory
  /// preferences snapshot. This lets list-oriented screens render without
  /// waiting for platform keychain calls.
  VaultData? loadVaultPreview() {
    if (_cachedVault != null) return _cachedVault;
    try {
      return _cachedVault = _readStoredVault();
    } on Object {
      return null;
    }
  }

  Future<VaultData> loadVault() {
    if (_vaultSecretsLoaded && _cachedVault != null) {
      return Future.value(_cachedVault);
    }
    final active = _vaultLoad;
    if (active != null) return active;
    final operation = _loadVaultWithSecrets();
    _vaultLoad = operation;
    return operation.whenComplete(() {
      if (identical(_vaultLoad, operation)) _vaultLoad = null;
    });
  }

  VaultData _readStoredVault() {
    final raw = _preferences.getString(_vaultKey);
    if (raw == null) return VaultData.empty();
    return VaultData.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<VaultData> _loadVaultWithSecrets() async {
    final vault = _cachedVault ?? _readStoredVault();
    final identities = vaultIdentitiesOf(vault);
    final groupConfigs = vaultGroupConfigsOf(vault);
    final hasSecrets = vault.hosts.isNotEmpty ||
        vault.keys.isNotEmpty ||
        vault.proxyProfiles.isNotEmpty ||
        identities.isNotEmpty ||
        groupConfigs.isNotEmpty;
    // One batched keychain query instead of one platform call per secret,
    // which made the first host tap noticeably slow on iOS. An empty vault
    // has nothing to hydrate and skips the keychain entirely.
    if (!hasSecrets) _persistedSecrets = <String, String>{};
    final all = hasSecrets ? await _readAllVaultSecrets() : null;
    Future<String?> read(String key) async {
      if (all != null) return all[key];
      try {
        return await _secureStorage.read(key: key);
      } on Object {
        return null;
      }
    }

    await Future.wait([
      ...vault.hosts.map((host) => _loadHostSecrets(host, read)),
      ...vault.keys.map((key) => _loadKeySecrets(key, read)),
      ...vault.proxyProfiles.map((profile) => _loadProxySecrets(profile, read)),
      if (identities.isNotEmpty) _loadExtraIdentitiesSecrets(vault, read),
      if (groupConfigs.isNotEmpty) _loadExtraGroupSecrets(vault, read),
    ]);
    // A metadata-only edit (for example a snippet mutation) may complete while
    // platform keychain reads are still in flight. Keep that newer snapshot;
    // its host/key objects already received the hydrated secrets above.
    final latest = _cachedVault;
    final result = latest != null && !identical(latest, vault) ? latest : vault;
    _cachedVault = result;
    _vaultSecretsLoaded = true;
    return result;
  }

  Future<Map<String, String>?> _readAllVaultSecrets() async {
    try {
      final all = await _secureStorage.readAll();
      final secrets = <String, String>{
        for (final entry in all.entries)
          if (_isVaultSecretKey(entry.key)) entry.key: entry.value,
      };
      _persistedSecrets = Map.of(secrets);
      return secrets;
    } on Object {
      // Fall back to per-item reads; saves then write through as before.
      _persistedSecrets = null;
      return null;
    }
  }

  Future<void> _loadHostSecrets(
    HostProfile host,
    Future<String?> Function(String key) read,
  ) async {
    final values = await Future.wait([
      read('host.${host.id}.password'),
      read('host.${host.id}.telnetPassword'),
      read('host.${host.id}.proxyPassword'),
      read('host.${host.id}.totpUri'),
    ]);
    final password = values[0];
    final telnet = values[1];
    final proxyPassword = values[2];
    final totpUri = values[3];
    if (password != null) host.data['password'] = password;
    if (telnet != null) host.data['telnetPassword'] = telnet;
    if (proxyPassword != null && host.data['proxyConfig'] is Map) {
      host.data['proxyConfig'] = {
        ...Map<String, dynamic>.from(host.data['proxyConfig'] as Map),
        'password': proxyPassword,
      };
    }
    if (totpUri != null) {
      final existing = host.data['totp'];
      host.data['totp'] = {
        if (existing is Map) ...Map<String, dynamic>.from(existing),
        'uri': totpUri,
      };
    }
  }

  Future<void> _loadKeySecrets(
    SshKeyProfile key,
    Future<String?> Function(String key) read,
  ) async {
    final values = await Future.wait([
      read('key.${key.id}.private'),
      read('key.${key.id}.passphrase'),
    ]);
    final privateKey = values[0];
    final passphrase = values[1];
    if (privateKey != null) key.data['privateKey'] = privateKey;
    if (passphrase != null) key.data['passphrase'] = passphrase;
  }

  Future<void> _loadProxySecrets(
    ProxyProfile profile,
    Future<String?> Function(String key) read,
  ) async {
    final password = await read('proxy.${profile.id}.password');
    if (password != null && profile.data['config'] is Map) {
      profile.data['config'] = {
        ...Map<String, dynamic>.from(profile.data['config'] as Map),
        'password': password,
      };
    }
  }

  Future<void> _loadExtraIdentitiesSecrets(
    VaultData vault,
    Future<String?> Function(String key) read,
  ) async {
    final raw = vault.extras['identities'];
    if (raw is! List) return;
    final hydrated = <dynamic>[];
    for (final item in raw) {
      if (item is! Map) {
        hydrated.add(item);
        continue;
      }
      final copy = Map<String, dynamic>.from(item);
      final id = copy['id']?.toString() ?? '';
      if (id.isNotEmpty) {
        final password = await read('identity.$id.password');
        if (password != null) copy['password'] = password;
      }
      hydrated.add(copy);
    }
    vault.extras['identities'] = hydrated;
  }

  Future<void> _loadExtraGroupSecrets(
    VaultData vault,
    Future<String?> Function(String key) read,
  ) async {
    final raw = vault.extras['groupConfigs'];
    if (raw is! List) return;
    final hydrated = <dynamic>[];
    for (final item in raw) {
      if (item is! Map) {
        hydrated.add(item);
        continue;
      }
      final copy = Map<String, dynamic>.from(item);
      final path = copy['path']?.toString() ?? '';
      if (path.isNotEmpty) {
        final prefix = _groupSecretPrefix(path);
        final values = await Future.wait([
          read('$prefix.password'),
          read('$prefix.telnetPassword'),
          read('$prefix.proxyPassword'),
        ]);
        if (values[0] != null) copy['password'] = values[0];
        if (values[1] != null) copy['telnetPassword'] = values[1];
        if (values[2] != null && copy['proxyConfig'] is Map) {
          copy['proxyConfig'] = {
            ...Map<String, dynamic>.from(copy['proxyConfig'] as Map),
            'password': values[2],
          };
        }
      }
      hydrated.add(copy);
    }
    vault.extras['groupConfigs'] = hydrated;
  }

  bool get hasVaultBackup =>
      _preferences.getString(_vaultBackupKey)?.isNotEmpty == true;

  Future<VaultData> restoreVaultFromBackup() async {
    final backupRaw = _preferences.getString(_vaultBackupKey);
    if (backupRaw == null || backupRaw.isEmpty) {
      throw StateError('No vault backup available');
    }
    // Validate JSON structure before overwriting the active vault key.
    VaultData.fromJson(jsonDecode(backupRaw) as Map<String, dynamic>);
    await _preferences.setString(_vaultKey, backupRaw);
    _cachedVault = null;
    _vaultSecretsLoaded = false;
    return loadVault();
  }

  Future<void> saveVault(VaultData vault, {bool remote = false}) async {
    final activeLoad = _vaultLoad;
    if (activeLoad != null) await activeLoad;
    final previousRaw = _preferences.getString(_vaultKey);
    VaultData? previous;
    if (previousRaw != null) {
      try {
        previous = VaultData.fromJson(
          jsonDecode(previousRaw) as Map<String, dynamic>,
        );
      } on Object {
        previous = null;
      }
    }
    // 1. Write all current/new secrets first so a failure never leaves the
    //    active vault referencing deleted keychain entries.
    for (final host in vault.hosts) {
      await _writeSecret('host.${host.id}.password', host.password);
      await _writeSecret(
        'host.${host.id}.telnetPassword',
        host.data['telnetPassword']?.toString(),
      );
      final proxy = host.proxyConfig;
      await _writeSecret('host.${host.id}.proxyPassword', proxy?.password);
      final totp = host.data['totp'];
      await _writeSecret(
        'host.${host.id}.totpUri',
        totp is Map ? totp['uri']?.toString() : null,
      );
    }
    for (final key in vault.keys) {
      await _writeSecret('key.${key.id}.private', key.privateKey);
      await _writeSecret('key.${key.id}.passphrase', key.passphrase);
    }
    for (final profile in vault.proxyProfiles) {
      final config = profile.config;
      await _writeSecret('proxy.${profile.id}.password', config?.password);
    }
    for (final identity in vaultIdentitiesOf(vault)) {
      final id = identity['id']?.toString() ?? '';
      if (id.isNotEmpty) {
        await _writeSecret(
          'identity.$id.password',
          identity['password']?.toString(),
        );
      }
    }
    for (final config in vaultGroupConfigsOf(vault)) {
      final path = config['path']?.toString() ?? '';
      if (path.isNotEmpty) {
        final prefix = _groupSecretPrefix(path);
        await _writeSecret(
          '$prefix.password',
          config['password']?.toString(),
        );
        await _writeSecret(
          '$prefix.telnetPassword',
          config['telnetPassword']?.toString(),
        );
        final groupProxy = config['proxyConfig'];
        await _writeSecret(
          '$prefix.proxyPassword',
          groupProxy is Map ? groupProxy['password']?.toString() : null,
        );
      }
    }
    // 2. Back up the previous valid JSON, then commit the new vault JSON.
    if (previousRaw != null && previous != null) {
      await _preferences.setString(_vaultBackupKey, previousRaw);
    }
    final sanitized = _withoutSecrets(vault);
    await _preferences.setString(_vaultKey, jsonEncode(sanitized.toJson()));
    // 3. Delete orphan secrets only after the new vault JSON is persisted.
    if (previous != null) {
      final hostIds = vault.hosts.map((value) => value.id).toSet();
      final keyIds = vault.keys.map((value) => value.id).toSet();
      final proxyIds = vault.proxyProfiles.map((value) => value.id).toSet();
      for (final host in previous.hosts.where(
        (value) => !hostIds.contains(value.id),
      )) {
        await _writeSecret('host.${host.id}.password', null);
        await _writeSecret('host.${host.id}.telnetPassword', null);
        await _writeSecret('host.${host.id}.proxyPassword', null);
        await _writeSecret('host.${host.id}.totpUri', null);
      }
      for (final proxy in previous.proxyProfiles.where(
        (value) => !proxyIds.contains(value.id),
      )) {
        await _writeSecret('proxy.${proxy.id}.password', null);
      }
      for (final key in previous.keys.where(
        (value) => !keyIds.contains(value.id),
      )) {
        await _writeSecret('key.${key.id}.private', null);
        await _writeSecret('key.${key.id}.passphrase', null);
      }
      final identityIds = vaultIdentitiesOf(vault)
          .map((value) => value['id']?.toString() ?? '')
          .where((value) => value.isNotEmpty)
          .toSet();
      for (final identity in vaultIdentitiesOf(previous)) {
        final id = identity['id']?.toString() ?? '';
        if (id.isNotEmpty && !identityIds.contains(id)) {
          await _writeSecret('identity.$id.password', null);
        }
      }
      final groupPaths = vaultGroupConfigsOf(vault)
          .map((value) => value['path']?.toString() ?? '')
          .where((value) => value.isNotEmpty)
          .toSet();
      for (final config in vaultGroupConfigsOf(previous)) {
        final path = config['path']?.toString() ?? '';
        if (path.isNotEmpty && !groupPaths.contains(path)) {
          final prefix = _groupSecretPrefix(path);
          await _writeSecret('$prefix.password', null);
          await _writeSecret('$prefix.telnetPassword', null);
          await _writeSecret('$prefix.proxyPassword', null);
        }
      }
    }
    _cachedVault = vault;
    _vaultSecretsLoaded = true;
    _changes.add(VaultChange(
      vault,
      remote ? VaultChangeOrigin.remote : VaultChangeOrigin.local,
    ));
  }

  /// Persists fields that never contain credentials without touching the
  /// platform keychain. This is intentionally limited to controller paths that
  /// only change snippets or other known non-secret metadata.
  Future<void> saveVaultMetadata(VaultData vault, {bool remote = false}) async {
    final previousCache = _cachedVault;
    _cachedVault = vault;
    try {
      final previousRaw = _preferences.getString(_vaultKey);
      if (previousRaw != null && previousRaw.isNotEmpty) {
        await _preferences.setString(_vaultBackupKey, previousRaw);
      }
      final sanitized = _withoutSecrets(vault);
      await _preferences.setString(_vaultKey, jsonEncode(sanitized.toJson()));
      _changes.add(VaultChange(
        vault,
        remote ? VaultChangeOrigin.remote : VaultChangeOrigin.local,
      ));
    } on Object {
      if (identical(_cachedVault, vault)) _cachedVault = previousCache;
      rethrow;
    }
  }

  VaultData _withoutSecrets(VaultData vault) {
    final sanitized = VaultData.fromJson(vault.toJson());
    for (final host in sanitized.hosts) {
      host.data.remove('password');
      host.data.remove('telnetPassword');
      if (host.data['proxyConfig'] is Map) {
        host.data['proxyConfig'] =
            Map<String, dynamic>.from(host.data['proxyConfig'] as Map)
              ..remove('password');
      }
      if (host.data['totp'] is Map) {
        host.data['totp'] = Map<String, dynamic>.from(host.data['totp'] as Map)
          ..remove('uri');
      }
    }
    for (final key in sanitized.keys) {
      key.data['privateKey'] = '';
      key.data.remove('passphrase');
    }
    for (final profile in sanitized.proxyProfiles) {
      if (profile.data['config'] is Map) {
        profile.data['config'] =
            Map<String, dynamic>.from(profile.data['config'] as Map)
              ..remove('password');
      }
    }
    final rawIdentities = sanitized.extras['identities'];
    if (rawIdentities is List) {
      sanitized.extras['identities'] = [
        for (final item in rawIdentities)
          if (item is Map)
            (Map<String, dynamic>.from(item)..remove('password'))
          else
            item,
      ];
    }
    final rawGroupConfigs = sanitized.extras['groupConfigs'];
    if (rawGroupConfigs is List) {
      sanitized.extras['groupConfigs'] = [
        for (final item in rawGroupConfigs)
          if (item is Map)
            () {
              final copy = Map<String, dynamic>.from(item)
                ..remove('password')
                ..remove('telnetPassword');
              if (copy['proxyConfig'] is Map) {
                copy['proxyConfig'] =
                    Map<String, dynamic>.from(copy['proxyConfig'] as Map)
                      ..remove('password');
              }
              return copy;
            }()
          else
            item,
      ];
    }
    return sanitized;
  }

  /// Stored settings read synchronously from the already-open preferences,
  /// without resolving the background image path. Used for the first frame:
  /// starting from the defaults (dark theme) and switching once the async
  /// load finished animated the theme and flashed grey on every launch.
  AppSettings loadSettingsPreview() {
    final raw = _preferences.getString(_settingsKey);
    if (raw == null) return const AppSettings();
    try {
      return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      return const AppSettings();
    }
  }

  Future<AppSettings> loadSettings() async {
    final raw = _preferences.getString(_settingsKey);
    if (raw == null) return const AppSettings();
    final settings = AppSettings.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    String resolvedPath;
    try {
      resolvedPath = await _backgroundImageService.resolveStoredPath(
        settings.customBackgroundPath,
      );
    } on Object {
      return settings;
    }
    final resolved = resolvedPath == settings.customBackgroundPath
        ? settings
        : settings.copyWith(customBackgroundPath: resolvedPath);
    var portablePath = settings.customBackgroundPath;
    if (!portablePath.startsWith(BackgroundImageService.managedPathPrefix)) {
      try {
        portablePath = await _backgroundImageService.toStoredPath(resolvedPath);
      } on Object {
        return resolved;
      }
    }
    if (portablePath != settings.customBackgroundPath) {
      await _preferences.setString(
        _settingsKey,
        jsonEncode(
          resolved.copyWith(customBackgroundPath: portablePath).toJson(),
        ),
      );
    }
    return resolved;
  }

  Future<void> saveSettings(AppSettings settings) async {
    var portablePath = settings.customBackgroundPath;
    try {
      portablePath = await _backgroundImageService.toStoredPath(portablePath);
    } on Object {
      // Keep settings writable if the platform storage API is unavailable.
    }
    final persisted = settings.copyWith(customBackgroundPath: portablePath);
    await _preferences.setString(_settingsKey, jsonEncode(persisted.toJson()));
  }

  Future<SyncConnection?> loadSyncConnection() async {
    final raw = _preferences.getString(_syncKey);
    if (raw == null) return null;
    final connection = SyncConnection.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    final secret = await _secureStorage.read(key: 'sync.provider.secret');
    final sessionToken =
        await _secureStorage.read(key: 'sync.provider.sessionToken');
    return connection.copyWith(secret: secret, sessionToken: sessionToken);
  }

  Future<void> saveSyncConnection(SyncConnection connection) async {
    await _preferences.setString(_syncKey, jsonEncode(connection.toJson()));
    await _writeSecret('sync.provider.secret', connection.secret);
    await _writeSecret(
      'sync.provider.sessionToken',
      connection.sessionToken,
    );
  }

  Future<SyncVersionCheckpoint?> loadSyncVersionCheckpoint() async {
    final raw = _preferences.getString(_syncVersionKey);
    if (raw == null) return null;
    try {
      final checkpoint = SyncVersionCheckpoint.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      return checkpoint.target.isEmpty ||
              checkpoint.version < 0 ||
              checkpoint.vaultFingerprint.isEmpty
          ? null
          : checkpoint;
    } on Object {
      return null;
    }
  }

  Future<void> saveSyncVersionCheckpoint(
    SyncVersionCheckpoint checkpoint,
  ) =>
      _preferences.setString(
        _syncVersionKey,
        jsonEncode(checkpoint.toJson()),
      );

  Future<void> clearSyncVersionCheckpoint() =>
      _preferences.remove(_syncVersionKey);

  // Contains only an encrypted replica/baseline bundle, never plaintext secrets.
  Future<Map<String, dynamic>?> loadPendingSyncReplica() async {
    final raw = _preferences.getString(_syncReplicaKey);
    return raw == null
        ? null
        : Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  Future<void> savePendingSyncReplica(Map<String, dynamic> value) =>
      _preferences.setString(_syncReplicaKey, jsonEncode(value));

  Future<void> clearPendingSyncReplica() =>
      _preferences.remove(_syncReplicaKey);

  Future<Uint8List> readOrCreateLocalReplicaKey() async {
    final cached = _cachedLocalReplicaKey;
    if (cached != null) return cached;
    try {
      final stored = await _secureStorage.read(key: _localReplicaKey);
      if (stored != null && stored.isNotEmpty) {
        final decoded = base64Decode(stored);
        if (decoded.length == 32) {
          _cachedLocalReplicaKey = decoded;
          return decoded;
        }
      }
    } on Object {
      // Regenerate below if unreadable.
    }
    final created = NetcattyCrypto.generateRawKey();
    try {
      await _secureStorage.write(
        key: _localReplicaKey,
        value: base64Encode(created),
      );
    } on Object {
      // Keep usable in memory if platform secure storage is unavailable.
    }
    _cachedLocalReplicaKey = created;
    return created;
  }

  Future<String?> readMasterPassword() =>
      _secureStorage.read(key: _masterPasswordKey);
  Future<void> saveMasterPassword(String? value) =>
      _writeSecret(_masterPasswordKey, value);
  Future<String?> readAiApiKey() => _secureStorage.read(key: _aiApiKey);
  Future<void> saveAiApiKey(String? value) => _writeSecret(_aiApiKey, value);

  Future<String> readOrCreateDeviceId() async {
    final existing = _preferences.getString(_deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final created = const Uuid().v4();
    await _preferences.setString(_deviceIdKey, created);
    return created;
  }

  Future<void> _writeSecret(String key, String? value) async {
    final next = value == null || value.isEmpty ? null : value;
    final known = _isVaultSecretKey(key) ? _persistedSecrets : null;
    // A missing entry in a known snapshot means "not in the keychain".
    if (known != null && known[key] == next) return;
    if (next == null) {
      await _secureStorage.delete(key: key);
      known?.remove(key);
    } else {
      await _secureStorage.write(key: key, value: next);
      known?[key] = next;
    }
  }
}
