import '../../domain/models/host.dart';
import '../../domain/models/vault.dart';
import '../sync/credential_placeholder.dart';

const _sshCredentialKeys = <String>{
  'username',
  'password',
  'savePassword',
  'authMethod',
  'identityId',
  'identityFileId',
  'identityFilePaths',
};

const _emptyStringOverridesGroupDefault = <String>{
  'telnetUsername',
  'telnetPassword',
  'telnetIdentityId',
  'identityId',
};

const _inheritableKeys = <String>[
  'username',
  'password',
  'savePassword',
  'authMethod',
  'identityId',
  'identityFileId',
  'identityFilePaths',
  'port',
  'protocol',
  'deviceType',
  'agentForwarding',
  'proxyProfileId',
  'proxyConfig',
  'hostChain',
  'startupCommand',
  'startupCommandRunMode',
  'legacyAlgorithms',
  'skipEcdsaHostKey',
  'algorithms',
  'environmentVariables',
  'charset',
  'moshEnabled',
  'moshServerPath',
  'etEnabled',
  'etPort',
  'telnetEnabled',
  'telnetPort',
  'telnetIdentityId',
  'telnetUsername',
  'telnetPassword',
  'theme',
  'themeOverride',
  'fontFamily',
  'fontFamilyOverride',
  'fontSize',
  'fontSizeOverride',
  'fontWeight',
  'fontWeightOverride',
  'backspaceBehavior',
];

class ResolvedHostAuth {
  const ResolvedHostAuth({
    required this.effectiveHost,
    required this.username,
    required this.password,
    required this.identityFileId,
    required this.allowKeyAuth,
    required this.allowPasswordAuth,
    this.missingIdentityId = false,
    this.identityLabel,
    this.totpUri,
    this.totpAutoSubmit = true,
    this.totpPromptPattern,
  });

  final HostProfile effectiveHost;
  final String username;
  final String? password;
  final String? identityFileId;
  final bool allowKeyAuth;
  final bool allowPasswordAuth;
  final bool missingIdentityId;
  final String? identityLabel;
  final String? totpUri;
  final bool totpAutoSubmit;
  final String? totpPromptPattern;
}

List<Map<String, dynamic>> vaultIdentitiesOf(VaultData vault) =>
    _mapList(vault.extras['identities']);

List<Map<String, dynamic>> vaultGroupConfigsOf(VaultData vault) =>
    _mapList(vault.extras['groupConfigs']);

List<Map<String, dynamic>> _mapList(Object? raw) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((entry) => Map<String, dynamic>.from(entry))
      .toList(growable: false);
}

String? _nonEmpty(String? value) {
  if (value == null || value.isEmpty) return null;
  return value;
}

String? _nonEmptyTrimmed(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  return trimmed;
}

bool _hasNonEmptyList(Object? value) => value is List && value.isNotEmpty;

Map<String, dynamic> _sanitizeGroupConfig(Map<String, dynamic> config) {
  final copy = Map<String, dynamic>.from(config);
  final hasLegacyPasswordOnly = copy['authMethod'] == null &&
      _nonEmpty(copy['password']?.toString()) != null &&
      _nonEmpty(copy['identityId']?.toString()) == null &&
      _nonEmpty(copy['identityFileId']?.toString()) == null &&
      !_hasNonEmptyList(copy['identityFilePaths']);
  if (hasLegacyPasswordOnly) {
    copy['authMethod'] = 'password';
  }
  return copy;
}

bool _hasManualGroupSshCredentials(Map<String, dynamic> config) =>
    config['username'] != null ||
    config['password'] != null ||
    config['savePassword'] != null ||
    config['authMethod'] != null ||
    config['identityFileId'] != null ||
    config['identityFilePaths'] != null;

bool _hasManualGroupTelnetCredentials(Map<String, dynamic> config) =>
    config['telnetUsername'] != null || config['telnetPassword'] != null;

bool _hasUsableProxyProfileId(
  String? proxyProfileId,
  Set<String>? validProxyProfileIds,
) {
  if (proxyProfileId == null || proxyProfileId.isEmpty) return false;
  return validProxyProfileIds == null ||
      validProxyProfileIds.contains(proxyProfileId);
}

