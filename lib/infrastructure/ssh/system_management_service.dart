import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../domain/models/system_management.dart';
import 'ssh_key_deploy_service.dart';
import 'ssh_service.dart';

class RemoteCommandException implements Exception {
  const RemoteCommandException(this.message, {this.exitCode});

  final String message;
  final int? exitCode;

  @override
  String toString() => message;
}

class DockerSudoPasswordRequired implements Exception {
  const DockerSudoPasswordRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

class ServiceSudoPasswordRequired implements Exception {
  const ServiceSudoPasswordRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

class CaddySudoPasswordRequired implements Exception {
  const CaddySudoPasswordRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

class CronSudoPasswordRequired implements Exception {
  const CronSudoPasswordRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

class FirewallSudoPasswordRequired implements Exception {
  const FirewallSudoPasswordRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

class SshAdminSudoPasswordRequired implements Exception {
  const SshAdminSudoPasswordRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

const tmuxNotFoundMessage = '未找到 tmux 命令，请先安装 tmux 后再重试。';
const caddyNotFoundMessage = '未检测到 Caddy，请先安装 Caddy 后再重试。';

enum ProcessSignal { stop, cont, term, kill }

enum DockerContainerAction {
  start,
  stop,
  restart,
  pause,
  unpause,
  kill,
  remove,
}

enum _DockerPrivilege { direct, sudoNoPassword, sudoPassword }

enum _ServicePrivilege { direct, sudoNoPassword, sudoPassword }

enum _DockerComposeBackend { plugin, standalone }

class SystemManagementService {
  final _dockerPrivileges = <String, _DockerPrivilege>{};
  final _sudoPasswords = <String, String>{};
  final _composeBackends = <String, _DockerComposeBackend>{};
  final _serviceManagers = <String, ServiceManager>{};
  final _servicePrivileges = <String, _ServicePrivilege>{};
  final _serviceSudoPasswords = <String, String>{};
  final _caddyPrivileges = <String, _ServicePrivilege>{};
  final _caddySudoPasswords = <String, String>{};
  final _cronPrivileges = <String, _ServicePrivilege>{};
  final _cronSudoPasswords = <String, String>{};
  final _firewallPrivileges = <String, _ServicePrivilege>{};
  final _firewallSudoPasswords = <String, String>{};
  final _sshAdminPrivileges = <String, _ServicePrivilege>{};
  final _sshAdminSudoPasswords = <String, String>{};

  Future<List<RemoteProcess>> listProcesses(
    ActiveTerminalSession session,
  ) async {
    final output = await _executeSession(session, _processListCommand);
    return parseProcesses(output.stdout);
  }

  List<RemoteProcess> parseProcesses(String raw) {
    final result = <RemoteProcess>[];
    final expression = RegExp(
      r'^\s*(\d+)\s+(\d+)\s+(\S+)\s+(\S+)\s+([\d.]+)\s+([\d.]+)\s+(\d+)\s+(\d+)\s+(\S+)\s+(\S+)\s+(.+)$',
    );
    for (final line in const LineSplitter().convert(raw)) {
      final match = expression.firstMatch(line);
      if (match == null) continue;
      result.add(
        RemoteProcess(
          pid: int.parse(match.group(1)!),
          ppid: int.parse(match.group(2)!),
          user: match.group(3)!,
          state: match.group(4)!,
          cpuPercent: double.tryParse(match.group(5)!) ?? 0,
          memoryPercent: double.tryParse(match.group(6)!) ?? 0,
          rssKb: int.tryParse(match.group(7)!) ?? 0,
          vszKb: int.tryParse(match.group(8)!) ?? 0,
          elapsed: match.group(9)!,
          processName: match.group(10)!,
          command: match.group(11)!.trim(),
        ),
      );
    }
    if (result.isNotEmpty) return result;
    return _parsePortableProcesses(raw);
  }

  Future<void> signalProcess(
    ActiveTerminalSession session,
    int pid,
    ProcessSignal signal,
  ) async {
    _validatePid(pid);
    final value = switch (signal) {
      ProcessSignal.stop => 'STOP',
      ProcessSignal.cont => 'CONT',
      ProcessSignal.term => 'TERM',
      ProcessSignal.kill => 'KILL',
    };
    await _executeSession(session, 'kill -s $value $pid');
  }

  Future<void> reniceProcess(
    ActiveTerminalSession session,
    int pid,
    int priority,
  ) async {
    _validatePid(pid);
    if (priority < -20 || priority > 19) {
      throw const FormatException('调度优先级必须在 -20 到 19 之间');
    }
    await _executeSession(session, 'renice $priority -p $pid');
  }

  Future<ServiceManager> detectServiceManager(
    ActiveTerminalSession session,
  ) async {
    final cached = _serviceManagers[session.id];
    if (cached != null) return cached;
    const command =
        'if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files --type=service --no-pager >/dev/null 2>&1; then printf systemd; elif command -v rc-service >/dev/null 2>&1 && command -v rc-status >/dev/null 2>&1; then printf openrc; else printf unsupported; fi';
    final result = await _executeSession(session, command);
    final manager = switch (result.stdout.trim().toLowerCase()) {
      'systemd' => ServiceManager.systemd,
      'openrc' => ServiceManager.openRc,
      _ => throw UnsupportedError(
          '未找到受支持的服务管理器，需要 systemd 或 OpenRC。',
        ),
    };
    _serviceManagers[session.id] = manager;
    return manager;
  }

  Future<List<RemoteService>> listServices(
    ActiveTerminalSession session,
  ) async {
    final manager = await detectServiceManager(session);
    final result = await _executeSession(
      session,
      manager == ServiceManager.systemd
          ? _systemdServiceListCommand
          : _openRcServiceListCommand,
      timeout: const Duration(seconds: 30),
    );
    return manager == ServiceManager.systemd
        ? parseSystemdServices(result.stdout)
        : parseOpenRcServices(result.stdout);
  }

  List<RemoteService> parseSystemdServices(String raw) {
    final sections = raw.split(_serviceListMarker);
    final units = <String, RemoteService>{};
    for (var line in const LineSplitter().convert(sections.first)) {
      line = line.trim().replaceFirst(RegExp(r'^●\s*'), '');
      if (line.isEmpty) continue;
      final match =
          RegExp(r'^(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s*(.*)$').firstMatch(line);
      if (match == null || !match.group(1)!.endsWith('.service')) continue;
      final active = match.group(3)!.toLowerCase();
      final sub = match.group(4)!.toLowerCase();
      units[match.group(1)!] = RemoteService(
        name: match.group(1)!,
        description: match.group(5)?.trim() ?? '',
        state: _systemdState(active, sub),
        enabled: false,
        manager: ServiceManager.systemd,
      );
    }
    if (sections.length > 1) {
      for (final line in const LineSplitter().convert(sections[1])) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length < 2 || !parts.first.endsWith('.service')) continue;
        final current = units[parts.first];
        units[parts.first] = RemoteService(
          name: parts.first,
          description: current?.description ?? '',
          state: current?.state ?? RemoteServiceState.stopped,
          enabled: const {'enabled', 'enabled-runtime'}
              .contains(parts[1].toLowerCase()),
          manager: ServiceManager.systemd,
        );
      }
    }
    final result = units.values.toList(growable: false);
    return [...result]..sort((a, b) => a.name.compareTo(b.name));
  }

  List<RemoteService> parseOpenRcServices(String raw) {
    final sections = raw.split(_serviceListMarker);
    final services = <String, RemoteService>{};
    final statusPattern = RegExp(
      r'^\s*([a-zA-Z0-9_.:@+\-]+)\s+\[\s*([^\]]+)\s*\]\s*$',
    );
    for (final line in const LineSplitter().convert(sections.first)) {
      final match = statusPattern.firstMatch(line);
      if (match == null) continue;
      final status = match.group(2)!.trim().toLowerCase();
      services[match.group(1)!] = RemoteService(
        name: match.group(1)!,
        description: '',
        state: status.contains('started')
            ? RemoteServiceState.running
            : status.contains('crashed') || status.contains('failed')
                ? RemoteServiceState.failed
                : status.contains('stopped') || status.contains('inactive')
                    ? RemoteServiceState.stopped
                    : RemoteServiceState.unknown,
        enabled: false,
        manager: ServiceManager.openRc,
      );
    }
    if (sections.length > 1) {
      for (final line in const LineSplitter().convert(sections[1])) {
        final separator = line.indexOf('|');
        if (separator < 0) continue;
        final name = line.substring(0, separator).trim();
        final runlevels = line.substring(separator + 1).trim();
        if (!_validServiceName.hasMatch(name)) continue;
        final current = services[name];
        services[name] = RemoteService(
          name: name,
          description: current?.description ?? '',
          state: current?.state ?? RemoteServiceState.stopped,
          enabled: runlevels.isNotEmpty,
          manager: ServiceManager.openRc,
        );
      }
    }
    final result = services.values.toList(growable: false);
    return [...result]..sort((a, b) => a.name.compareTo(b.name));
  }

  String serviceActionCommand(
    RemoteService service,
    RemoteServiceAction action,
  ) {
    _validateServiceName(service.name, service.manager);
    return switch ((service.manager, action)) {
      (ServiceManager.systemd, RemoteServiceAction.start) =>
        'systemctl start ${service.name}',
      (ServiceManager.systemd, RemoteServiceAction.stop) =>
        'systemctl stop ${service.name}',
      (ServiceManager.systemd, RemoteServiceAction.restart) =>
        'systemctl restart ${service.name}',
      (ServiceManager.systemd, RemoteServiceAction.enable) =>
        'systemctl enable ${service.name}',
      (ServiceManager.systemd, RemoteServiceAction.disable) =>
        'systemctl disable ${service.name}',
      (ServiceManager.openRc, RemoteServiceAction.start) =>
        'rc-service ${service.name} start',
      (ServiceManager.openRc, RemoteServiceAction.stop) =>
        'rc-service ${service.name} stop',
      (ServiceManager.openRc, RemoteServiceAction.restart) =>
        'rc-service ${service.name} restart',
      (ServiceManager.openRc, RemoteServiceAction.enable) =>
        'rc-update add ${service.name} default',
      (ServiceManager.openRc, RemoteServiceAction.disable) =>
        'rc-update del ${service.name} default',
    };
  }

  Future<void> serviceAction(
    ActiveTerminalSession session,
    RemoteService service,
    RemoteServiceAction action,
  ) async {
    await _executeServiceCommand(
      session,
      serviceActionCommand(service, action),
    );
  }

  void setServiceSudoPassword(
    ActiveTerminalSession session,
    String password,
  ) {
    if (password.isEmpty) return;
    _serviceSudoPasswords[session.id] = password;
    _servicePrivileges.remove(session.id);
  }

  Future<CaddyStatus> caddyStatus(ActiveTerminalSession session) async {
    final result = await _executeSession(session, _caddyStatusCommand);
    return parseCaddyStatus(result.stdout);
  }

  CaddyStatus parseCaddyStatus(String raw) {
    final lines = const LineSplitter().convert(raw);
    if (lines.isEmpty || lines.first.trim() != 'installed') {
      return const CaddyStatus(installed: false);
    }
    return CaddyStatus(
      installed: true,
      version: lines.length > 1 ? lines[1].trim() : '',
      configPath: lines.length > 2 && lines[2].trim().isNotEmpty
          ? lines[2].trim()
          : '/etc/caddy/Caddyfile',
    );
  }

  Future<List<CaddySite>> listCaddySites(
    ActiveTerminalSession session,
    CaddyStatus status,
  ) async {
    if (!status.installed) throw UnsupportedError(caddyNotFoundMessage);
    _validateCaddyConfigPath(status.configPath);
    final command = 'config=${shellQuote(status.configPath)}; '
        '[ -f "\$config" ] && { base64 < "\$config" | tr -d "\\r\\n"; printf "\\n"; } || true';
    final result = await _executeCaddyCommand(session, command);
    final encoded = result.stdout.trim();
    if (encoded.isEmpty) return const [];
    try {
      return parseCaddySites(utf8.decode(base64Decode(encoded)));
    } on FormatException {
      throw const FormatException('无法读取 Caddy 配置');
    }
  }

  List<CaddySite> parseCaddySites(String caddyfile) {
    final sites = <CaddySite>[];
    String? id;
    String? encodedAddress;
    String? encodedUpstreams;
    for (final line in const LineSplitter().convert(caddyfile)) {
      final beginMatch = _caddyBeginPattern.firstMatch(line);
      if (beginMatch != null) {
        id = beginMatch.group(1);
        encodedAddress = null;
        encodedUpstreams = null;
        continue;
      }
      if (id == null) continue;
      if (line.startsWith(_caddyAddressPrefix)) {
        encodedAddress = line.substring(_caddyAddressPrefix.length);
        continue;
      }
      if (line.startsWith(_caddyUpstreamsPrefix)) {
        encodedUpstreams = line.substring(_caddyUpstreamsPrefix.length);
        continue;
      }
      final endMatch = _caddyEndPattern.firstMatch(line);
      if (endMatch == null) continue;
      final endId = endMatch.group(1);
      if (endId != id || encodedAddress == null || encodedUpstreams == null) {
        id = null;
        continue;
      }
      final currentId = id;
      final currentAddress = encodedAddress;
      final currentUpstreams = encodedUpstreams;
      id = null;
      try {
        final address = utf8.decode(base64Decode(currentAddress)).trim();
        final decoded = jsonDecode(
          utf8.decode(base64Decode(currentUpstreams)),
        );
        if (decoded is! List) continue;
        final upstreams = decoded
            .map((value) => value.toString().trim())
            .where((value) => value.isNotEmpty)
            .toList(growable: false);
        _validateCaddyAddress(address);
        _validateCaddyUpstreams(upstreams);
        sites.add(
          CaddySite(id: currentId, address: address, upstreams: upstreams),
        );
      } on Object {
        // Ignore malformed or manually edited metadata blocks.
      }
    }
    return sites..sort((a, b) => a.address.compareTo(b.address));
  }

  String buildCaddySiteSnippet(CaddySite site) {
    _validateCaddySite(site);
    final address = site.address.trim();
    final upstreams = site.upstreams.map((value) => value.trim()).toList();
    final encodedAddress = base64Encode(utf8.encode(address));
    final encodedUpstreams = base64Encode(utf8.encode(jsonEncode(upstreams)));
    return '# netcatty-begin: ${site.id}\n'
        '# Managed by Netcatty Mobile.\n'
        '# netcatty-address: $encodedAddress\n'
        '# netcatty-upstreams: $encodedUpstreams\n'
        '$address {\n'
        '    reverse_proxy ${upstreams.join(' ')}\n'
        '}\n'
        '# netcatty-end: ${site.id}\n';
  }

