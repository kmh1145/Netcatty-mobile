import 'dart:convert';

import 'server_stats.dart';

enum HostProtocol { ssh, telnet, mosh }

enum HostAuthMethod { auto, password, key }

enum ProxyType { http, socks5 }

class ProxyConfig {
  const ProxyConfig({
    required this.type,
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  factory ProxyConfig.fromJson(Map<String, dynamic> json) => ProxyConfig(
        type: ProxyType.values.firstWhere(
          (value) => value.name == json['type'],
          orElse: () => ProxyType.http,
        ),
        host: json['host']?.toString() ?? '',
        port: (json['port'] as num?)?.toInt() ?? 0,
        username: json['username']?.toString(),
        password: json['password']?.toString(),
      );

  final ProxyType type;
  final String host;
  final int port;
  final String? username;
  final String? password;

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'host': host,
        'port': port,
        if (username?.isNotEmpty == true) 'username': username,
        if (password?.isNotEmpty == true) 'password': password,
      };
}

class ProxyProfile {
  ProxyProfile(Map<String, dynamic> value)
      : data = Map<String, dynamic>.from(value);

  final Map<String, dynamic> data;
  String get id => data['id']?.toString() ?? '';
  String get label => data['label']?.toString() ?? 'Proxy';
  ProxyConfig? get config {
    final value = data['config'];
    return value is Map
        ? ProxyConfig.fromJson(Map<String, dynamic>.from(value))
        : null;
  }

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(data);
}

/// A lossless view over Netcatty's desktop Host JSON model.
///
/// Unknown desktop/plugin fields remain in [data] and survive every save/sync.
class HostProfile {
  HostProfile(Map<String, dynamic> value)
      : data = Map<String, dynamic>.from(value);

  factory HostProfile.create({
    required String id,
    required String label,
    required String hostname,
    required String username,
    int port = 22,
    HostProtocol protocol = HostProtocol.ssh,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return HostProfile({
      'id': id,
      'label': label,
      'hostname': hostname,
      'username': username,
      'port': port,
      'protocol': protocol.name,
      'tags': <String>[],
      'os': 'linux',
      'createdAt': now,
      'authMethod': 'auto',
      'savePassword': true,
    });
  }

  final Map<String, dynamic> data;

  String get id => data['id']?.toString() ?? '';
  String get label => data['label']?.toString() ?? hostname;
  String get hostname => data['hostname']?.toString() ?? '';
  String get username => data['username']?.toString() ?? '';
  int get port => (data['port'] as num?)?.toInt() ?? 22;
  String? get group => data['group']?.toString();
  String? get password => data['password']?.toString();
  String? get identityFileId => data['identityFileId']?.toString();
  HostAuthMethod get authMethod => HostAuthMethod.values.firstWhere(
        (value) => value.name == data['authMethod'],
        orElse: () => HostAuthMethod.auto,
      );
  List<String> get hostChainIds {
    final chain = data['hostChain'];
    if (chain is! Map) return const [];
    return (chain['hostIds'] as List? ?? const [])
        .map((value) => value.toString())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }

  String? get proxyProfileId => data['proxyProfileId']?.toString();
  ProxyConfig? get proxyConfig {
    final value = data['proxyConfig'];
    return value is Map
        ? ProxyConfig.fromJson(Map<String, dynamic>.from(value))
        : null;
  }

  String? get startupCommand => data['startupCommand']?.toString();
  String? get totpUri {
    final totp = data['totp'];
    return totp is Map ? totp['uri']?.toString() : null;
  }

  bool get totpAutoSubmit {
    final totp = data['totp'];
    return totp is Map ? totp['autoSubmit'] != false : true;
  }

  String? get totpPromptPattern {
    final totp = data['totp'];
    return totp is Map ? totp['promptPattern']?.toString() : null;
  }

  String get distro => normalizeDistroId(
        data['distro']?.toString() ??
            (data['systemInfo'] is Map
                ? (data['systemInfo'] as Map)['distro']?.toString()
                : null) ??
            data['os']?.toString() ??
            'linux',
      );
  ServerSystemInfo? get systemInfo {
    final value = data['systemInfo'];
    return value is Map
        ? ServerSystemInfo.fromJson(Map<String, dynamic>.from(value))
        : null;
  }

  bool get pinned => data['pinned'] == true;
  int get lastConnectedAt => (data['lastConnectedAt'] as num?)?.toInt() ?? 0;
  List<String> get tags => (data['tags'] as List? ?? const [])
      .map((value) => value.toString())
      .toList(growable: false);
  HostProtocol get protocol => HostProtocol.values.firstWhere(
        (value) => value.name == data['protocol'],
        orElse: () => HostProtocol.ssh,
      );

  HostProfile copyWith({
    String? label,
    String? hostname,
    String? username,
    int? port,
    String? group,
    String? password,
    String? identityFileId,
    HostAuthMethod? authMethod,
    List<String>? hostChainIds,
    String? proxyProfileId,
    ProxyConfig? proxyConfig,
    List<String>? tags,
    HostProtocol? protocol,
    bool? pinned,
    int? lastConnectedAt,
    Map<String, dynamic>? totp,
    bool clearTotp = false,
  }) {
    final next = Map<String, dynamic>.from(data);
    void set(String key, Object? value) {
      if (value == null) {
        next.remove(key);
      } else {
        next[key] = value;
      }
    }

    if (label != null) set('label', label);
    if (hostname != null) set('hostname', hostname);
    if (username != null) set('username', username);
    if (port != null) set('port', port);
    if (group != null) set('group', group.isEmpty ? null : group);
    if (password != null) set('password', password.isEmpty ? null : password);
    if (identityFileId != null) {
      set('identityFileId', identityFileId.isEmpty ? null : identityFileId);
    }
    if (authMethod != null) set('authMethod', authMethod.name);
    if (hostChainIds != null) {
      set('hostChain', hostChainIds.isEmpty ? null : {'hostIds': hostChainIds});
    }
    if (proxyProfileId != null) {
      set('proxyProfileId', proxyProfileId.isEmpty ? null : proxyProfileId);
    }
    if (proxyConfig != null) set('proxyConfig', proxyConfig.toJson());
    if (tags != null) set('tags', tags);
    if (protocol != null) set('protocol', protocol.name);
    if (pinned != null) set('pinned', pinned);
    if (lastConnectedAt != null) set('lastConnectedAt', lastConnectedAt);
    if (clearTotp) {
      next.remove('totp');
    } else if (totp != null) {
      set('totp', Map<String, dynamic>.from(totp));
    }
    return HostProfile(next);
  }

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(data);

  @override
  String toString() => jsonEncode(data);
}

class SshKeyProfile {
  SshKeyProfile(Map<String, dynamic> value)
      : data = Map<String, dynamic>.from(value);