/// Resolves merged group defaults by walking the ancestor chain `A` -> `A/B`.
Map<String, dynamic> resolveGroupDefaults(
  String groupPath,
  List<Map<String, dynamic>> groupConfigs, {
  Set<String>? validProxyProfileIds,
}) {
  final configMap = <String, Map<String, dynamic>>{};
  for (final raw in groupConfigs) {
    final path = raw['path']?.toString();
    if (path != null && path.isNotEmpty) {
      configMap[path] = _sanitizeGroupConfig(raw);
    }
  }
  final parts = groupPath.split('/').where((part) => part.isNotEmpty).toList();
  final merged = <String, dynamic>{};

  for (var i = 0; i < parts.length; i++) {
    final ancestorPath = parts.sublist(0, i + 1).join('/');
    final config = configMap[ancestorPath];
    if (config == null) continue;

    final hasSshIdentitySetting = config['identityId'] != null;
    final hasManualSshCredentials = _hasManualGroupSshCredentials(config);
    if (hasSshIdentitySetting) {
      merged.remove('username');
      merged.remove('password');
      merged.remove('savePassword');
      merged.remove('authMethod');
      merged.remove('identityFileId');
      merged.remove('identityFilePaths');
    } else if (hasManualSshCredentials) {
      final replacesInheritedIdentity =
          _nonEmpty(merged['identityId']?.toString()) != null;
      merged.remove('identityId');
      if (replacesInheritedIdentity) {
        merged.remove('username');
        merged.remove('password');
        merged.remove('savePassword');
        merged.remove('authMethod');
        merged.remove('identityFileId');
        merged.remove('identityFilePaths');
      }
    }

    final hasTelnetIdentitySetting = config['telnetIdentityId'] != null;
    final hasManualTelnetCredentials = _hasManualGroupTelnetCredentials(config);
    if (hasTelnetIdentitySetting) {
      merged.remove('telnetUsername');
      merged.remove('telnetPassword');
    } else if (hasManualTelnetCredentials) {
      final replacesInheritedIdentity =
          _nonEmpty(merged['telnetIdentityId']?.toString()) != null;
      merged.remove('telnetIdentityId');
      if (replacesInheritedIdentity) {
        merged.remove('telnetUsername');
        merged.remove('telnetPassword');
      }
    }

    for (final entry in config.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key == 'proxyProfileId' &&
          value is String &&
          validProxyProfileIds != null &&
          !validProxyProfileIds.contains(value)) {
        merged.remove('proxyConfig');
      }
      if ((key == 'theme' && config['themeOverride'] == false) ||
          (key == 'fontFamily' && config['fontFamilyOverride'] == false) ||
          (key == 'fontSize' && config['fontSizeOverride'] == false) ||
          (key == 'fontWeight' && config['fontWeightOverride'] == false)) {
        continue;
      }
      if (key != 'path' && value != null) {
        if (key == 'proxyProfileId') merged.remove('proxyConfig');
        if (key == 'proxyConfig') merged.remove('proxyProfileId');
        merged[key] = value;
      }
    }
    if (config['themeOverride'] == false) merged.remove('themeOverride');
    if (config['fontFamilyOverride'] == false) {
      merged.remove('fontFamilyOverride');
    }
    if (config['fontSizeOverride'] == false) merged.remove('fontSizeOverride');
    if (config['fontWeightOverride'] == false) {
      merged.remove('fontWeightOverride');
    }
  }
  return merged;
}

/// Applies inherited [groupDefaults] to [host] without mutating the original.
HostProfile applyGroupDefaults(
  HostProfile host,
  Map<String, dynamic> groupDefaults, {
  Set<String>? validProxyProfileIds,
}) {
  if (groupDefaults.isEmpty) return host;
  final effective = Map<String, dynamic>.from(host.data);
  final hostIdentityId = effective['identityId']?.toString();
  final hostHasUsableProxyProfile =
      _hasUsableProxyProfileId(host.proxyProfileId, validProxyProfileIds);
  final hostUsername = _nonEmptyTrimmed(effective['username']?.toString());
  final authPolicyVersion = (effective['authPolicyVersion'] as num?)?.toInt();
  final hostHasManualSshCredentials = _nonEmpty(hostIdentityId) == null &&
      ((hostUsername != null && hostUsername != 'root') ||
          (authPolicyVersion == 1 && effective['authMethod'] != null) ||
          effective['password'] != null ||
          effective['savePassword'] == false ||
          _nonEmpty(effective['identityFileId']?.toString()) != null ||
          _hasNonEmptyList(effective['identityFilePaths']));
  final shouldSkipGroupSshCredentialBundle =
      _nonEmpty(hostIdentityId) != null ||
          (_nonEmpty(groupDefaults['identityId']?.toString()) != null &&
              (hostIdentityId == '' || hostHasManualSshCredentials));

  for (final key in _inheritableKeys) {
    if (shouldSkipGroupSshCredentialBundle &&
        _sshCredentialKeys.contains(key)) {
      continue;
    }
    if (key == 'password' && effective['savePassword'] == false) continue;
    if (key == 'proxyProfileId' &&
        (effective['proxyConfig'] != null ||
            _nonEmpty(groupDefaults['proxyProfileId']?.toString()) == null)) {
      continue;
    }
    if (key == 'proxyConfig' &&
        (effective['proxyProfileId'] != null || hostHasUsableProxyProfile)) {
      continue;
    }
    final hostValue = effective[key];
    final groupValue = groupDefaults[key];
    final emptyStringIsOverride =
        _emptyStringOverridesGroupDefault.contains(key);
    var shouldInherit =
        hostValue == null || (hostValue == '' && !emptyStringIsOverride);
    if (!shouldInherit && !hostHasManualSshCredentials) {
      if (key == 'username' &&
          hostValue == 'root' &&
          _nonEmptyTrimmed(groupValue?.toString()) != null) {
        shouldInherit = true;
      } else if (key == 'authMethod' &&
          authPolicyVersion != 1 &&
          hostValue == 'password' &&
          _nonEmpty(effective['password']?.toString()) == null &&
          _nonEmpty(groupValue?.toString()) != null) {
        shouldInherit = true;
      }
    }
    if (shouldInherit && groupValue != null) {
      effective[key] = groupValue;
    }
  }
  return HostProfile(effective);
}