  String saveCaddySiteCommand(CaddyStatus status, CaddySite site) {
    if (!status.installed) throw UnsupportedError(caddyNotFoundMessage);
    _validateCaddyConfigPath(status.configPath);
    _validateCaddySite(site);
    final config = status.configPath;
    final begin = '# netcatty-begin: ${site.id}';
    final end = '# netcatty-end: ${site.id}';
    final content = base64Encode(utf8.encode(buildCaddySiteSnippet(site)));
    return 'set -eu; '
        'config=${shellQuote(config)}; begin=${shellQuote(begin)}; end=${shellQuote(end)}; '
        'config_backup="\$config.netcatty-backup.\$\$"; staged="\$config.netcatty-staged.\$\$"; '
        'config_had=0; success=0; mkdir -p "\$(dirname "\$config")"; '
        'if [ -f "\$config" ]; then cp -p "\$config" "\$config_backup"; config_had=1; else : > "\$config"; fi; '
        'rollback() { [ "\$success" -eq 1 ] && return; '
        'rm -f "\$staged"; if [ "\$config_had" -eq 1 ]; then mv -f "\$config_backup" "\$config"; else rm -f "\$config" "\$config_backup"; fi; '
        'caddy reload --config "\$config" --adapter caddyfile >/dev/null 2>&1 || true; }; '
        'trap rollback EXIT HUP INT TERM; '
        "awk -v begin=\"\$begin\" -v end=\"\$end\" 'BEGIN { skip=0 } \$0 == begin { skip=1; next } skip && \$0 == end { skip=0; next } !skip { print } END { if (skip) exit 42 }' \"\$config\" > \"\$staged\"; "
        "printf '\\n' >> \"\$staged\"; printf '%s' ${shellQuote(content)} | base64 -d >> \"\$staged\"; "
        'mv -f "\$staged" "\$config"; caddy fmt --overwrite "\$config"; '
        'caddy validate --config "\$config" --adapter caddyfile; '
        'caddy reload --config "\$config" --adapter caddyfile; '
        'success=1; trap - EXIT HUP INT TERM; rm -f "\$config_backup" "\$staged"';
  }

  String deleteCaddySiteCommand(CaddyStatus status, CaddySite site) {
    if (!status.installed) throw UnsupportedError(caddyNotFoundMessage);
    _validateCaddyConfigPath(status.configPath);
    _validateCaddySite(site);
    final config = status.configPath;
    final begin = '# netcatty-begin: ${site.id}';
    final end = '# netcatty-end: ${site.id}';
    return 'set -eu; config=${shellQuote(config)}; begin=${shellQuote(begin)}; end=${shellQuote(end)}; '
        'config_backup="\$config.netcatty-backup.\$\$"; staged="\$config.netcatty-staged.\$\$"; success=0; '
        '[ -f "\$config" ] || { printf "Caddyfile not found\\n" >&2; exit 1; }; '
        'cp -p "\$config" "\$config_backup"; '
        'rollback() { [ "\$success" -eq 1 ] && return; rm -f "\$staged"; mv -f "\$config_backup" "\$config"; '
        'caddy reload --config "\$config" --adapter caddyfile >/dev/null 2>&1 || true; }; '
        'trap rollback EXIT HUP INT TERM; '
        "awk -v begin=\"\$begin\" -v end=\"\$end\" 'BEGIN { skip=0; found=0 } \$0 == begin { skip=1; found=1; next } skip && \$0 == end { skip=0; next } !skip { print } END { if (skip) exit 42; if (!found) exit 44 }' \"\$config\" > \"\$staged\"; "
        'mv -f "\$staged" "\$config"; caddy fmt --overwrite "\$config"; '
        'caddy validate --config "\$config" --adapter caddyfile; '
        'caddy reload --config "\$config" --adapter caddyfile; '
        'success=1; trap - EXIT HUP INT TERM; rm -f "\$config_backup" "\$staged"';
  }

  Future<void> saveCaddySite(
    ActiveTerminalSession session,
    CaddyStatus status,
    CaddySite site,
  ) async {
    await _executeCaddyCommand(session, saveCaddySiteCommand(status, site));
  }

  Future<void> deleteCaddySite(
    ActiveTerminalSession session,
    CaddyStatus status,
    CaddySite site,
  ) async {
    await _executeCaddyCommand(session, deleteCaddySiteCommand(status, site));
  }

  void setCaddySudoPassword(
    ActiveTerminalSession session,
    String password,
  ) {
    if (password.isEmpty) return;
    _caddySudoPasswords[session.id] = password;
    _caddyPrivileges.remove(session.id);
  }

  Future<List<DockerContainerInfo>> listDockerContainers(
    ActiveTerminalSession session,
  ) async {
    final output = await _docker(
      session,
      const ['ps', '-a', '--no-trunc', '--format', '{{json .}}'],
    );
    return parseDockerContainers(output);
  }

  List<DockerContainerInfo> parseDockerContainers(String raw) {
    final result = <DockerContainerInfo>[];
    for (final line in const LineSplitter().convert(raw)) {
      if (line.trim().isEmpty) continue;
      try {
        final value = jsonDecode(line) as Map<String, dynamic>;
        final status = value['Status']?.toString() ?? '';
        final stateText = (value['State']?.toString() ?? '').toLowerCase();
        final state = switch (stateText) {
          'running' => DockerContainerState.running,
          'paused' => DockerContainerState.paused,
          'created' ||
          'exited' ||
          'dead' ||
          'removing' =>
            DockerContainerState.stopped,
          _ when status.toLowerCase().contains('paused') =>
            DockerContainerState.paused,
          _ when status.toLowerCase().startsWith('up') =>
            DockerContainerState.running,
          _ when status.isNotEmpty => DockerContainerState.stopped,
          _ => DockerContainerState.unknown,
        };
        result.add(
          DockerContainerInfo(
            id: value['ID']?.toString() ?? '',
            name: value['Names']?.toString() ?? '',
            image: value['Image']?.toString() ?? '',
            status: status,
            state: state,
            ports: value['Ports']?.toString() ?? '',
            createdAt: value['CreatedAt']?.toString() ?? '',
            labels: _parseDockerLabels(value['Labels']?.toString() ?? ''),
          ),
        );
      } on FormatException {
        continue;
      }
    }
    return result;
  }

  Future<List<DockerImageInfo>> listDockerImages(
    ActiveTerminalSession session,
  ) async {
    final output = await _docker(
      session,
      const [
        'images',
        '--no-trunc',
        '--digests',
        '--format',
        '{{json .}}',
      ],
    );
    return parseDockerImages(output);
  }

  List<DockerImageInfo> parseDockerImages(String raw) {
    final result = <DockerImageInfo>[];
    for (final line in const LineSplitter().convert(raw)) {
      if (line.trim().isEmpty) continue;
      try {
        final value = jsonDecode(line) as Map<String, dynamic>;
        result.add(
          DockerImageInfo(
            id: value['ID']?.toString() ?? '',
            repository: value['Repository']?.toString() ?? '<none>',
            tag: value['Tag']?.toString() ?? '<none>',
            digest: value['Digest']?.toString() ?? '',
            size: value['Size']?.toString() ?? '',
            createdAt: value['CreatedAt']?.toString() ?? '',
          ),
        );
      } on FormatException {
        continue;
      }
    }
    return result;
  }

  Future<String> dockerComposeVersion(ActiveTerminalSession session) async {
    final backend = await _dockerComposeBackend(session);
    final output = await _compose(
      session,
      const ['version', '--short'],
      backend: backend,
    );
    final value = output.trim();
    return value.isEmpty
        ? backend == _DockerComposeBackend.plugin
            ? 'Docker Compose plugin'
            : 'docker-compose'
        : value;
  }

  Future<List<DockerComposeProject>> listDockerComposeProjects(
    ActiveTerminalSession session, {
    List<DockerContainerInfo> containers = const [],
  }) async {
    final backend = await _dockerComposeBackend(session);
    if (backend == _DockerComposeBackend.plugin) {
      try {
        final output = await _compose(
          session,
          const ['ls', '--all', '--format', 'json'],
          backend: backend,
        );
        final values = parseDockerComposeProjects(output);
        if (values.isNotEmpty || containers.isEmpty) return values;
      } on RemoteCommandException {
        // Older Compose plugins do not support `compose ls`; labels below
        // preserve management support for those installations.
      }
    }
    return composeProjectsFromContainers(containers);
  }

  List<DockerComposeProject> parseDockerComposeProjects(String raw) {
    final source = raw.trim();
    if (source.isEmpty) return const [];
    final maps = <Map<String, dynamic>>[];
    try {
      final decoded = jsonDecode(source);
      if (decoded is List) {
        maps.addAll(
          decoded
              .whereType<Map>()
              .map((value) => Map<String, dynamic>.from(value)),
        );
      } else if (decoded is Map) {
        maps.add(Map<String, dynamic>.from(decoded));
      }
    } on FormatException {
      for (final line in const LineSplitter().convert(source)) {
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map) maps.add(Map<String, dynamic>.from(decoded));
        } on FormatException {
          continue;
        }
      }
    }
    return maps
        .map((value) {
          final name = _mapValue(value, const ['Name', 'name']);
          final status = _mapValue(value, const ['Status', 'status']);
          final configValue = value['ConfigFiles'] ?? value['configFiles'];
          final configFiles = configValue is List
              ? configValue
                  .map((item) => item.toString())
                  .toList(growable: false)
              : _splitComposeFiles(configValue?.toString() ?? '');
          return DockerComposeProject(
            name: name,
            status: status,
            configFiles: configFiles,
            workingDirectory:
                configFiles.isEmpty ? '' : _parentDirectory(configFiles.first),
            runningCount: _composeStatusCount(status, 'running'),
            stoppedCount: _composeStatusCount(status, 'exited') +
                _composeStatusCount(status, 'stopped'),
            pausedCount: _composeStatusCount(status, 'paused'),
          );
        })
        .where((project) => project.name.isNotEmpty)
        .toList(growable: false);
  }