  final Map<String, dynamic> data;
  String get id => data['id']?.toString() ?? '';
  String get label => data['label']?.toString() ?? 'SSH key';
  String get privateKey => data['privateKey']?.toString() ?? '';
  String? get passphrase => data['passphrase']?.toString();
  String? get publicKey => data['publicKey']?.toString();
  String get keyType => data['type']?.toString() ?? 'OpenSSH / PEM';
  String? get fingerprint => data['fingerprint']?.toString();
  String? get comment => data['comment']?.toString();
  Map<String, dynamic> toJson() => Map<String, dynamic>.from(data);
}

class CommandSnippet {
  CommandSnippet(Map<String, dynamic> value)
      : data = Map<String, dynamic>.from(value);

  final Map<String, dynamic> data;
  String get id => data['id']?.toString() ?? '';
  String get label => data['label']?.toString() ?? 'Snippet';
  String get command => data['command']?.toString() ?? '';
  bool get autoRun => data['noAutoRun'] != true;
  String get kind => data['kind']?.toString() ?? 'snippet';
  bool get isScript => kind == 'script';
  String? get package {
    final value = data['package']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  String? get description {
    final value = data['description']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  int? get order => (data['order'] as num?)?.toInt();
  bool get targetsAllHosts => data['targetsAllHosts'] == true;
  List<String> get targets => (data['targets'] as List? ?? const [])
      .map((value) => value.toString())
      .where((value) => value.isNotEmpty)
      .toList(growable: false);
  bool get hasExplicitTargetGroups => data['targetGroups'] is List;
  List<String> get targetGroups => (data['targetGroups'] as List? ?? const [])
      .map((value) => value.toString().trim())
      .where((value) => value.isNotEmpty)
      .toList(growable: false);

  /// Matches upstream `snippet_targets.rs:can_run_in_terminal`.
  bool matchesSessionHost(HostProfile? host) {
    if (targetsAllHosts || (targets.isEmpty && !hasExplicitTargetGroups)) {
      return true;
    }
    if (host == null) return false;
    if (targets.contains(host.id)) return true;
    final hostGroup = _normalizeGroupPath(host.group ?? '');
    if (hostGroup.isEmpty) return false;
    for (final raw in targetGroups) {
      final path = _normalizeGroupPath(raw);
      if (path.isNotEmpty &&
          (hostGroup == path || hostGroup.startsWith('$path/'))) {
        return true;
      }
    }
    return false;
  }

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(data);
}

String _normalizeGroupPath(String raw) => raw
    .replaceAll('\\', '/')
    .split('/')
    .map((part) => part.trim())
    .where((part) => part.isNotEmpty)
    .join('/');