/// Resolves effective SSH/Telnet credentials for [host], honoring desktop
/// `vault.extras['identities']`, `vault.extras['groupConfigs']`, and legacy
/// unversioned `authMethod: 'password'` records.
ResolvedHostAuth resolveHostAuth(
  HostProfile host, {
  List<Map<String, dynamic>> identities = const [],
  List<Map<String, dynamic>> groupConfigs = const [],
  List<ProxyProfile> proxyProfiles = const [],
  List<SshKeyProfile> keys = const [],
}) {
  final groupPath = _nonEmptyTrimmed(host.group);
  final validProxyIds = {
    for (final profile in proxyProfiles)
      if (profile.id.isNotEmpty) profile.id,
  };
  final withGroup = groupPath != null && groupConfigs.isNotEmpty
      ? applyGroupDefaults(
          host,
          resolveGroupDefaults(
            groupPath,
            groupConfigs,
            validProxyProfileIds: validProxyIds,
          ),
          validProxyProfileIds: validProxyIds,
        )
      : host;

  final identityId = _nonEmptyTrimmed(withGroup.data['identityId']?.toString());
  Map<String, dynamic>? identity;
  if (identityId != null) {
    for (final candidate in identities) {
      if (_nonEmptyTrimmed(candidate['id']?.toString()) == identityId) {
        identity = candidate;
        break;
      }
    }
  }
  final missingIdentityId = identityId != null && identity == null;
  final identityLabel = _nonEmptyTrimmed(identity?['label']?.toString());

  final username = _nonEmptyTrimmed(identity?['username']?.toString()) ??
      _nonEmptyTrimmed(withGroup.username) ??
      '';

  final identityKeyId = _nonEmptyTrimmed(identity?['keyId']?.toString()) ??
      _nonEmptyTrimmed(identity?['identityFileId']?.toString());
  final hostKeyId = _nonEmptyTrimmed(withGroup.identityFileId) ??
      _nonEmptyTrimmed(withGroup.data['keyId']?.toString());

  final rawAuthMethod = _nonEmpty(identity?['authMethod']?.toString()) ??
      _nonEmpty(withGroup.data['authMethod']?.toString());
  final authPolicyVersion =
      (withGroup.data['authPolicyVersion'] as num?)?.toInt();
  final identityHasLegacyKeyFallback = identity != null &&
      identityKeyId != null &&
      (rawAuthMethod == null ||
          (rawAuthMethod == 'password' &&
              _nonEmpty(identity['password']?.toString()) == null));
  final isLegacyPasswordDefault = identity == null &&
      authPolicyVersion != 1 &&
      rawAuthMethod == 'password' &&
      (withGroup.data['useSshAgent'] == true ||
          hostKeyId != null ||
          _hasNonEmptyList(withGroup.data['identityFilePaths']) ||
          (withGroup.data['savePassword'] != false &&
              _nonEmpty(withGroup.password) == null));

  final selectedAuthMethod =
      (isLegacyPasswordDefault || identityHasLegacyKeyFallback)
          ? null
          : (rawAuthMethod ??
              (withGroup.data['useSshAgent'] == true
                  ? 'auto'
                  : _hasNonEmptyList(withGroup.data['identityFilePaths'])
                      ? 'key'
                      : (authPolicyVersion == 1 && hostKeyId == null)
                          ? 'auto'
                          : null));

  final allowKeyAuth = selectedAuthMethod != 'password';
  final allowPasswordAuth =
      selectedAuthMethod != 'key' && selectedAuthMethod != 'certificate';

  var identityFileId = allowKeyAuth ? (identityKeyId ?? hostKeyId) : null;
  if (allowKeyAuth && identityFileId == null && keys.isNotEmpty) {
    identityFileId =
        _matchKeyByFilePaths(withGroup.data['identityFilePaths'], keys);
  }

  final identityHasPasswordKey =
      identity != null && identity.containsKey('password');
  final password = identityHasPasswordKey
      ? (_nonEmpty(sanitizeCredentialValue(identity['password']?.toString())) ??
          _nonEmpty(sanitizeCredentialValue(withGroup.password)))
      : _nonEmpty(sanitizeCredentialValue(withGroup.password));

  final effectiveData = Map<String, dynamic>.from(withGroup.data)
    ..['username'] = username;
  if (effectiveData['proxyConfig'] is Map) {
    final proxy =
        Map<String, dynamic>.from(effectiveData['proxyConfig'] as Map);
    final sanitizedProxyPassword =
        sanitizeCredentialValue(proxy['password']?.toString());
    if (sanitizedProxyPassword == null) {
      proxy.remove('password');
    } else {
      proxy['password'] = sanitizedProxyPassword;
    }
    effectiveData['proxyConfig'] = proxy;
  }
  if (effectiveData['telnetPassword'] is String) {
    final sanitizedTelnet =
        sanitizeCredentialValue(effectiveData['telnetPassword'] as String);
    if (sanitizedTelnet == null) {
      effectiveData.remove('telnetPassword');
    } else {
      effectiveData['telnetPassword'] = sanitizedTelnet;
    }
  }
  if (effectiveData['totp'] is Map) {
    final totp = Map<String, dynamic>.from(effectiveData['totp'] as Map);
    final sanitizedUri = sanitizeCredentialValue(totp['uri']?.toString());
    if (sanitizedUri == null) {
      totp.remove('uri');
    } else {
      totp['uri'] = sanitizedUri;
    }
    effectiveData['totp'] = totp;
  }
  if (identityFileId != null) {
    effectiveData['identityFileId'] = identityFileId;
  } else {
    effectiveData.remove('identityFileId');
  }
  if (password != null) {
    effectiveData['password'] = password;
  } else {
    effectiveData.remove('password');
  }

  final effectiveTotp = effectiveData['totp'];
  final totpUri =
      effectiveTotp is Map ? _nonEmpty(effectiveTotp['uri']?.toString()) : null;
  final totpAutoSubmit =
      effectiveTotp is Map ? effectiveTotp['autoSubmit'] != false : true;
  final totpPromptPattern = effectiveTotp is Map
      ? _nonEmptyTrimmed(effectiveTotp['promptPattern']?.toString())
      : null;

  return ResolvedHostAuth(
    effectiveHost: HostProfile(effectiveData),
    username: username,
    password: password,
    identityFileId: identityFileId,
    allowKeyAuth: allowKeyAuth,
    allowPasswordAuth: allowPasswordAuth,
    missingIdentityId: missingIdentityId,
    identityLabel: identityLabel,
    totpUri: totpUri,
    totpAutoSubmit: totpAutoSubmit,
    totpPromptPattern: totpPromptPattern,
  );
}