  List<DockerComposeProject> composeProjectsFromContainers(
    List<DockerContainerInfo> containers,
  ) {
    final grouped = <String, List<DockerContainerInfo>>{};
    for (final container in containers) {
      if (container.composeProject.isEmpty) continue;
      grouped.putIfAbsent(container.composeProject, () => []).add(container);
    }
    return grouped.entries.map((entry) {
      final first = entry.value.first;
      final files = _splitComposeFiles(
        first.labels['com.docker.compose.project.config_files'] ?? '',
      );
      final running = entry.value
          .where((value) => value.state == DockerContainerState.running)
          .length;
      final stopped = entry.value
          .where((value) => value.state == DockerContainerState.stopped)
          .length;
      final paused = entry.value
          .where((value) => value.state == DockerContainerState.paused)
          .length;
      final parts = <String>[
        if (running > 0) 'running($running)',
        if (paused > 0) 'paused($paused)',
        if (stopped > 0) 'exited($stopped)',
      ];
      return DockerComposeProject(
        name: entry.key,
        status: parts.join(', '),
        configFiles: files,
        workingDirectory:
            first.labels['com.docker.compose.project.working_dir'] ??
                (files.isEmpty ? '' : _parentDirectory(files.first)),
        runningCount: running,
        stoppedCount: stopped,
        pausedCount: paused,
      );
    }).toList(growable: false)
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<void> dockerComposeAction(
    ActiveTerminalSession session,
    DockerComposeProject project,
    DockerComposeAction action,
  ) async {
    _validateComposeProject(project);
    final backend = await _dockerComposeBackend(session);
    final base = _composeProjectArgs(project);
    final timeout = switch (action) {
      DockerComposeAction.pull ||
      DockerComposeAction.update ||
      DockerComposeAction.rebuild =>
        const Duration(minutes: 10),
      _ => const Duration(minutes: 2),
    };
    if (action == DockerComposeAction.update) {
      await _compose(
        session,
        [...base, 'pull'],
        backend: backend,
        timeout: timeout,
      );
      await _compose(
        session,
        [...base, 'up', '-d', '--remove-orphans'],
        backend: backend,
        timeout: timeout,
      );
      return;
    }
    final command = switch (action) {
      DockerComposeAction.start => ['up', '-d'],
      DockerComposeAction.stop => ['stop'],
      DockerComposeAction.restart => ['restart'],
      DockerComposeAction.pause => ['pause'],
      DockerComposeAction.unpause => ['unpause'],
      DockerComposeAction.pull => ['pull'],
      DockerComposeAction.recreate => ['up', '-d', '--force-recreate'],
      DockerComposeAction.rebuild => [
          'up',
          '-d',
          '--build',
          '--force-recreate',
        ],
      DockerComposeAction.down => ['down', '--remove-orphans'],
      DockerComposeAction.update => const <String>[],
    };
    await _compose(
      session,
      [...base, ...command],
      backend: backend,
      timeout: timeout,
    );
  }

  Future<String> dockerComposeLogsCommand(
    ActiveTerminalSession session,
    DockerComposeProject project,
  ) async {
    _validateComposeProject(project);
    final backend = await _dockerComposeBackend(session);
    final executable = backend == _DockerComposeBackend.plugin
        ? '${_interactiveDockerPrefix(session)} compose'
        : '${_interactiveSudoPrefix(session)}docker-compose';
    final args = [
      ..._composeProjectArgs(project),
      'logs',
      '-f',
      '--tail',
      '200',
    ];
    return '$executable ${args.map(shellQuote).join(' ')}';
  }

  Future<void> dockerContainerAction(
    ActiveTerminalSession session,
    String id,
    DockerContainerAction action,
  ) async {
    _validateDockerId(id);
    final args = switch (action) {
      DockerContainerAction.start => ['start', id],
      DockerContainerAction.stop => ['stop', id],
      DockerContainerAction.restart => ['restart', id],
      DockerContainerAction.pause => ['pause', id],
      DockerContainerAction.unpause => ['unpause', id],
      DockerContainerAction.kill => ['kill', id],
      DockerContainerAction.remove => ['rm', '-f', id],
    };
    await _docker(session, args);
  }

  Future<void> removeDockerImage(
    ActiveTerminalSession session,
    String id,
  ) async {
    _validateDockerId(id.replaceFirst('sha256:', ''));
    await _docker(session, ['rmi', id]);
  }

  Future<void> pullDockerImage(
    ActiveTerminalSession session,
    String reference,
  ) async {
    final value = reference.trim();
    if (value.isEmpty || value.length > 255 || value.contains('\n')) {
      throw const FormatException('请输入有效的镜像名称');
    }
    await _docker(session, ['pull', value],
        timeout: const Duration(minutes: 5));
  }

  void setDockerSudoPassword(
    ActiveTerminalSession session,
    String password,
  ) {
    if (password.isEmpty) return;
    _sudoPasswords[session.id] = password;
    _dockerPrivileges.remove(session.id);
    _composeBackends.remove(session.id);
  }

  String dockerShellCommand(ActiveTerminalSession session, String id) {
    _validateDockerId(id);
    return '${_interactiveDockerPrefix(session)} exec -it $id '
        "sh -lc 'if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi'";
  }

  String dockerLogsCommand(ActiveTerminalSession session, String id) {
    _validateDockerId(id);
    return '${_interactiveDockerPrefix(session)} logs -f --tail 200 $id';
  }

  Future<String> tmuxVersion(ActiveTerminalSession session) async {
    final result = await _executeTmuxSession(session, 'tmux -V');
    return result.stdout.trim();
  }

  Future<List<TmuxSessionInfo>> listTmuxSessions(
    ActiveTerminalSession session,
  ) async {
    const format = '#{session_name}\t#{session_windows}\t'
        '#{session_attached}\t#{session_created}\t'
        '#{session_activity}\t#{session_group}';
    final output = await _executeTmuxSession(
      session,
      'tmux list-sessions -F ${shellQuote(format)}',
      acceptedExitCodes: const {0, 1},
    );
    if (output.exitCode == 1 &&
        output.stderr.toLowerCase().contains('no server running')) {
      return const [];
    }
    if (output.exitCode == 1 &&
        output.stderr.toLowerCase().contains('no sessions')) {
      return const [];
    }
    if (output.exitCode != 0) {
      throw RemoteCommandException(
        output.stderr.trim().isEmpty
            ? '无法读取 tmux session'
            : output.stderr.trim(),
        exitCode: output.exitCode,
      );
    }
    return parseTmuxSessions(output.stdout);
  }

  List<TmuxSessionInfo> parseTmuxSessions(String raw) {
    final result = <TmuxSessionInfo>[];
    for (final line in const LineSplitter().convert(raw)) {
      final parts = line.split('\t');
      if (parts.length < 5) continue;
      result.add(
        TmuxSessionInfo(
          name: parts[0],
          windowCount: int.tryParse(parts[1]) ?? 0,
          attachedClients: int.tryParse(parts[2]) ?? 0,
          createdAt: _epoch(parts[3]),
          activityAt: _epoch(parts[4]),
          group: parts.length > 5 ? parts[5] : '',
        ),
      );
    }
    return result;
  }

  Future<TmuxSessionDetails> tmuxSessionDetails(
    ActiveTerminalSession session,
    String name,
  ) async {
    const windowFormat = '#{window_index}\t#{window_name}\t'
        '#{window_panes}\t#{window_active}\t#{window_layout}';
    const clientFormat = '#{client_name}\t#{client_tty}\t'
        '#{client_session}\t#{client_activity}';
    final windowsOutput = await _executeTmuxSession(
      session,
      'tmux list-windows -t ${shellQuote(name)} -F ${shellQuote(windowFormat)}',
    );
    final clientsOutput = await _executeTmuxSession(
      session,
      'tmux list-clients -t ${shellQuote(name)} -F ${shellQuote(clientFormat)}',
      acceptedExitCodes: const {0, 1},
    );
    final windows = <TmuxWindowInfo>[];
    for (final line in const LineSplitter().convert(windowsOutput.stdout)) {
      final parts = line.split('\t');
      if (parts.length < 5) continue;
      windows.add(
        TmuxWindowInfo(
          index: int.tryParse(parts[0]) ?? 0,
          name: parts[1],
          paneCount: int.tryParse(parts[2]) ?? 0,
          active: parts[3] == '1',
          layout: parts[4],
        ),
      );
    }
    final clients = <TmuxClientInfo>[];
    for (final line in const LineSplitter().convert(clientsOutput.stdout)) {
      final parts = line.split('\t');
      if (parts.length < 4) continue;
      clients.add(
        TmuxClientInfo(
          name: parts[0],
          tty: parts[1],
          session: parts[2],
          activityAt: _epoch(parts[3]),
        ),
      );
    }
    return TmuxSessionDetails(windows: windows, clients: clients);
  }

  Future<void> createTmuxSession(
    ActiveTerminalSession session, {
    required String name,
    String? startupCommand,
  }) async {
    final value = name.trim();
    if (value.isEmpty || value.length > 80 || value.contains(RegExp(r'[:.]'))) {
      throw const FormatException('session 名称不能为空，且不能包含冒号或句点');
    }
    var command = 'tmux new-session -d -s ${shellQuote(value)}';
    final startup = startupCommand?.trim() ?? '';
    if (startup.isNotEmpty) {
      command += ' && tmux send-keys -t ${shellQuote(value)} '
          '${shellQuote(startup)} C-m';
    }
    await _executeTmuxSession(session, command);
  }

  Future<void> killTmuxSession(
    ActiveTerminalSession session,
    String name,
  ) =>
      _executeTmuxSession(
        session,
        'tmux kill-session -t ${shellQuote(name)}',
      ).then((_) {});

  String tmuxAttachCommand(String name) {
    // set-option resolves a target-pane, not a target-session. The colon is
    // essential: without it "=name" is parsed as a pane/window name and the
    // exact-session marker is never stripped before the session fallback.
    final target = shellQuote('=$name:');
    return 'tmux set-option -t $target mouse on '
        r'\; '
        'attach-session -t $target';
  }

  Future<_RemoteResult> _executeTmuxSession(
    ActiveTerminalSession session,
    String command, {
    String? stdinText,
    Duration timeout = const Duration(seconds: 15),
    Set<int> acceptedExitCodes = const {0},
  }) async {
    try {
      return await _executeSession(
        session,
        command,
        stdinText: stdinText,
        timeout: timeout,
        acceptedExitCodes: acceptedExitCodes,
      );
    } on RemoteCommandException catch (error) {
      if (isTmuxCommandMissing(error.message, exitCode: error.exitCode)) {
        throw RemoteCommandException(
          tmuxNotFoundMessage,
          exitCode: error.exitCode,
        );
      }
      rethrow;
    }
  }

  Future<_DockerComposeBackend> _dockerComposeBackend(
    ActiveTerminalSession session,
  ) async {
    final cached = _composeBackends[session.id];
    if (cached != null) return cached;
    try {
      await _docker(session, const ['compose', 'version', '--short']);
      _composeBackends[session.id] = _DockerComposeBackend.plugin;
      return _DockerComposeBackend.plugin;
    } on RemoteCommandException catch (pluginError) {
      try {
        await _standaloneCompose(
          session,
          const ['version', '--short'],
        );
        _composeBackends[session.id] = _DockerComposeBackend.standalone;
        return _DockerComposeBackend.standalone;
      } on Object {
        throw RemoteCommandException(
          '远程服务器未安装 Docker Compose，或当前版本不可用。\n'
          '${pluginError.message}',
        );
      }
    }
  }

  Future<String> _compose(
    ActiveTerminalSession session,
    List<String> args, {
    required _DockerComposeBackend backend,
    Duration timeout = const Duration(seconds: 30),
  }) =>
      backend == _DockerComposeBackend.plugin
          ? _docker(session, ['compose', ...args], timeout: timeout)
          : _standaloneCompose(session, args, timeout: timeout);

  Future<String> _standaloneCompose(
    ActiveTerminalSession session,
    List<String> args, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final direct = 'docker-compose ${args.map(shellQuote).join(' ')}';
    final cached = _dockerPrivileges[session.id];
    if (cached != null) {
      final result = await _executeDockerMode(
        session,
        direct,
        cached,
        timeout,
      );
      return result.stdout;
    }
    try {
      final result = await _executeSession(session, direct, timeout: timeout);
      return result.stdout;
    } on RemoteCommandException catch (error) {
      if (!_isDockerPermissionError(error.message)) rethrow;
    }
    try {
      final result = await _executeSession(
        session,
        'sudo -n $direct',
        timeout: timeout,
      );
      _dockerPrivileges[session.id] = _DockerPrivilege.sudoNoPassword;
      return result.stdout;
    } on RemoteCommandException catch (error) {
      if (_sudoPasswords[session.id] == null) {
        throw DockerSudoPasswordRequired(
          '当前用户无权运行 Docker Compose，且 sudo 需要密码。\n'
          '${error.message}',
        );
      }
    }
    final result = await _executeDockerMode(
      session,
      direct,
      _DockerPrivilege.sudoPassword,
      timeout,
    );
    _dockerPrivileges[session.id] = _DockerPrivilege.sudoPassword;
    return result.stdout;
  }

  List<String> _composeProjectArgs(DockerComposeProject project) => [
        '--project-name',
        project.name,
        if (project.workingDirectory.isNotEmpty) ...[
          '--project-directory',
          project.workingDirectory,
        ],
        for (final file in project.configFiles) ...['--file', file],
      ];

  Future<String> _docker(
    ActiveTerminalSession session,
    List<String> args, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final direct = 'docker ${args.map(shellQuote).join(' ')}';
    final cached = _dockerPrivileges[session.id];
    if (cached != null) {
      try {
        final result = await _executeDockerMode(
          session,
          direct,
          cached,
          timeout,
        );
        return result.stdout;
      } on RemoteCommandException catch (error) {
        if (cached != _DockerPrivilege.sudoPassword) rethrow;
        _dockerPrivileges.remove(session.id);
        _sudoPasswords.remove(session.id);
        throw DockerSudoPasswordRequired(
          'sudo 密码验证失败，请重新输入。\n${error.message}',
        );
      }
    }

    try {
      final result = await _executeSession(session, direct, timeout: timeout);
      _dockerPrivileges[session.id] = _DockerPrivilege.direct;
      return result.stdout;
    } on RemoteCommandException catch (error) {
      if (!_isDockerPermissionError(error.message)) rethrow;
    }

    try {
      final result = await _executeSession(
        session,
        'sudo -n $direct',
        timeout: timeout,
      );
      _dockerPrivileges[session.id] = _DockerPrivilege.sudoNoPassword;
      return result.stdout;
    } on RemoteCommandException catch (error) {
      final password = _sudoPasswords[session.id];
      if (password == null) {
        throw DockerSudoPasswordRequired(
          '当前用户无权访问 docker.sock，且 sudo 需要密码。\n${error.message}',
        );
      }
    }

    final result = await _executeDockerMode(
      session,
      direct,
      _DockerPrivilege.sudoPassword,
      timeout,
    );
    _dockerPrivileges[session.id] = _DockerPrivilege.sudoPassword;
    return result.stdout;
  }

  Future<_RemoteResult> _executeDockerMode(
    ActiveTerminalSession session,
    String direct,
    _DockerPrivilege mode,
    Duration timeout,
  ) {
    return switch (mode) {
      _DockerPrivilege.direct =>
        _executeSession(session, direct, timeout: timeout),
      _DockerPrivilege.sudoNoPassword =>
        _executeSession(session, 'sudo -n $direct', timeout: timeout),
      _DockerPrivilege.sudoPassword => _executeSession(
          session,
          "sudo -S -p '' $direct",
          stdinText: '${_sudoPasswords[session.id] ?? ''}\n',
          timeout: timeout,
        ),
    };
  }

  String _interactiveDockerPrefix(ActiveTerminalSession session) =>
      switch (_dockerPrivileges[session.id]) {
        _DockerPrivilege.sudoNoPassword ||
        _DockerPrivilege.sudoPassword =>
          'sudo docker',
        _ => 'docker',
      };

  String _interactiveSudoPrefix(ActiveTerminalSession session) =>
      switch (_dockerPrivileges[session.id]) {
        _DockerPrivilege.sudoNoPassword ||
        _DockerPrivilege.sudoPassword =>
          'sudo ',
        _ => '',
      };

  Future<_RemoteResult> _executeServiceCommand(
    ActiveTerminalSession session,
    String command,
  ) async {
    final cached = _servicePrivileges[session.id];
    if (cached != null) {
      try {
        return await _executeServiceMode(session, command, cached);
      } on RemoteCommandException catch (error) {
        if (cached != _ServicePrivilege.sudoPassword) rethrow;
        _servicePrivileges.remove(session.id);
        _serviceSudoPasswords.remove(session.id);
        throw ServiceSudoPasswordRequired(
          'sudo 密码验证失败，请重新输入。\n${error.message}',
        );
      }
    }
    try {
      final result = await _executeSession(session, command);
      _servicePrivileges[session.id] = _ServicePrivilege.direct;
      return result;
    } on RemoteCommandException catch (error) {
      if (!_isServicePermissionError(error.message)) rethrow;
    }
    try {
      final result = await _executeSession(session, 'sudo -n $command');
      _servicePrivileges[session.id] = _ServicePrivilege.sudoNoPassword;
      return result;
    } on RemoteCommandException catch (error) {
      if (_serviceSudoPasswords[session.id] == null) {
        throw ServiceSudoPasswordRequired(
          '管理系统服务需要管理员权限，且 sudo 需要密码。\n${error.message}',
        );
      }
    }
    final result = await _executeServiceMode(
      session,
      command,
      _ServicePrivilege.sudoPassword,
    );
    _servicePrivileges[session.id] = _ServicePrivilege.sudoPassword;
    return result;
  }

  Future<_RemoteResult> _executeServiceMode(
    ActiveTerminalSession session,
    String command,
    _ServicePrivilege mode,
  ) =>
      switch (mode) {
        _ServicePrivilege.direct => _executeSession(session, command),
        _ServicePrivilege.sudoNoPassword =>
          _executeSession(session, 'sudo -n $command'),
        _ServicePrivilege.sudoPassword => _executeSession(
            session,
            "sudo -S -p '' $command",
            stdinText: '${_serviceSudoPasswords[session.id] ?? ''}\n',
          ),
      };

  Future<_RemoteResult> _executeCaddyCommand(
    ActiveTerminalSession session,
    String command,
  ) async {
    final cached = _caddyPrivileges[session.id];
    var triedDirect = false;
    if (cached != null) {
      triedDirect = cached == _ServicePrivilege.direct;
      try {
        return await _executeCaddyMode(session, command, cached);
      } on RemoteCommandException catch (error) {
        if (cached != _ServicePrivilege.sudoPassword) {
          if (!_isServicePermissionError(error.message)) rethrow;
          _caddyPrivileges.remove(session.id);
        } else {
          _caddyPrivileges.remove(session.id);
          _caddySudoPasswords.remove(session.id);
          throw CaddySudoPasswordRequired(
            'sudo 密码验证失败，请重新输入。\n${error.message}',
          );
        }
      }
    }
    if (!triedDirect) {
      try {
        final result = await _executeSession(session, command);
        _caddyPrivileges[session.id] = _ServicePrivilege.direct;
        return result;
      } on RemoteCommandException catch (error) {
        if (!_isServicePermissionError(error.message)) rethrow;
      }
    }
    try {
      final result = await _executeSession(
          session, 'sudo -n sh -c ${shellQuote(command)}');
      _caddyPrivileges[session.id] = _ServicePrivilege.sudoNoPassword;
      return result;
    } on RemoteCommandException catch (error) {
      if (_caddySudoPasswords[session.id] == null) {
        throw CaddySudoPasswordRequired(
          '管理 Caddy 配置需要管理员权限，且 sudo 需要密码。\n${error.message}',
        );
      }
    }
    final result = await _executeCaddyMode(
      session,
      command,
      _ServicePrivilege.sudoPassword,
    );
    _caddyPrivileges[session.id] = _ServicePrivilege.sudoPassword;
    return result;
  }

  Future<_RemoteResult> _executeCaddyMode(
    ActiveTerminalSession session,
    String command,
    _ServicePrivilege mode,
  ) =>
      switch (mode) {
        _ServicePrivilege.direct => _executeSession(session, command),
        _ServicePrivilege.sudoNoPassword => _executeSession(
            session,
            'sudo -n sh -c ${shellQuote(command)}',
          ),
        _ServicePrivilege.sudoPassword => _executeSession(
            session,
            "sudo -S -p '' sh -c ${shellQuote(command)}",
            stdinText: '${_caddySudoPasswords[session.id] ?? ''}\n',
          ),
      };

  Future<_RemoteResult> _executeSession(
    ActiveTerminalSession session,
    String command, {
    String? stdinText,
    Duration timeout = const Duration(seconds: 15),
    Set<int> acceptedExitCodes = const {0},
  }) async {
    final client = session.sshClient;
    if (client == null) {
      throw UnsupportedError('系统管理仅支持 SSH 连接');
    }
    final process = await client.execute(command);
    if (stdinText != null) {
      process.stdin.add(Uint8List.fromList(utf8.encode(stdinText)));
    }
    await process.stdin.close();
    try {
      final values = await Future.wait<String>([
        utf8.decoder.bind(process.stdout).join(),
        utf8.decoder.bind(process.stderr).join(),
      ]).timeout(timeout);
      await process.done.timeout(const Duration(seconds: 2));
      final result = _RemoteResult(
        stdout: values[0],
        stderr: values[1],
        exitCode: process.exitCode ?? 0,
      );
      if (!acceptedExitCodes.contains(result.exitCode)) {
        final message = result.stderr.trim().isNotEmpty
            ? result.stderr.trim()
            : result.stdout.trim().isNotEmpty
                ? result.stdout.trim()
                : '远程命令执行失败';
        throw RemoteCommandException(message, exitCode: result.exitCode);
      }
      return result;
    } on TimeoutException {
      process.close();
      throw TimeoutException('远程系统管理命令执行超时');
    }
  }

  static bool _isDockerPermissionError(String message) {
    final value = message.toLowerCase();
    return (value.contains('permission denied') ||
            value.contains('got permission denied')) &&
        (value.contains('docker.sock') ||
            value.contains('docker daemon') ||
            value.contains('connect'));
  }

  static bool _isServicePermissionError(String message) {
    final value = message.toLowerCase();
    return value.contains('permission denied') ||
        value.contains('access denied') ||
        value.contains('authentication is required') ||
        value.contains('interactive authentication required') ||
        value.contains('must be root') ||
        value.contains('a password is required') ||
        value.contains('operation not permitted') ||
        value.contains('superuser privileges');
  }

  static RemoteServiceState _systemdState(String active, String sub) {
    if (active == 'failed' || sub == 'failed') {
      return RemoteServiceState.failed;
    }
    if (active == 'active' ||
        const {'running', 'listening', 'exited'}.contains(sub)) {
      return RemoteServiceState.running;
    }
    if (active == 'inactive' || const {'dead', 'stopped'}.contains(sub)) {
      return RemoteServiceState.stopped;
    }
    return RemoteServiceState.unknown;
  }

  static Map<String, String> _parseDockerLabels(String raw) {
    final result = <String, String>{};
    final expression = RegExp(r'(?:^|,)([^=,]+)=((?:(?!,[^=,]+=).)*)');
    for (final match in expression.allMatches(raw)) {
      final key = match.group(1)?.trim() ?? '';
      if (key.isEmpty) continue;
      result[key] = match.group(2)?.trim() ?? '';
    }
    return result;
  }

  static String _mapValue(
    Map<String, dynamic> value,
    List<String> keys,
  ) {
    for (final key in keys) {
      final result = value[key]?.toString();
      if (result?.isNotEmpty == true) return result!;
    }
    return '';
  }

  static int _composeStatusCount(String status, String state) {
    final match = RegExp('$state\\s*\\((\\d+)\\)', caseSensitive: false)
        .firstMatch(status);
    return int.tryParse(match?.group(1) ?? '') ?? 0;
  }

  static List<String> _splitComposeFiles(String value) => value
      .split(',')
      .map((file) => file.trim())
      .where((file) => file.isNotEmpty)
      .toList(growable: false);

  static String _parentDirectory(String path) {
    final normalized = path.replaceAll('\\', '/');
    final separator = normalized.lastIndexOf('/');
    if (separator <= 0) return '';
    return normalized.substring(0, separator);
  }

  static void _validateComposeProject(DockerComposeProject project) {
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}$').hasMatch(project.name)) {
      throw const FormatException('Compose 项目名称无效');
    }
    for (final value in [project.workingDirectory, ...project.configFiles]) {
      if (value.contains('\n') || value.contains('\x00')) {
        throw const FormatException('Compose 配置路径无效');
      }
    }
  }

  static List<RemoteProcess> _parsePortableProcesses(String raw) {
    final lines = const LineSplitter()
        .convert(raw)
        .where((line) => line.trim().isNotEmpty)
        .toList(growable: false);
    final headerIndex = lines.indexWhere(
      (line) => line.toUpperCase().split(RegExp(r'\s+')).contains('PID'),
    );
    if (headerIndex < 0) return const [];
    final header =
        lines[headerIndex].trim().toUpperCase().split(RegExp(r'\s+'));
    int column(String name) => header.indexOf(name);
    final pidColumn = column('PID');
    final ppidColumn = column('PPID');
    final userColumn = column('USER') >= 0 ? column('USER') : column('UID');
    final stateColumn = column('STAT') >= 0 ? column('STAT') : column('S');
    final cpuColumn = column('%CPU');
    final memoryColumn = column('%MEM');
    final rssColumn = column('RSS');
    final vszColumn = column('VSZ');
    final elapsedColumn = column('ELAPSED') >= 0
        ? column('ELAPSED')
        : column('ETIME') >= 0
            ? column('ETIME')
            : column('TIME');
    var commandColumn = column('COMMAND');
    if (commandColumn < 0) commandColumn = column('CMD');
    if (commandColumn < 0) commandColumn = column('ARGS');
    if (pidColumn < 0 || commandColumn < 0) return const [];

    String valueAt(List<String> values, int index, [String fallback = '']) =>
        index >= 0 && index < values.length ? values[index] : fallback;
    final result = <RemoteProcess>[];
    for (final line in lines.skip(headerIndex + 1)) {
      final values = line.trim().split(RegExp(r'\s+'));
      final pid = int.tryParse(valueAt(values, pidColumn));
      if (pid == null || pid <= 0 || commandColumn >= values.length) continue;
      result.add(
        RemoteProcess(
          pid: pid,
          ppid: int.tryParse(valueAt(values, ppidColumn)) ?? 0,
          user: valueAt(values, userColumn, '?'),
          state: valueAt(values, stateColumn, '?'),
          cpuPercent: double.tryParse(valueAt(values, cpuColumn)) ?? 0,
          memoryPercent: double.tryParse(valueAt(values, memoryColumn)) ?? 0,
          rssKb: int.tryParse(valueAt(values, rssColumn)) ?? 0,
          vszKb: int.tryParse(valueAt(values, vszColumn)) ?? 0,
          elapsed: valueAt(values, elapsedColumn, '-'),
          command: values.skip(commandColumn).join(' '),
        ),
      );
    }
    return result;
  }

  static DateTime? _epoch(String value) {
    final seconds = int.tryParse(value);
    if (seconds == null || seconds <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  }

  static void _validatePid(int pid) {
    if (pid <= 0) throw const FormatException('PID 必须大于 0');
  }

  static void _validateDockerId(String id) {
    if (!RegExp(r'^[a-zA-Z0-9]{1,64}$').hasMatch(id)) {
      throw const FormatException('容器或镜像 ID 无效');
    }
  }

  static void _validateServiceName(String name, ServiceManager manager) {
    if (!_validServiceName.hasMatch(name) ||
        (manager == ServiceManager.systemd && !name.endsWith('.service'))) {
      throw const FormatException('服务名称无效');
    }
  }

  static void _validateCaddyConfigPath(String value) {
    if (!value.startsWith('/') ||
        value.length > 1024 ||
        value.contains(RegExp(r'[\x00\r\n\t]'))) {
      throw const FormatException('Caddy 配置路径无效');
    }
  }

  static void _validateCaddySite(CaddySite site) {
    if (!_validCaddyId.hasMatch(site.id)) {
      throw const FormatException('Caddy 站点标识无效');
    }
    _validateCaddyAddress(site.address);
    _validateCaddyUpstreams(site.upstreams);
  }

  static void _validateCaddyAddress(String value) {
    final address = value.trim();
    if (address.isEmpty ||
        address.length > 255 ||
        address.contains(RegExp(r'[\s{}#;]'))) {
      throw const FormatException('请输入有效的站点地址');
    }
  }

  static void _validateCaddyUpstreams(List<String> values) {
    if (values.isEmpty || values.length > 16) {
      throw const FormatException('请至少填写一个有效的上游地址');
    }
    for (final value in values) {
      final upstream = value.trim();
      if (upstream.isEmpty ||
          upstream.length > 512 ||
          upstream.contains(RegExp(r'[\s{}#;]'))) {
        throw const FormatException('请至少填写一个有效的上游地址');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Cron Management
  // ---------------------------------------------------------------------------

  void setCronSudoPassword(ActiveTerminalSession session, String password) {
    _cronSudoPasswords[session.id] = password;
    _cronPrivileges[session.id] = _ServicePrivilege.sudoPassword;
  }

  void setFirewallSudoPassword(ActiveTerminalSession session, String password) {
    _firewallSudoPasswords[session.id] = password;
    _firewallPrivileges[session.id] = _ServicePrivilege.sudoPassword;
  }

  void setSshAdminSudoPassword(ActiveTerminalSession session, String password) {
    _sshAdminSudoPasswords[session.id] = password;
    _sshAdminPrivileges[session.id] = _ServicePrivilege.sudoPassword;
  }

  Future<List<CronJob>> listCronJobs(
    ActiveTerminalSession session, {
    CronScope scope = CronScope.user,
  }) async {
    if (scope == CronScope.system) {
      const cmd = 'if [ -f /etc/crontab ]; then '
          'echo "__NETCATTY_CRON_FILE__:/etc/crontab"; cat /etc/crontab; '
          'fi; '
          'for f in /etc/cron.d/*; do '
          '[ -f "\$f" ] && echo "__NETCATTY_CRON_FILE__:\$f" && cat "\$f"; '
          'done';
      final result = await _executeCronCommand(session, cmd);
      return parseSystemCrontabs(result.stdout);
    }
    final raw = await _readRawUserCrontab(session);
    return parseUserCrontab(raw);
  }

  Future<String> _readRawUserCrontab(ActiveTerminalSession session) async {
    final result = await _executeSession(
      session,
      'crontab -l 2>&1 || true',
    );
    final combined = '${result.stdout}\n${result.stderr}';
    if (_looksLikeEmptyCrontab(combined)) return '';
    if (_isServicePermissionError(combined)) {
      throw RemoteCommandException(combined.trim());
    }
    return result.stdout;
  }

  Future<List<CronJob>> upsertUserCronJob(
    ActiveTerminalSession session, {
    CronJob? existing,
    required String schedule,
    required String command,
    bool enabled = true,
  }) async {
    final raw = await _readRawUserCrontab(session);
    final updated = applyUserCrontabMutation(
      raw,
      existing: existing,
      schedule: schedule,
      command: command,
      enabled: enabled,
    );
    await _installUserCrontab(session, updated);
    return parseUserCrontab(updated);
  }

  Future<List<CronJob>> toggleUserCronJob(
    ActiveTerminalSession session,
    CronJob job,
    bool enabled,
  ) async {
    final raw = await _readRawUserCrontab(session);
    final updated = applyUserCrontabMutation(
      raw,
      existing: job,
      schedule: job.schedule,
      command: job.command,
      enabled: enabled,
    );
    await _installUserCrontab(session, updated);
    return parseUserCrontab(updated);
  }

  Future<List<CronJob>> deleteUserCronJob(
    ActiveTerminalSession session,
    CronJob job,
  ) async {
    final raw = await _readRawUserCrontab(session);
    final updated = applyUserCrontabMutation(
      raw,
      existing: job,
      schedule: job.schedule,
      command: job.command,
      enabled: job.enabled,
      delete: true,
    );
    await _installUserCrontab(session, updated);
    return parseUserCrontab(updated);
  }

  Future<void> _installUserCrontab(
    ActiveTerminalSession session,
    String content,
  ) async {
    final cmd = buildAtomicCrontabInstallCommand(content);
    await _executeSession(session, cmd);
  }

  static bool _looksLikeEmptyCrontab(String output) {
    final lower = output.toLowerCase();
    return lower.contains('no crontab for') || lower.contains('没有 crontab');
  }

  static void validateCronCommand(String command) {
    final trimmed = command.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('执行命令不能为空');
    }
    if (trimmed.contains(RegExp(r'[\x00\r\n]'))) {
      throw const FormatException('Cron 命令不能包含换行符或控制字符');
    }
  }

  /// Parses `crontab -l` output into [CronJob] entries, recognizing disabled
  /// `# <valid-cron> <command>` lines while preserving comments and env vars.
  static List<CronJob> parseUserCrontab(String raw) {
    final result = <CronJob>[];
    final lines = const LineSplitter().convert(raw);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;

      final enabled = !trimmed.startsWith('#');
      final body = enabled ? trimmed : trimmed.substring(1).trimLeft();
      final parsed = _parseCronSpecAndCommand(body, hasUserField: false);
      if (parsed == null) continue;
      result.add(
        CronJob(
          id: 'user-$i-${parsed.schedule}-${parsed.command.hashCode}',
          schedule: parsed.schedule,
          command: parsed.command,
          enabled: enabled,
          sourceFile: 'crontab',
          lineIndex: i,
          rawLine: line,
        ),
      );
    }
    return result;
  }

  /// Parses `/etc/crontab` and `/etc/cron.d/*` concatenated sections.
  static List<CronJob> parseSystemCrontabs(String rawCombined) {
    final result = <CronJob>[];
    var currentFile = '/etc/crontab';
    final lines = const LineSplitter().convert(rawCombined);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.startsWith('__NETCATTY_CRON_FILE__:')) {
        currentFile = line.substring('__NETCATTY_CRON_FILE__:'.length).trim();
        continue;
      }
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final enabled = !trimmed.startsWith('#');
      final body = enabled ? trimmed : trimmed.substring(1).trimLeft();
      final parsed = _parseCronSpecAndCommand(body, hasUserField: true);
      if (parsed == null) continue;
      result.add(
        CronJob(
          id: '$currentFile-$i-${parsed.schedule}',
          schedule: parsed.schedule,
          command: parsed.command,
          enabled: enabled,
          user: parsed.user,
          sourceFile: currentFile,
          lineIndex: i,
          rawLine: line,
        ),
      );
    }
    return result;
  }