String? _matchKeyByFilePaths(
  Object? rawPaths,
  List<SshKeyProfile> keys,
) {
  if (rawPaths is! List || rawPaths.isEmpty) return null;
  final requested = <String>[
    for (final item in rawPaths)
      if (item != null && item.toString().trim().isNotEmpty)
        item.toString().replaceAll('\\', '/').trim(),
  ];
  if (requested.isEmpty) return null;

  final usableKeys = [
    for (final key in keys)
      if (key.privateKey.trim().isNotEmpty &&
          (key.data['filePath']?.toString().trim().isNotEmpty ?? false))
        key,
  ];
  if (usableKeys.isEmpty) return null;

  for (final target in requested) {
    for (final key in usableKeys) {
      final keyPath =
          key.data['filePath']!.toString().replaceAll('\\', '/').trim();
      if (keyPath == target) return key.id;
    }
  }

  for (final target in requested) {
    final targetName = _pathBasename(target);
    if (targetName.isEmpty) continue;
    final matches = [
      for (final key in usableKeys)
        if (_pathBasename(
              key.data['filePath']!.toString().replaceAll('\\', '/').trim(),
            ) ==
            targetName)
          key.id,
    ];
    if (matches.length == 1) return matches.single;
  }
  return null;
}

String _pathBasename(String normalizedPath) {
  final parts = normalizedPath.split('/');
  for (var i = parts.length - 1; i >= 0; i--) {
    if (parts[i].isNotEmpty) return parts[i];
  }
  return '';
}