  static ({String schedule, String? user, String command})?
      _parseCronSpecAndCommand(
    String body, {
    required bool hasUserField,
  }) {
    if (body.isEmpty) return null;
    if (body.startsWith('@')) {
      final match = RegExp(r'^(@\S+)\s+(.+)$').firstMatch(body);
      if (match == null) return null;
      final schedule = match.group(1)!;
      if (validateCronExpression(schedule) != null) return null;
      final rest = match.group(2)!.trim();
      if (!hasUserField) {
        return (schedule: schedule, user: null, command: rest);
      }
      final userMatch = RegExp(r'^(\S+)\s+(.+)$').firstMatch(rest);
      if (userMatch == null) return null;
      return (
        schedule: schedule,
        user: userMatch.group(1)!,
        command: userMatch.group(2)!.trim(),
      );
    }
    final pattern = hasUserField
        ? RegExp(r'^(\S+\s+\S+\s+\S+\s+\S+\s+\S+)\s+(\S+)\s+(.+)$')
        : RegExp(r'^(\S+\s+\S+\s+\S+\s+\S+\s+\S+)\s+(.+)$');
    final match = pattern.firstMatch(body);
    if (match == null) return null;
    final schedule = match.group(1)!.replaceAll(RegExp(r'\s+'), ' ');
    if (validateCronExpression(schedule) != null) return null;
    if (hasUserField) {
      return (
        schedule: schedule,
        user: match.group(2)!,
        command: match.group(3)!.trim(),
      );
    }
    return (
      schedule: schedule,
      user: null,
      command: match.group(2)!.trim(),
    );
  }

  /// Mutates [existingRaw] crontab cleanly while preserving unrelated comments
  /// and environment variable assignments (`PATH=...`, `SHELL=...`, etc.).
  static String applyUserCrontabMutation(
    String existingRaw, {
    CronJob? existing,
    required String schedule,
    required String command,
    required bool enabled,
    bool delete = false,
  }) {
    final normalizedSchedule = schedule.trim().replaceAll(RegExp(r'\s+'), ' ');
    final normalizedCommand = command.trim();
    if (!delete) {
      final scheduleErr = validateCronExpression(normalizedSchedule);
      if (scheduleErr != null) throw FormatException(scheduleErr);
      validateCronCommand(normalizedCommand);
    }
    final lines = existingRaw.isEmpty
        ? <String>[]
        : const LineSplitter().convert(existingRaw).toList();
    final formattedLine = enabled
        ? '$normalizedSchedule $normalizedCommand'
        : '# $normalizedSchedule $normalizedCommand';

    var targetIndex = existing?.lineIndex ?? -1;
    if (targetIndex < 0 ||
        targetIndex >= lines.length ||
        lines[targetIndex] != existing?.rawLine) {
      targetIndex = existing == null
          ? -1
          : lines.indexWhere((line) => line == existing.rawLine);
    }

    if (delete) {
      if (targetIndex >= 0 && targetIndex < lines.length) {
        lines.removeAt(targetIndex);
      }
    } else if (targetIndex >= 0 && targetIndex < lines.length) {
      lines[targetIndex] = formattedLine;
    } else {
      lines.add(formattedLine);
    }

    if (lines.isEmpty) return '';
    return '${lines.join('\n')}\n';
  }

  /// Builds a POSIX-safe atomic command that backs up current crontab to a
  /// temp file, validates syntax and updates via `crontab -`, leaving the
  /// original crontab intact on any failure.
  static String buildAtomicCrontabInstallCommand(String content) {
    final normalized = content.isEmpty
        ? ''
        : (content.endsWith('\n') ? content : '$content\n');
    final b64 = base64Encode(utf8.encode(normalized));
    return 'bak=\$(mktemp /tmp/netcatty-cron-bak.XXXXXX) && '
        'new=\$(mktemp /tmp/netcatty-cron-new.XXXXXX) && '
        '(crontab -l > "\$bak" 2>/dev/null || true) && '
        'printf %s ${shellQuote(b64)} | '
        '(base64 -d 2>/dev/null || base64 -D) > "\$new" && '
        'crontab - < "\$new" && '
        'rm -f "\$bak" "\$new" || '
        '{ s=\$?; rm -f "\$bak" "\$new"; exit \$s; }';
  }

  // ---------------------------------------------------------------------------
  // Firewall Management (ufw / firewalld)
  // ---------------------------------------------------------------------------

  Future<FirewallStatus> firewallStatus(ActiveTerminalSession session) async {
    const detectScript = 'LC_ALL=C; '
        'has_ufw=0; command -v ufw >/dev/null 2>&1 && has_ufw=1; '
        'has_fwd=0; command -v firewall-cmd >/dev/null 2>&1 && has_fwd=1; '
        'echo "__UFW_PRESENT__=\$has_ufw"; '
        'echo "__FWD_PRESENT__=\$has_fwd"; '
        'if [ "\$has_ufw" = 1 ]; then '
        'echo "__UFW_VERBOSE__"; ufw status verbose 2>&1 || true; '
        'echo "__UFW_NUMBERED__"; ufw status numbered 2>&1 || true; '
        'fi; '
        'if [ "\$has_fwd" = 1 ]; then '
        'echo "__FWD_STATE__"; firewall-cmd --state 2>&1 || true; '
        'echo "__FWD_DEFAULT_ZONE__"; firewall-cmd --get-default-zone 2>&1 || true; '
        'echo "__FWD_ACTIVE_ZONES__"; firewall-cmd --get-active-zones 2>&1 || true; '
        'echo "__FWD_LIST_ALL__"; firewall-cmd --list-all 2>&1 || true; '
        'fi';

    final result = await _executeFirewallCommand(
      session,
      detectScript,
      requireRootOutputCheck: true,
    );
    return parseFirewallStatusOutput(
      result.stdout,
      sshPort: session.host.port,
    );
  }

  Future<void> addFirewallRule(
    ActiveTerminalSession session, {
    required FirewallStatus status,
    required FirewallRuleMode mode,
    required FirewallAction action,
    String? port,
    String protocol = 'tcp',
    String? service,
    String? sourceIp,
  }) async {
    final cmd = buildAddFirewallRuleCommand(
      backend: status.backend,
      mode: mode,
      action: action,
      port: port,
      protocol: protocol,
      service: service,
      sourceIp: sourceIp,
      zone: status.activeZone,
    );
    await _executeFirewallCommand(session, cmd);
  }

  Future<void> deleteFirewallRule(
    ActiveTerminalSession session, {
    required FirewallStatus status,
    required FirewallRule rule,
  }) async {
    final cmd = buildDeleteFirewallRuleCommand(
      backend: status.backend,
      rule: rule,
      zone: status.activeZone,
    );
    await _executeFirewallCommand(session, cmd);
  }

  Future<void> setFirewallEnabled(
    ActiveTerminalSession session, {
    required FirewallBackend backend,
    required bool enabled,
  }) async {
    final cmd = buildToggleFirewallCommand(backend: backend, enabled: enabled);
    await _executeFirewallCommand(session, cmd);
  }

  Future<void> reloadFirewall(
    ActiveTerminalSession session, {
    required FirewallBackend backend,
  }) async {
    final cmd = buildReloadFirewallCommand(backend);
    await _executeFirewallCommand(session, cmd);
  }

  static FirewallStatus parseFirewallStatusOutput(
    String raw, {
    required int sshPort,
  }) {
    final sections = <String, StringBuffer>{};
    String? currentKey;
    var hasUfw = false;
    var hasFwd = false;

    for (final line in const LineSplitter().convert(raw)) {
      if (line.startsWith('__UFW_PRESENT__=')) {
        hasUfw = line.endsWith('=1');
        continue;
      }
      if (line.startsWith('__FWD_PRESENT__=')) {
        hasFwd = line.endsWith('=1');
        continue;
      }
      if (line == '__UFW_VERBOSE__' ||
          line == '__UFW_NUMBERED__' ||
          line == '__FWD_STATE__' ||
          line == '__FWD_DEFAULT_ZONE__' ||
          line == '__FWD_ACTIVE_ZONES__' ||
          line == '__FWD_LIST_ALL__') {
        currentKey = line;
        sections.putIfAbsent(line, StringBuffer.new);
        continue;
      }
      if (currentKey != null) {
        sections[currentKey]!.writeln(line);
      }
    }

    if (!hasUfw && !hasFwd) {
      return FirewallStatus(
        backend: FirewallBackend.none,
        installed: false,
        active: false,
        sshPort: sshPort,
      );
    }

    final ufwVerbose = sections['__UFW_VERBOSE__']?.toString() ?? '';
    final ufwNumbered = sections['__UFW_NUMBERED__']?.toString() ?? '';
    final fwdState = sections['__FWD_STATE__']?.toString() ?? '';
    final fwdDefaultZone = sections['__FWD_DEFAULT_ZONE__']?.toString() ?? '';
    final fwdActiveZones = sections['__FWD_ACTIVE_ZONES__']?.toString() ?? '';
    final fwdListAll = sections['__FWD_LIST_ALL__']?.toString() ?? '';

    final ufwActive = RegExp(
      r'^Status:\s*active\b',
      multiLine: true,
      caseSensitive: false,
    ).hasMatch(ufwVerbose);
    final fwdActive = fwdState.trim().toLowerCase() == 'running';

    if (hasUfw && (ufwActive || !hasFwd || !fwdActive)) {
      return parseUfwStatus(ufwVerbose, ufwNumbered, sshPort: sshPort);
    }
    return parseFirewalldStatus(
      fwdState,
      fwdDefaultZone,
      fwdActiveZones,
      fwdListAll,
      sshPort: sshPort,
    );
  }

  static FirewallStatus parseUfwStatus(
    String verbose,
    String numbered, {
    required int sshPort,
  }) {
    final active = RegExp(
      r'^Status:\s*active\b',
      multiLine: true,
      caseSensitive: false,
    ).hasMatch(verbose);

    var defaultIn = '';
    var defaultOut = '';
    final defMatch = RegExp(
      r'Default:\s*([a-zA-Z]+)\s*\(incoming\)(?:,\s*([a-zA-Z]+)\s*\(outgoing\))?',
      caseSensitive: false,
    ).firstMatch(verbose);
    if (defMatch != null) {
      defaultIn = defMatch.group(1)!.toLowerCase();
      defaultOut = defMatch.group(2)?.toLowerCase() ?? '';
    }

    final rules = <FirewallRule>[];
    final numberedPattern = RegExp(
      r'^\[\s*(\d+)\]\s+(.+?)\s+(ALLOW|DENY|REJECT|LIMIT)(?:\s+(IN|OUT|FWD))?\s+(.+)$',
      caseSensitive: false,
    );
    for (final rawLine in const LineSplitter().convert(numbered)) {
      final line = rawLine.trim();
      final match = numberedPattern.firstMatch(line);
      if (match == null) continue;
      final index = int.tryParse(match.group(1)!);
      final toPart = match.group(2)!.trim();
      final actionWord = match.group(3)!.toUpperCase();
      final direction = match.group(4)?.toUpperCase() ?? 'IN';
      final fromPart = match.group(5)!.trim();

      final action = switch (actionWord) {
        'DENY' => FirewallAction.deny,
        'REJECT' => FirewallAction.reject,
        _ => FirewallAction.allow,
      };
      final parsedTarget = _parseUfwTarget(toPart);
      rules.add(
        FirewallRule(
          id: 'ufw-$index-${line.hashCode}',
          index: index,
          port: parsedTarget.port,
          protocol: parsedTarget.protocol,
          service: parsedTarget.service,
          action: action,
          direction: direction,
          source: fromPart,
          raw: line,
        ),
      );
    }

    return FirewallStatus(
      backend: FirewallBackend.ufw,
      installed: true,
      active: active,
      defaultIncoming: defaultIn,
      defaultOutgoing: defaultOut,
      rules: rules,
      sshPort: sshPort,
    );
  }

  static ({String? port, String protocol, String? service}) _parseUfwTarget(
    String target,
  ) {
    final cleaned = target.replaceAll(RegExp(r'\s*\(v6\)$'), '').trim();
    if (cleaned.toLowerCase() == 'anywhere') {
      return (port: null, protocol: 'any', service: null);
    }
    final portProto =
        RegExp(r'^(\d+(?:[:,-]\d+)*)/(tcp|udp)$', caseSensitive: false)
            .firstMatch(cleaned);
    if (portProto != null) {
      return (
        port: portProto.group(1)!,
        protocol: portProto.group(2)!.toLowerCase(),
        service: null,
      );
    }
    if (RegExp(r'^\d+(?:[:,-]\d+)*$').hasMatch(cleaned)) {
      return (port: cleaned, protocol: 'any', service: null);
    }
    return (port: null, protocol: 'any', service: cleaned);
  }

  static FirewallStatus parseFirewalldStatus(
    String stateOut,
    String defaultZoneOut,
    String activeZonesOut,
    String listAllOut, {
    required int sshPort,
  }) {
    final active = stateOut.trim().toLowerCase() == 'running';
    final zones = <String>[];
    for (final line in const LineSplitter().convert(activeZonesOut)) {
      if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('\t')) {
        zones.add(line.trim());
      }
    }
    var activeZone = defaultZoneOut.trim();
    if (activeZone.isEmpty && zones.isNotEmpty) {
      activeZone = zones.first;
    }

    var target = '';
    final rules = <FirewallRule>[];
    var readingRichRules = false;

    for (final rawLine in const LineSplitter().convert(listAllOut)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (!rawLine.startsWith('  ') && line.contains('(')) {
        if (activeZone.isEmpty) {
          activeZone = line.split(' ').first.trim();
        }
        continue;
      }
      if (line.startsWith('target:')) {
        readingRichRules = false;
        target = line.substring('target:'.length).trim();
        continue;
      }
      if (line.startsWith('services:')) {
        readingRichRules = false;
        final servicesStr = line.substring('services:'.length).trim();
        for (final svc in servicesStr.split(RegExp(r'\s+'))) {
          if (svc.isEmpty) continue;
          rules.add(
            FirewallRule(
              id: 'fwd-svc-$svc',
              action: FirewallAction.allow,
              service: svc,
              zone: activeZone,
              raw: 'service:$svc',
            ),
          );
        }
        continue;
      }
      if (line.startsWith('ports:')) {
        readingRichRules = false;
        final portsStr = line.substring('ports:'.length).trim();
        for (final spec in portsStr.split(RegExp(r'\s+'))) {
          if (spec.isEmpty) continue;
          final parts = spec.split('/');
          final p = parts[0];
          final proto = parts.length > 1 ? parts[1].toLowerCase() : 'tcp';
          rules.add(
            FirewallRule(
              id: 'fwd-port-$spec',
              action: FirewallAction.allow,
              port: p,
              protocol: proto,
              zone: activeZone,
              raw: spec,
            ),
          );
        }
        continue;
      }
      if (line.startsWith('rich rules:')) {
        readingRichRules = true;
        final inline = line.substring('rich rules:'.length).trim();
        if (inline.isNotEmpty) {
          rules.add(_parseFirewalldRichRule(inline, activeZone));
        }
        continue;
      }
      if (readingRichRules) {
        if (line.startsWith('rule ')) {
          rules.add(_parseFirewalldRichRule(line, activeZone));
        } else if (line.contains(':')) {
          readingRichRules = false;
        }
      }
    }

    return FirewallStatus(
      backend: FirewallBackend.firewalld,
      installed: true,
      active: active,
      defaultIncoming: target.toLowerCase(),
      activeZone: activeZone,
      zones: zones,
      rules: rules,
      sshPort: sshPort,
    );
  }

  static FirewallRule _parseFirewalldRichRule(String rawRule, String zone) {
    final lower = rawRule.toLowerCase();
    final action = lower.endsWith(' drop')
        ? FirewallAction.deny
        : lower.endsWith(' reject')
            ? FirewallAction.reject
            : FirewallAction.allow;
    final srcMatch = RegExp(r'source address="([^"]+)"').firstMatch(rawRule);
    final portMatch = RegExp(
      r'port port="([^"]+)" protocol="([^"]+)"',
    ).firstMatch(rawRule);
    final svcMatch = RegExp(r'service name="([^"]+)"').firstMatch(rawRule);
    return FirewallRule(
      id: 'fwd-rich-${rawRule.hashCode}',
      action: action,
      source: srcMatch?.group(1),
      port: portMatch?.group(1),
      protocol: portMatch?.group(2)?.toLowerCase() ?? 'any',
      service: svcMatch?.group(1),
      zone: zone,
      raw: rawRule,
    );
  }

  static String validateFirewallPort(
    String raw, {
    required FirewallBackend backend,
  }) {
    final trimmed = raw.trim();
    final rangeMatch =
        RegExp(r'^(\d{1,5})(?:[:\-](\d{1,5}))?$').firstMatch(trimmed);
    if (rangeMatch == null) {
      throw const FormatException('端口格式无效，请输入 1-65535 或端口范围');
    }
    final start = int.parse(rangeMatch.group(1)!);
    final endStr = rangeMatch.group(2);
    if (start < 1 || start > 65535) {
      throw const FormatException('端口号必须在 1 到 65535 之间');
    }
    if (endStr == null) return '$start';
    final end = int.parse(endStr);
    if (end < 1 || end > 65535 || start >= end) {
      throw const FormatException('端口范围无效（起始端口须小于结束端口）');
    }
    final sep = backend == FirewallBackend.firewalld ? '-' : ':';
    return '$start$sep$end';
  }

  static String validateFirewallServiceName(String raw) {
    final trimmed = raw.trim();
    if (!RegExp(r'^[a-zA-Z0-9._+-]{1,64}$').hasMatch(trimmed)) {
      throw const FormatException('服务名称无效');
    }
    return trimmed;
  }

  static String validateFirewallSourceCidr(String raw) {
    final trimmed = raw.trim();
    final slashParts = trimmed.split('/');
    if (slashParts.length > 2 || slashParts.isEmpty) {
      throw const FormatException('来源 IP 或 CIDR 格式无效');
    }
    final addr = InternetAddress.tryParse(slashParts[0]);
    if (addr == null) {
      throw const FormatException('来源 IP 地址格式无效');
    }
    if (slashParts.length == 2) {
      final prefix = int.tryParse(slashParts[1]);
      final maxPrefix = addr.type == InternetAddressType.IPv6 ? 128 : 32;
      if (prefix == null || prefix < 0 || prefix > maxPrefix) {
        throw const FormatException('CIDR 子网掩码长度无效');
      }
      return '${addr.address}/$prefix';
    }
    return addr.address;
  }

  static String _validateFirewallProtocol(String protocol) {
    final lower = protocol.trim().toLowerCase();
    if (!const {'tcp', 'udp', 'any'}.contains(lower)) {
      throw const FormatException('协议仅支持 tcp、udp 或 any');
    }
    return lower;
  }

  static String buildAddFirewallRuleCommand({
    required FirewallBackend backend,
    required FirewallRuleMode mode,
    required FirewallAction action,
    String? port,
    String protocol = 'tcp',
    String? service,
    String? sourceIp,
    String zone = '',
  }) {
    if (backend == FirewallBackend.none) {
      throw const FormatException('未检测到可用的防火墙');
    }
    if (backend == FirewallBackend.ufw) {
      final verb = switch (action) {
        FirewallAction.allow => 'allow',
        FirewallAction.deny => 'deny',
        FirewallAction.reject => 'reject',
      };
      switch (mode) {
        case FirewallRuleMode.port:
          final validPort = validateFirewallPort(port ?? '', backend: backend);
          final proto = _validateFirewallProtocol(protocol);
          final spec = proto == 'any' ? validPort : '$validPort/$proto';
          if (sourceIp != null && sourceIp.trim().isNotEmpty) {
            final validIp = validateFirewallSourceCidr(sourceIp);
            return 'ufw $verb from ${shellQuote(validIp)} to any port ${shellQuote(validPort)}${proto == 'any' ? '' : ' proto $proto'}';
          }
          return 'ufw $verb ${shellQuote(spec)}';
        case FirewallRuleMode.service:
          final validSvc = validateFirewallServiceName(service ?? '');
          return 'ufw $verb ${shellQuote(validSvc)}';
        case FirewallRuleMode.source:
          final validIp = validateFirewallSourceCidr(sourceIp ?? '');
          return 'ufw $verb from ${shellQuote(validIp)}';
      }
    }

    // firewalld
    final zoneFlag = zone.trim().isNotEmpty &&
            RegExp(r'^[a-zA-Z0-9._-]{1,64}$').hasMatch(zone.trim())
        ? '--zone=${shellQuote(zone.trim())} '
        : '';
    final isAllow = action == FirewallAction.allow;
    final richVerdict = switch (action) {
      FirewallAction.allow => 'accept',
      FirewallAction.deny => 'drop',
      FirewallAction.reject => 'reject',
    };

    switch (mode) {
      case FirewallRuleMode.port:
        final validPort = validateFirewallPort(port ?? '', backend: backend);
        final proto = _validateFirewallProtocol(protocol);
        final protocols = proto == 'any' ? ['tcp', 'udp'] : [proto];
        if (isAllow && (sourceIp == null || sourceIp.trim().isEmpty)) {
          final flags = protocols
              .map((p) => '--add-port=${shellQuote('$validPort/$p')}')
              .join(' ');
          return 'firewall-cmd --permanent $zoneFlag$flags && firewall-cmd --reload';
        }
        final srcClause = (sourceIp != null && sourceIp.trim().isNotEmpty)
            ? 'source address="${validateFirewallSourceCidr(sourceIp)}" '
            : '';
        final cmds = protocols.map((p) {
          final family =
              (sourceIp != null && sourceIp.contains(':')) ? 'ipv6' : 'ipv4';
          final rich =
              'rule family="$family" ${srcClause}port port="$validPort" protocol="$p" $richVerdict';
          return 'firewall-cmd --permanent $zoneFlag--add-rich-rule=${shellQuote(rich)}';
        }).join(' && ');
        return '$cmds && firewall-cmd --reload';

      case FirewallRuleMode.service:
        final validSvc = validateFirewallServiceName(service ?? '');
        if (isAllow) {
          return 'firewall-cmd --permanent $zoneFlag--add-service=${shellQuote(validSvc)} && firewall-cmd --reload';
        }
        final rich = 'rule service name="$validSvc" $richVerdict';
        return 'firewall-cmd --permanent $zoneFlag--add-rich-rule=${shellQuote(rich)} && firewall-cmd --reload';

      case FirewallRuleMode.source:
        final validIp = validateFirewallSourceCidr(sourceIp ?? '');
        if (isAllow) {
          return 'firewall-cmd --permanent $zoneFlag--add-source=${shellQuote(validIp)} && firewall-cmd --reload';
        }
        final family = validIp.contains(':') ? 'ipv6' : 'ipv4';
        final rich =
            'rule family="$family" source address="$validIp" $richVerdict';
        return 'firewall-cmd --permanent $zoneFlag--add-rich-rule=${shellQuote(rich)} && firewall-cmd --reload';
    }
  }

  static String buildDeleteFirewallRuleCommand({
    required FirewallBackend backend,
    required FirewallRule rule,
    String zone = '',
  }) {
    if (backend == FirewallBackend.ufw) {
      final index = rule.index;
      if (index == null || index <= 0) {
        throw const FormatException('UFW 规则编号无效');
      }
      return 'ufw --force delete $index';
    }
    if (backend == FirewallBackend.firewalld) {
      final effectiveZone = (rule.zone?.trim().isNotEmpty ?? false)
          ? rule.zone!.trim()
          : zone.trim();
      final zoneFlag = effectiveZone.isNotEmpty &&
              RegExp(r'^[a-zA-Z0-9._-]{1,64}$').hasMatch(effectiveZone)
          ? '--zone=${shellQuote(effectiveZone)} '
          : '';
      if (rule.raw.startsWith('rule ')) {
        return 'firewall-cmd --permanent $zoneFlag--remove-rich-rule=${shellQuote(rule.raw)} && firewall-cmd --reload';
      }
      if (rule.service != null && rule.service!.isNotEmpty) {
        final svc = validateFirewallServiceName(rule.service!);
        return 'firewall-cmd --permanent $zoneFlag--remove-service=${shellQuote(svc)} && firewall-cmd --reload';
      }
      if (rule.port != null && rule.port!.isNotEmpty) {
        final p = validateFirewallPort(rule.port!, backend: backend);
        final proto = _validateFirewallProtocol(rule.protocol);
        return 'firewall-cmd --permanent $zoneFlag--remove-port=${shellQuote('$p/$proto')} && firewall-cmd --reload';
      }
      throw const FormatException('无法识别要删除的 firewalld 规则');
    }
    throw const FormatException('未检测到可用的防火墙');
  }

  static String buildToggleFirewallCommand({
    required FirewallBackend backend,
    required bool enabled,
  }) =>
      switch (backend) {
        FirewallBackend.ufw => enabled ? 'ufw --force enable' : 'ufw disable',
        FirewallBackend.firewalld => enabled
            ? '(systemctl start firewalld 2>/dev/null || service firewalld start)'
            : '(systemctl stop firewalld 2>/dev/null || service firewalld stop)',
        FirewallBackend.none => throw const FormatException('未检测到可用的防火墙'),
      };

  static String buildReloadFirewallCommand(FirewallBackend backend) =>
      switch (backend) {
        FirewallBackend.ufw => 'ufw reload',
        FirewallBackend.firewalld => 'firewall-cmd --reload',
        FirewallBackend.none => throw const FormatException('未检测到可用的防火墙'),
      };

  Future<_RemoteResult> _executeCronCommand(
    ActiveTerminalSession session,
    String command,
  ) =>
      _executePrivilegedCommand(
        session,
        command,
        privileges: _cronPrivileges,
        sudoPasswords: _cronSudoPasswords,
        onPasswordRequired: (msg) => CronSudoPasswordRequired(msg),
        promptMessage: '读取或修改 Cron 定时任务需要管理员权限，且 sudo 需要密码。',
      );

  Future<_RemoteResult> _executeFirewallCommand(
    ActiveTerminalSession session,
    String command, {
    bool requireRootOutputCheck = false,
  }) =>
      _executePrivilegedCommand(
        session,
        command,
        privileges: _firewallPrivileges,
        sudoPasswords: _firewallSudoPasswords,
        onPasswordRequired: (msg) => FirewallSudoPasswordRequired(msg),
        promptMessage: '管理防火墙规则需要管理员权限，且 sudo 需要密码。',
        checkOutputPermissionError: requireRootOutputCheck,
      );

  // ---------------------------------------------------------------------------
  // SSH Login, Authorized Keys, Fail2ban & Password Management
  // ---------------------------------------------------------------------------

  Future<SshManagementSnapshot> sshManagementStatus(
    ActiveTerminalSession session,
  ) async {
    final user = _resolveSessionUsername(session);
    final homeExpr = _homeResolutionShellExpr(user);
    final detectCmd = 'LC_ALL=C; '
        'cur_user=${user.isEmpty ? r'"$(id -un)"' : shellQuote(user)}; '
        'echo "__SSH_USER__=\$cur_user"; '
        'target_home=\$($homeExpr); '
        '[ -n "\$target_home" ] || target_home="\$HOME"; '
        'echo "__SSHD_DROPIN_EXISTS__=\$([ -d /etc/ssh/sshd_config.d ] && echo 1 || echo 0)"; '
        'echo "__SSHD_T__"; '
        '(sshd -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null || sshd -T 2>/dev/null || /usr/sbin/sshd -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null || /usr/sbin/sshd -T 2>/dev/null || true); '
        'echo "__SSHD_CONF__"; '
        'cat /etc/ssh/sshd_config 2>/dev/null || true; '
        'echo "__AUTH_KEYS__"; '
        '[ -f "\$target_home/.ssh/authorized_keys" ] && cat "\$target_home/.ssh/authorized_keys" 2>/dev/null || true; '
        'has_f2b=0; command -v fail2ban-client >/dev/null 2>&1 && has_f2b=1; '
        'echo "__F2B_PRESENT__=\$has_f2b"; '
        'if [ "\$has_f2b" = 1 ]; then '
        'echo "__F2B_STATUS__"; fail2ban-client status 2>&1 || true; '
        'echo "__F2B_SSHD__"; fail2ban-client status sshd 2>&1 || true; '
        'echo "__F2B_PARAMS__"; '
        'bt=\$(fail2ban-client get sshd bantime 2>/dev/null || true); '
        'ft=\$(fail2ban-client get sshd findtime 2>/dev/null || true); '
        'mr=\$(fail2ban-client get sshd maxretry 2>/dev/null || true); '
        'echo "bantime=\$bt"; echo "findtime=\$ft"; echo "maxretry=\$mr"; '
        'fi; '
        'echo "__F2B_LOG__"; '
        '(tail -n 120 /var/log/fail2ban.log 2>/dev/null || journalctl -u fail2ban -n 80 --no-pager 2>/dev/null || true)';

    final result = await _executeSshAdminCommand(
      session,
      detectCmd,
      checkOutputPermissionError: true,
    );
    return parseSshManagementOutput(
      result.stdout,
      currentUser: user,
      activeSshPort: session.host.port,
    );
  }

  Future<SshLoginConfig> updateSshLoginConfig(
    ActiveTerminalSession session, {
    required SshLoginConfig current,
    required int port,
    required bool passwordAuthentication,
    required bool pubkeyAuthentication,
    required String permitRootLogin,
  }) async {
    validateSshPort(port);
    validatePermitRootLogin(permitRootLogin);
    if (!passwordAuthentication && !pubkeyAuthentication) {
      throw const FormatException('不能同时禁用密码登录和密钥登录，否则将无法连接服务器');
    }

    final readConf = await _executeSshAdminCommand(
      session,
      'cat /etc/ssh/sshd_config 2>/dev/null || true',
    );
    final patchedMain = patchSshdConfigContent(
      readConf.stdout,
      port: port,
      passwordAuthentication: passwordAuthentication,
      pubkeyAuthentication: pubkeyAuthentication,
      permitRootLogin: permitRootLogin,
    );
    final cmd = buildSshdUpdateCommand(
      patchedMainConfig: patchedMain,
      passwordAuthentication: passwordAuthentication,
      pubkeyAuthentication: pubkeyAuthentication,
      permitRootLogin: permitRootLogin,
      useDropInOverride: current.dropInDirExists,
    );
    await _executeSshAdminCommand(session, cmd);
    return current.copyWith(
      port: port,
      passwordAuthentication: passwordAuthentication,
      pubkeyAuthentication: pubkeyAuthentication,
      permitRootLogin: permitRootLogin,
    );
  }

  Future<void> addAuthorizedPublicKey(
    ActiveTerminalSession session, {
    required String publicKey,
    String? targetUser,
  }) async {
    final user = targetUser ?? _resolveSessionUsername(session);
    final cmd = SshKeyDeployService.buildDeployPublicKeyCommand(
      publicKey: publicKey,
      targetUser: user.isEmpty ? null : user,
    );
    await _executeSshAdminCommand(session, cmd);
  }

  Future<void> deleteAuthorizedPublicKey(
    ActiveTerminalSession session, {
    required AuthorizedPublicKey key,
    String? targetUser,
  }) async {
    final user = targetUser ?? _resolveSessionUsername(session);
    final validUser = user.isEmpty
        ? ''
        : SshKeyDeployService.validateTargetUsername(user) ?? '';
    final homeExpr = _homeResolutionShellExpr(validUser);
    final readCmd = 'target_home=\$($homeExpr); '
        '[ -n "\$target_home" ] || target_home="\$HOME"; '
        '[ -f "\$target_home/.ssh/authorized_keys" ] && cat "\$target_home/.ssh/authorized_keys" || true';
    final readResult = await _executeSshAdminCommand(session, readCmd);
    final nextContent = removeAuthorizedKeyLine(
      readResult.stdout,
      target: key,
    );
    final b64 = base64Encode(utf8.encode(nextContent));
    final chownStep = validUser.isEmpty
        ? ''
        : ' && if [ "\$(id -u)" -eq 0 ]; then chown ${shellQuote('$validUser:')} "\$ak"; fi';
    final writeCmd = 'target_home=\$($homeExpr); '
        '[ -n "\$target_home" ] || target_home="\$HOME"; '
        'ak="\$target_home/.ssh/authorized_keys"; '
        'new=\$(mktemp /tmp/netcatty-ak.XXXXXX) && '
        'printf %s ${shellQuote(b64)} | (base64 -d 2>/dev/null || base64 -D) > "\$new" && '
        'mv "\$new" "\$ak" && chmod 600 "\$ak"$chownStep || '
        '{ s=\$?; rm -f "\$new"; exit \$s; }';
    await _executeSshAdminCommand(session, writeCmd);
  }

  Future<void> unbanFail2banIp(
    ActiveTerminalSession session, {
    required String jail,
    required String ip,
  }) async {
    final validJail = validateFail2banJail(jail);
    final validIp = validateFail2banIp(ip);
    await _executeSshAdminCommand(
      session,
      'fail2ban-client set ${shellQuote(validJail)} unbanip ${shellQuote(validIp)}',
    );
  }

  Future<void> resetUserPassword(
    ActiveTerminalSession session, {
    required String username,
    required String newPassword,
  }) async {
    final validUser = validateUnixUsername(username);
    validatePasswordInput(newPassword);
    // Pass `user:password` strictly via stdin (`chpasswd`) — never in shell args.
    await _executePrivilegedCommand(
      session,
      'chpasswd',
      privileges: _sshAdminPrivileges,
      sudoPasswords: _sshAdminSudoPasswords,
      onPasswordRequired: (msg) => SshAdminSudoPasswordRequired(msg),
      promptMessage: '重置用户登录密码需要管理员权限，且 sudo 需要密码。',
      stdinPayload: '$validUser:$newPassword\n',
      wrapInSh: false,
    );
  }

  static String _resolveSessionUsername(ActiveTerminalSession session) {
    final u = session.host.username.trim();
    if (u.isEmpty) return '';
    try {
      return validateUnixUsername(u);
    } on FormatException {
      return '';
    }
  }

  static String _homeResolutionShellExpr(String validUser) {
    if (validUser.isEmpty) return r'printf %s "$HOME"';
    final q = shellQuote(validUser);
    return '(getent passwd $q 2>/dev/null | cut -d: -f6) || '
        'eval printf %s "~$validUser"';
  }

  static int validateSshPort(int port) {
    if (port < 1 || port > 65535) {
      throw const FormatException('SSH 端口必须在 1 到 65535 之间');
    }
    return port;
  }

  static String validatePermitRootLogin(String value) {
    final trimmed = value.trim().toLowerCase();
    if (!const {'yes', 'prohibit-password', 'no'}.contains(trimmed)) {
      throw const FormatException('不支持的 Root 登录策略');
    }
    return trimmed;
  }

  static String validateUnixUsername(String raw) {
    final trimmed = raw.trim();
    if (!RegExp(r'^[a-zA-Z_][a-zA-Z0-9_.-]{0,31}\$?$').hasMatch(trimmed)) {
      throw const FormatException('用户名格式无效');
    }
    return trimmed;
  }

  static void validatePasswordInput(String raw) {
    if (raw.isEmpty) {
      throw const FormatException('新密码不能为空');
    }
    if (raw.contains(RegExp(r'[\x00\r\n]'))) {
      throw const FormatException('密码不能包含换行或控制字符');
    }
  }

  static String validateFail2banJail(String raw) {
    final trimmed = raw.trim();
    if (!RegExp(r'^[a-zA-Z0-9._-]{1,64}$').hasMatch(trimmed)) {
      throw const FormatException('Jail 名称无效');
    }
    return trimmed;
  }

  static String validateFail2banIp(String raw) {
    final trimmed = raw.trim();
    final addr = InternetAddress.tryParse(trimmed);
    if (addr == null) {
      throw const FormatException('IP 地址格式无效');
    }
    return addr.address;
  }

  static SshManagementSnapshot parseSshManagementOutput(
    String raw, {
    required String currentUser,
    required int activeSshPort,
  }) {
    final sections = <String, StringBuffer>{};
    String? currentKey;
    var resolvedUser = currentUser;
    var dropInExists = false;
    var hasFail2ban = false;

    const markers = <String>{
      '__SSHD_T__',
      '__SSHD_CONF__',
      '__AUTH_KEYS__',
      '__F2B_STATUS__',
      '__F2B_SSHD__',
      '__F2B_PARAMS__',
      '__F2B_LOG__',
    };

    for (final line in const LineSplitter().convert(raw)) {
      if (line.startsWith('__SSH_USER__=')) {
        final u = line.substring('__SSH_USER__='.length).trim();
        if (u.isNotEmpty) resolvedUser = u;
        continue;
      }
      if (line.startsWith('__SSHD_DROPIN_EXISTS__=')) {
        dropInExists = line.endsWith('=1');
        continue;
      }
      if (line.startsWith('__F2B_PRESENT__=')) {
        hasFail2ban = line.endsWith('=1');
        continue;
      }
      if (markers.contains(line)) {
        currentKey = line;
        sections.putIfAbsent(line, StringBuffer.new);
        continue;
      }
      if (currentKey != null) {
        sections[currentKey]!.writeln(line);
      }
    }

    final sshdT = sections['__SSHD_T__']?.toString() ?? '';
    final sshdConf = sections['__SSHD_CONF__']?.toString() ?? '';
    final config = _parseSshdConfig(
      sshdT: sshdT,
      sshdConf: sshdConf,
      fallbackPort: activeSshPort,
      dropInExists: dropInExists,
    );

    final authKeysRaw = sections['__AUTH_KEYS__']?.toString() ?? '';
    final authorizedKeys = parseAuthorizedKeysContent(authKeysRaw);

    final fail2ban = _parseFail2banStatus(
      installed: hasFail2ban,
      statusRaw: sections['__F2B_STATUS__']?.toString() ?? '',
      sshdRaw: sections['__F2B_SSHD__']?.toString() ?? '',
      paramsRaw: sections['__F2B_PARAMS__']?.toString() ?? '',
      logsRaw: sections['__F2B_LOG__']?.toString() ?? '',
    );

    return SshManagementSnapshot(
      config: config,
      fail2ban: fail2ban,
      authorizedKeys: authorizedKeys,
      currentUser: resolvedUser,
      activeSshPort: activeSshPort,
    );
  }

  static SshLoginConfig _parseSshdConfig({
    required String sshdT,
    required String sshdConf,
    required int fallbackPort,
    required bool dropInExists,
  }) {
    var port = fallbackPort;
    var passwordAuth = true;
    var pubkeyAuth = true;
    var permitRoot = 'prohibit-password';

    if (sshdT.trim().isNotEmpty) {
      for (final rawLine in const LineSplitter().convert(sshdT)) {
        final line = rawLine.trim();
        if (line.isEmpty) continue;
        final parts = line.split(RegExp(r'\s+'));
        if (parts.length < 2) continue;
        final key = parts[0].toLowerCase();
        final val = parts[1].toLowerCase();
        switch (key) {
          case 'port':
            port = int.tryParse(val) ?? port;
          case 'passwordauthentication':
            passwordAuth = val == 'yes';
          case 'pubkeyauthentication':
            pubkeyAuth = val == 'yes';
          case 'permitrootlogin':
            permitRoot = val == 'without-password' ? 'prohibit-password' : val;
        }
      }
    } else if (sshdConf.trim().isNotEmpty) {
      for (final rawLine in const LineSplitter().convert(sshdConf)) {
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('#')) continue;
        final parts = line.split(RegExp(r'\s+'));
        if (parts.length < 2) continue;
        final key = parts[0].toLowerCase();
        final val = parts[1].toLowerCase();
        switch (key) {
          case 'port':
            port = int.tryParse(val) ?? port;
          case 'passwordauthentication':
            passwordAuth = val == 'yes';
          case 'pubkeyauthentication':
            pubkeyAuth = val == 'yes';
          case 'permitrootlogin':
            permitRoot = val == 'without-password' ? 'prohibit-password' : val;
        }
      }
    }

    return SshLoginConfig(
      port: port,
      passwordAuthentication: passwordAuth,
      pubkeyAuthentication: pubkeyAuth,
      permitRootLogin: permitRoot,
      dropInDirExists: dropInExists,
    );
  }

  static Fail2banStatus _parseFail2banStatus({
    required bool installed,
    required String statusRaw,
    required String sshdRaw,
    required String paramsRaw,
    required String logsRaw,
  }) {
    if (!installed) {
      return Fail2banStatus(
        installed: false,
        running: false,
        recentLogs: logsRaw.trim(),
      );
    }
    final statusLower = statusRaw.toLowerCase();
    final running = statusRaw.isNotEmpty &&
        !statusLower.contains('failed to access socket') &&
        !statusLower.contains('is fail2ban running') &&
        !statusLower.contains('error');

    final jails = <String>[];
    final jailMatch = RegExp(r'Jail list:\s*(.+)', caseSensitive: false)
        .firstMatch(statusRaw);
    if (jailMatch != null) {
      for (final j in jailMatch.group(1)!.split(',')) {
        final name = j.trim();
        if (name.isNotEmpty) jails.add(name);
      }
    }

    Fail2banJailStatus? sshdJail;
    if (sshdRaw.contains('Currently banned:') ||
        sshdRaw.contains('Currently failed:')) {
      int readInt(String key) {
        final m =
            RegExp('$key:\\s*(\\d+)', caseSensitive: false).firstMatch(sshdRaw);
        return int.tryParse(m?.group(1) ?? '') ?? 0;
      }

      final bannedIps = <String>[];
      final ipMatch = RegExp(r'Banned IP list:\s*(.*)', caseSensitive: false)
          .firstMatch(sshdRaw);
      if (ipMatch != null) {
        for (final ip in ipMatch.group(1)!.trim().split(RegExp(r'\s+'))) {
          if (ip.isNotEmpty) bannedIps.add(ip);
        }
      }

      String bantime = '';
      String findtime = '';
      String maxretry = '';
      for (final line in const LineSplitter().convert(paramsRaw)) {
        if (line.startsWith('bantime=')) {
          bantime = line.substring('bantime='.length).trim();
        } else if (line.startsWith('findtime=')) {
          findtime = line.substring('findtime='.length).trim();
        } else if (line.startsWith('maxretry=')) {
          maxretry = line.substring('maxretry='.length).trim();
        }
      }

      sshdJail = Fail2banJailStatus(
        name: 'sshd',
        currentlyFailed: readInt('Currently failed'),
        totalFailed: readInt('Total failed'),
        currentlyBanned: readInt('Currently banned'),
        totalBanned: readInt('Total banned'),
        bannedIps: bannedIps,
        bantime: bantime,
        findtime: findtime,
        maxretry: maxretry,
      );
    }

    return Fail2banStatus(
      installed: true,
      running: running,
      jails: jails,
      sshdJail: sshdJail,
      recentLogs: logsRaw.trim(),
    );
  }

  /// Parses an `~/.ssh/authorized_keys` file into structured key entries.
  static List<AuthorizedPublicKey> parseAuthorizedKeysContent(String raw) {
    final result = <AuthorizedPublicKey>[];
    final lines = const LineSplitter().convert(raw);
    final keyPattern = RegExp(
      r'(?:^|\s)(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(?:256|384|521)|'
      r'sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)'
      r'\s+([A-Za-z0-9+/=]+)(?:\s+(.*))?$',
    );
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final match = keyPattern.firstMatch(trimmed);
      if (match == null) continue;
      result.add(
        AuthorizedPublicKey(
          index: i,
          keyType: match.group(1)!,
          keyBody: match.group(2)!,
          comment: (match.group(3) ?? '').trim(),
          rawLine: line,
        ),
      );
    }
    return result;
  }

  static String removeAuthorizedKeyLine(
    String existingRaw, {
    required AuthorizedPublicKey target,
  }) {
    final lines = existingRaw.isEmpty
        ? <String>[]
        : const LineSplitter().convert(existingRaw).toList();
    var idx = target.index;
    if (idx < 0 ||
        idx >= lines.length ||
        lines[idx].trim() != target.rawLine.trim()) {
      idx = lines.indexWhere((l) => l.trim() == target.rawLine.trim());
    }
    if (idx >= 0 && idx < lines.length) {
      lines.removeAt(idx);
    }
    if (lines.isEmpty) return '';
    return '${lines.join('\n')}\n';
  }

  /// Patches `Port`, `PasswordAuthentication`, `PubkeyAuthentication`, and
  /// `PermitRootLogin` inside `/etc/ssh/sshd_config` preserving comments and
  /// unrelated directives (before any `Match` block when inserting new directives).
  static String patchSshdConfigContent(
    String original, {
    required int port,
    required bool passwordAuthentication,
    required bool pubkeyAuthentication,
    required String permitRootLogin,
  }) {
    validateSshPort(port);
    validatePermitRootLogin(permitRootLogin);
    final lines = original.isEmpty
        ? <String>[]
        : const LineSplitter().convert(original).toList();

    final desired = <String, String>{
      'port': 'Port $port',
      'passwordauthentication':
          'PasswordAuthentication ${passwordAuthentication ? 'yes' : 'no'}',
      'pubkeyauthentication':
          'PubkeyAuthentication ${pubkeyAuthentication ? 'yes' : 'no'}',
      'permitrootlogin': 'PermitRootLogin $permitRootLogin',
    };
    final replaced = <String>{};
    var firstMatchLine = lines.length;
    var inMatchBlock = false;

    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final directive = trimmed.split(RegExp(r'\s+')).first.toLowerCase();
      if (directive == 'match') {
        inMatchBlock = true;
        if (firstMatchLine == lines.length) firstMatchLine = i;
        continue;
      }
      if (inMatchBlock) continue;
      final replacement = desired[directive];
      if (replacement != null) {
        if (replaced.add(directive)) {
          lines[i] = replacement;
        } else if (directive == 'port') {
          // Comment out secondary `Port` lines so only the chosen port binds.
          lines[i] = '# ${lines[i]}';
        } else {
          lines[i] = replacement;
        }
      }
    }

    final missing = <String>[];
    for (final entry in desired.entries) {
      if (!replaced.contains(entry.key)) {
        missing.add(entry.value);
      }
    }
    if (missing.isNotEmpty) {
      lines.insertAll(firstMatchLine, missing);
    }
    return lines.isEmpty ? '' : '${lines.join('\n')}\n';
  }

  /// Builds an atomic update command with temp backups, optional `00-netcatty-mobile.conf`
  /// drop-in override (so cloud-init's `50-cloud-init.conf` cannot override auth flags),
  /// `sshd -t` config verification, automatic rollback on error, and `sshd` reload.
  static String buildSshdUpdateCommand({
    required String patchedMainConfig,
    required bool passwordAuthentication,
    required bool pubkeyAuthentication,
    required String permitRootLogin,
    required bool useDropInOverride,
  }) {
    final mainB64 = base64Encode(utf8.encode(patchedMainConfig));
    final dropInContent = '# Managed by Netcatty Mobile\n'
        'PasswordAuthentication ${passwordAuthentication ? 'yes' : 'no'}\n'
        'PubkeyAuthentication ${pubkeyAuthentication ? 'yes' : 'no'}\n'
        'PermitRootLogin ${validatePermitRootLogin(permitRootLogin)}\n';
    final dropInB64 = base64Encode(utf8.encode(dropInContent));

    const dropInPath = '/etc/ssh/sshd_config.d/00-netcatty-mobile.conf';
    final dropInApply = useDropInOverride
        ? 'has_old_d=0; [ -f $dropInPath ] && { cp $dropInPath "\$bak_d" && has_old_d=1; }; '
            'printf %s ${shellQuote(dropInB64)} | (base64 -d 2>/dev/null || base64 -D) > $dropInPath && '
            'chmod 644 $dropInPath && '
        : '';
    final dropInRestore = useDropInOverride
        ? 'if [ "\$has_old_d" = 1 ]; then cp "\$bak_d" $dropInPath; else rm -f $dropInPath; fi; '
        : '';

    return 'bak_m=\$(mktemp /tmp/netcatty-sshd-bak.XXXXXX) && '
        'bak_d=\$(mktemp /tmp/netcatty-sshdd-bak.XXXXXX) && '
        'cp -p /etc/ssh/sshd_config "\$bak_m" && '
        'printf %s ${shellQuote(mainB64)} | (base64 -d 2>/dev/null || base64 -D) > /etc/ssh/sshd_config && '
        '$dropInApply'
        '(sshd -t 2>&1 || /usr/sbin/sshd -t 2>&1) && '
        '(systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || '
        'service sshd reload 2>/dev/null || service ssh reload 2>/dev/null || '
        'rc-service sshd reload 2>/dev/null || killall -HUP sshd 2>/dev/null || true) && '
        'rm -f "\$bak_m" "\$bak_d" || '
        '{ s=\$?; cp "\$bak_m" /etc/ssh/sshd_config; ${dropInRestore}rm -f "\$bak_m" "\$bak_d"; exit \$s; }';
  }

  Future<_RemoteResult> _executeSshAdminCommand(
    ActiveTerminalSession session,
    String command, {
    bool checkOutputPermissionError = false,
  }) =>
      _executePrivilegedCommand(
        session,
        command,
        privileges: _sshAdminPrivileges,
        sudoPasswords: _sshAdminSudoPasswords,
        onPasswordRequired: (msg) => SshAdminSudoPasswordRequired(msg),
        promptMessage: '管理 SSH 登录与安全策略需要管理员权限，且 sudo 需要密码。',
        checkOutputPermissionError: checkOutputPermissionError,
      );

  Future<_RemoteResult> _executePrivilegedCommand(
    ActiveTerminalSession session,
    String command, {
    required Map<String, _ServicePrivilege> privileges,
    required Map<String, String> sudoPasswords,
    required Exception Function(String message) onPasswordRequired,
    required String promptMessage,
    bool checkOutputPermissionError = false,
    String? stdinPayload,
    bool wrapInSh = true,
  }) async {
    Future<_RemoteResult> runMode(_ServicePrivilege mode) {
      final extra = stdinPayload ?? '';
      return switch (mode) {
        _ServicePrivilege.direct => _executeSession(
            session,
            command,
            stdinText: extra.isEmpty ? null : extra,
          ),
        _ServicePrivilege.sudoNoPassword => _executeSession(
            session,
            wrapInSh
                ? 'sudo -n sh -c ${shellQuote(command)}'
                : 'sudo -n $command',
            stdinText: extra.isEmpty ? null : extra,
          ),
        _ServicePrivilege.sudoPassword => _executeSession(
            session,
            () {
              final sudoFlag = extra.isNotEmpty ? "-k -S -p ''" : "-S -p ''";
              return wrapInSh
                  ? 'sudo $sudoFlag sh -c ${shellQuote(command)}'
                  : 'sudo $sudoFlag $command';
            }(),
            stdinText: '${sudoPasswords[session.id] ?? ''}\n$extra',
          ),
      };
    }

    bool hasPermissionIssue(_RemoteResult result) {
      if (!checkOutputPermissionError) return false;
      final combined = '${result.stdout}\n${result.stderr}'.toLowerCase();
      return _isServicePermissionError(combined) ||
          combined.contains('need to be root') ||
          combined.contains('must be root');
    }

    final cached = privileges[session.id];
    var triedDirect = false;
    if (cached != null) {
      triedDirect = cached == _ServicePrivilege.direct;
      try {
        final result = await runMode(cached);
        if (!hasPermissionIssue(result)) return result;
        privileges.remove(session.id);
      } on RemoteCommandException catch (error) {
        if (cached != _ServicePrivilege.sudoPassword) {
          if (!_isServicePermissionError(error.message)) rethrow;
          privileges.remove(session.id);
        } else {
          privileges.remove(session.id);
          sudoPasswords.remove(session.id);
          throw onPasswordRequired('sudo 密码验证失败，请重新输入。\n${error.message}');
        }
      }
    }
    if (!triedDirect) {
      try {
        final result = await runMode(_ServicePrivilege.direct);
        if (!hasPermissionIssue(result)) {
          privileges[session.id] = _ServicePrivilege.direct;
          return result;
        }
      } on RemoteCommandException catch (error) {
        if (!_isServicePermissionError(error.message)) rethrow;
      }
    }
    try {
      final result = await runMode(_ServicePrivilege.sudoNoPassword);
      if (!hasPermissionIssue(result)) {
        privileges[session.id] = _ServicePrivilege.sudoNoPassword;
        return result;
      }
    } on RemoteCommandException catch (error) {
      if (sudoPasswords[session.id] == null) {
        throw onPasswordRequired('$promptMessage\n${error.message}');
      }
    }
    if (sudoPasswords[session.id] == null) {
      throw onPasswordRequired(promptMessage);
    }
    final result = await runMode(_ServicePrivilege.sudoPassword);
    privileges[session.id] = _ServicePrivilege.sudoPassword;
    return result;
  }
}

bool isTmuxCommandMissing(String message, {int? exitCode}) {
  if (exitCode == 127) return true;
  final value = message.toLowerCase();
  if (!value.contains('tmux')) return false;
  return value.contains('command not found') ||
      value.contains('not found') ||
      value.contains('not recognized') ||
      value.contains('no such file or directory');
}

class _RemoteResult {
  const _RemoteResult({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
  });

  final String stdout;
  final String stderr;
  final int exitCode;
}

String shellQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

const _processListCommand =
    'LC_ALL=C ps -eo pid=,ppid=,user=,stat=,pcpu=,pmem=,rss=,vsz=,etime=,comm=,args= 2>/dev/null || LC_ALL=C ps ww 2>/dev/null || LC_ALL=C ps 2>/dev/null';

const _serviceListMarker = '__NETCATTY_SERVICE_METADATA__';
final _validServiceName = RegExp(r'^[a-zA-Z0-9_.:@+\-]{1,160}$');
final _validCaddyId = RegExp(r'^[a-z0-9][a-z0-9-]{0,63}$');
final _caddyBeginPattern = RegExp(
  r'^# netcatty-begin: ([a-z0-9][a-z0-9-]{0,63})$',
);
final _caddyEndPattern = RegExp(
  r'^# netcatty-end: ([a-z0-9][a-z0-9-]{0,63})$',
);
const _caddyAddressPrefix = '# netcatty-address: ';
const _caddyUpstreamsPrefix = '# netcatty-upstreams: ';

const _caddyStatusCommand =
    'if ! command -v caddy >/dev/null 2>&1; then printf "missing\\n"; exit 0; fi; '
    'version=\$(caddy version 2>/dev/null | head -n 1 || true); config=""; '
    'for candidate in "\${CADDYFILE:-}" /etc/caddy/Caddyfile /usr/local/etc/caddy/Caddyfile; do '
    '[ -n "\$candidate" ] && [ -f "\$candidate" ] && { config="\$candidate"; break; }; done; '
    '[ -n "\$config" ] || config=/etc/caddy/Caddyfile; '
    'printf "installed\\n%s\\n%s\\n" "\$version" "\$config"';
const _systemdServiceListCommand =
    "LC_ALL=C systemctl list-units --all --type=service --no-legend --no-pager --plain 2>/dev/null; printf '\\n$_serviceListMarker\\n'; LC_ALL=C systemctl list-unit-files --type=service --no-legend --no-pager 2>/dev/null";
const _openRcServiceListCommand =
    "LC_ALL=C rc-status -a 2>&1; printf '\\n$_serviceListMarker\\n'; LC_ALL=C rc-update show -v 2>&1";
