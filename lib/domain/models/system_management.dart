enum ProcessSortKey { cpu, memory, pid, command, user }

enum ServiceManager { systemd, openRc }

enum RemoteServiceState { running, stopped, failed, unknown }

enum RemoteServiceAction { start, stop, restart, enable, disable }

class RemoteService {
  const RemoteService({
    required this.name,
    required this.description,
    required this.state,
    required this.enabled,
    required this.manager,
  });

  final String name;
  final String description;
  final RemoteServiceState state;
  final bool enabled;
  final ServiceManager manager;

  bool get isRunning => state == RemoteServiceState.running;
}

class CaddyStatus {
  const CaddyStatus({
    required this.installed,
    this.version = '',
    this.configPath = '/etc/caddy/Caddyfile',
  });

  final bool installed;
  final String version;
  final String configPath;
}

class CaddySite {
  const CaddySite({
    required this.id,
    required this.address,
    required this.upstreams,
  });

  final String id;
  final String address;
  final List<String> upstreams;
}

class RemoteProcess {
  const RemoteProcess({
    required this.pid,
    required this.ppid,
    required this.user,
    required this.state,
    required this.cpuPercent,
    required this.memoryPercent,
    required this.rssKb,
    required this.vszKb,
    required this.elapsed,
    required this.command,
    this.processName = '',
  });

  final int pid;
  final int ppid;
  final String user;
  final String state;
  final double cpuPercent;
  final double memoryPercent;
  final int rssKb;
  final int vszKb;
  final String elapsed;
  final String command;
  final String processName;

  String get name {
    final explicitName = processName.trim();
    if (explicitName.isNotEmpty) return explicitName;
    final value = command.trim();
    if (value.isEmpty) return '-';
    if (value.startsWith('[')) {
      final closingBracket = value.indexOf(']');
      if (closingBracket >= 0) return value.substring(0, closingBracket + 1);
    }
    final executable = value.split(RegExp(r'\s+')).first.replaceAll(
          RegExp(r'''^["']|["']$'''),
          '',
        );
    final separator = executable.lastIndexOf(RegExp(r'[/\\]'));
    return separator < 0 ? executable : executable.substring(separator + 1);
  }

  bool get isRunning => state.toUpperCase().startsWith('R');
  bool get isStopped => state.toUpperCase().startsWith('T');
}

enum DockerContainerState { running, stopped, paused, unknown }

class DockerContainerInfo {
  const DockerContainerInfo({
    required this.id,
    required this.name,
    required this.image,
    required this.status,
    required this.state,
    required this.ports,
    required this.createdAt,
    this.labels = const {},
  });

  final String id;
  final String name;
  final String image;
  final String status;
  final DockerContainerState state;
  final String ports;
  final String createdAt;
  final Map<String, String> labels;

  String get shortId => id.length > 12 ? id.substring(0, 12) : id;
  String get composeProject => labels['com.docker.compose.project'] ?? '';
  String get composeService => labels['com.docker.compose.service'] ?? '';
}

class DockerImageInfo {
  const DockerImageInfo({
    required this.id,
    required this.repository,
    required this.tag,
    required this.digest,
    required this.size,
    required this.createdAt,
  });

  final String id;
  final String repository;
  final String tag;
  final String digest;
  final String size;
  final String createdAt;

  String get name =>
      tag.isEmpty || tag == '<none>' ? repository : '$repository:$tag';
  String get shortId {
    final value = id.startsWith('sha256:') ? id.substring(7) : id;
    return value.length > 12 ? value.substring(0, 12) : value;
  }
}

enum DockerComposeAction {
  start,
  stop,
  restart,
  pause,
  unpause,
  pull,
  update,
  recreate,
  rebuild,
  down,
}

class DockerComposeProject {
  const DockerComposeProject({
    required this.name,
    required this.status,
    required this.configFiles,
    this.workingDirectory = '',
    this.runningCount = 0,
    this.stoppedCount = 0,
    this.pausedCount = 0,
  });

  final String name;
  final String status;
  final List<String> configFiles;
  final String workingDirectory;
  final int runningCount;
  final int stoppedCount;
  final int pausedCount;

  int get containerCount => runningCount + stoppedCount + pausedCount;
  bool get isRunning => runningCount > 0;
  bool get isPaused => pausedCount > 0 && runningCount == 0;
}

class TmuxSessionInfo {
  const TmuxSessionInfo({
    required this.name,
    required this.windowCount,
    required this.attachedClients,
    required this.createdAt,
    required this.activityAt,
    required this.group,
  });

  final String name;
  final int windowCount;
  final int attachedClients;
  final DateTime? createdAt;
  final DateTime? activityAt;
  final String group;
}

class TmuxWindowInfo {
  const TmuxWindowInfo({
    required this.index,
    required this.name,
    required this.paneCount,
    required this.active,
    required this.layout,
  });

  final int index;
  final String name;
  final int paneCount;
  final bool active;
  final String layout;
}

class TmuxClientInfo {
  const TmuxClientInfo({
    required this.name,
    required this.tty,
    required this.session,
    required this.activityAt,
  });

  final String name;
  final String tty;
  final String session;
  final DateTime? activityAt;
}

class TmuxSessionDetails {
  const TmuxSessionDetails({
    required this.windows,
    required this.clients,
  });

  final List<TmuxWindowInfo> windows;
  final List<TmuxClientInfo> clients;
}

enum CronScope { user, system }

class CronJob {
  const CronJob({
    required this.id,
    required this.schedule,
    required this.command,
    required this.enabled,
    this.user,
    this.sourceFile = 'crontab',
    this.lineIndex = -1,
    this.rawLine = '',
  });

  final String id;
  final String schedule;
  final String command;
  final bool enabled;
  final String? user;
  final String sourceFile;
  final int lineIndex;
  final String rawLine;

  bool get isUserEditable => sourceFile == 'crontab';

  CronJob copyWith({
    String? id,
    String? schedule,
    String? command,
    bool? enabled,
    String? user,
    String? sourceFile,
    int? lineIndex,
    String? rawLine,
  }) =>
      CronJob(
        id: id ?? this.id,
        schedule: schedule ?? this.schedule,
        command: command ?? this.command,
        enabled: enabled ?? this.enabled,
        user: user ?? this.user,
        sourceFile: sourceFile ?? this.sourceFile,
        lineIndex: lineIndex ?? this.lineIndex,
        rawLine: rawLine ?? this.rawLine,
      );
}

const _cronMacros = <String>{
  '@reboot',
  '@yearly',
  '@annually',
  '@monthly',
  '@weekly',
  '@daily',
  '@midnight',
  '@hourly',
};

const _cronMonths = <String, int>{
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

const _cronWeekdays = <String, int>{
  'sun': 0,
  'mon': 1,
  'tue': 2,
  'wed': 3,
  'thu': 4,
  'fri': 5,
  'sat': 6,
};

/// Validates a 5-field cron schedule or `@macro`, returning `null` if valid or
/// an explanatory Chinese error message if invalid.
String? validateCronExpression(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '请输入 Cron 调度表达式';
  if (trimmed.contains(RegExp(r'[\x00-\x1f]'))) {
    return 'Cron 表达式不能包含换行或控制字符';
  }
  final lower = trimmed.toLowerCase();
  if (trimmed.startsWith('@')) {
    return _cronMacros.contains(lower) ? null : '不支持的 Cron 宏：$trimmed';
  }
  final fields = trimmed.split(RegExp(r'\s+'));
  if (fields.length != 5) {
    return '标准 Cron 表达式需包含 5 个字段（分 时 日 月 周）';
  }
  const limits = <(String, int, int, Map<String, int>?)>[
    ('分钟', 0, 59, null),
    ('小时', 0, 23, null),
    ('日期', 1, 31, null),
    ('月份', 1, 12, _cronMonths),
    ('星期', 0, 7, _cronWeekdays),
  ];
  for (var i = 0; i < 5; i++) {
    final (label, min, max, aliases) = limits[i];
    if (!_validateCronField(fields[i], min, max, aliases)) {
      return 'Cron $label字段无效：${fields[i]}';
    }
  }
  return null;
}

bool _validateCronField(
  String field,
  int min,
  int max,
  Map<String, int>? aliases,
) {
  if (field.isEmpty) return false;
  for (final item in field.split(',')) {
    if (item.isEmpty) return false;
    final slashParts = item.split('/');
    if (slashParts.length > 2) return false;
    if (slashParts.length == 2) {
      final step = int.tryParse(slashParts[1]);
      if (step == null || step <= 0) return false;
    }
    final range = slashParts[0];
    if (range == '*') continue;
    final dashParts = range.split('-');
    if (dashParts.length > 2) return false;
    if (dashParts.length == 1) {
      final v = _parseCronAtom(dashParts[0], min, max, aliases);
      if (v == null) return false;
    } else {
      final start = _parseCronAtom(dashParts[0], min, max, aliases);
      final end = _parseCronAtom(dashParts[1], min, max, aliases);
      if (start == null || end == null || start > end) return false;
    }
  }
  return true;
}

int? _parseCronAtom(
  String token,
  int min,
  int max,
  Map<String, int>? aliases,
) {
  final numVal = int.tryParse(token);
  if (numVal != null) {
    return (numVal >= min && numVal <= max) ? numVal : null;
  }
  if (aliases == null) return null;
  return aliases[token.toLowerCase()];
}

/// Returns a human-readable description of [schedule] in Chinese or English.
String describeCronSchedule(String schedule, {bool english = false}) {
  final trimmed = schedule.trim();
  final lower = trimmed.toLowerCase();
  if (trimmed.startsWith('@')) {
    if (english) {
      return switch (lower) {
        '@reboot' => 'At system reboot',
        '@yearly' || '@annually' => 'Yearly on Jan 1 at 00:00',
        '@monthly' => 'Monthly on day 1 at 00:00',
        '@weekly' => 'Weekly on Sunday at 00:00',
        '@daily' || '@midnight' => 'Every day at 00:00',
        '@hourly' => 'Every hour at :00',
        _ => trimmed,
      };
    }
    switch (lower) {
      case '@reboot':
        return '系统启动时执行';
      case '@yearly':
      case '@annually':
        return '每年 1 月 1 日 00:00';
      case '@monthly':
        return '每月 1 日 00:00';
      case '@weekly':
        return '每周日 00:00';
      case '@daily':
      case '@midnight':
        return '每天 00:00';
      case '@hourly':
        return '每小时整点';
      default:
        return trimmed;
    }
  }
  final parts = trimmed.split(RegExp(r'\s+'));
  if (parts.length != 5) return trimmed;
  final min = parts[0];
  final hour = parts[1];
  final dom = parts[2];
  final month = parts[3];
  final dow = parts[4];

  if (min == '*' && hour == '*' && dom == '*' && month == '*' && dow == '*') {
    if (english) return 'Every minute';
    return '每分钟';
  }
  if (min.startsWith('*/') &&
      hour == '*' &&
      dom == '*' &&
      month == '*' &&
      dow == '*') {
    final n = int.tryParse(min.substring(2));
    if (n != null && n > 0) {
      if (english) return 'Every $n minutes';
      return '每 $n 分钟';
    }
  }
  if (min == '0' &&
      hour.startsWith('*/') &&
      dom == '*' &&
      month == '*' &&
      dow == '*') {
    final n = int.tryParse(hour.substring(2));
    if (n != null && n > 0) {
      if (english) return 'Every $n hours';
      return '每 $n 小时';
    }
  }

  final minNum = int.tryParse(min);
  final hourNum = int.tryParse(hour);
  if (minNum != null &&
      hour == '*' &&
      dom == '*' &&
      month == '*' &&
      dow == '*') {
    final mm = minNum.toString().padLeft(2, '0');
    if (english) return 'Every hour at minute $mm';
    return '每小时第 $mm 分钟';
  }
  if (minNum != null && hourNum != null) {
    final time =
        '${hourNum.toString().padLeft(2, '0')}:${minNum.toString().padLeft(2, '0')}';
    if (dom == '*' && month == '*' && dow == '*') {
      if (english) return 'Every day at $time';
      return '每天 $time';
    }
    if (dom == '*' && month == '*') {
      final dayLabel = _formatDowLabel(dow, english: english);
      if (dayLabel != null) {
        if (english) return 'Every $dayLabel at $time';
        return '$dayLabel $time';
      }
    }
    if (month == '*' && dow == '*') {
      final domNum = int.tryParse(dom);
      if (domNum != null) {
        if (english) return 'Monthly on day $domNum at $time';
        return '每月 $domNum 日 $time';
      }
    }
  }
  if (english) return 'Custom schedule ($trimmed)';
  return '按计划执行 ($trimmed)';
}

String? _formatDowLabel(String dow, {required bool english}) {
  final idx = int.tryParse(dow) ?? _cronWeekdays[dow.toLowerCase()];
  if (idx == null || idx < 0 || idx > 7) return null;
  const zhDays = ['每周日', '每周一', '每周二', '每周三', '每周四', '每周五', '每周六', '每周日'];
  const enDays = [
    'Sunday',
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  return english ? enDays[idx] : zhDays[idx];
}

enum FirewallBackend { ufw, firewalld, none }

enum FirewallAction { allow, deny, reject }

enum FirewallRuleMode { port, service, source }

class FirewallRule {
  const FirewallRule({
    required this.id,
    required this.action,
    this.index,
    this.port,
    this.protocol = 'any',
    this.source,
    this.service,
    this.zone,
    this.direction = 'IN',
    this.raw = '',
  });

  final String id;
  final int? index;
  final String? port;
  final String protocol;
  final FirewallAction action;
  final String? source;
  final String? service;
  final String? zone;
  final String direction;
  final String raw;

  /// Whether this rule affects SSH port [sshPort] (or standard port 22 / `ssh`
  /// service), used for anti-lockout warnings.
  bool touchesSshPort(int sshPort) {
    final svc = service?.trim().toLowerCase();
    if (svc == 'ssh' || svc == 'openssh' || svc == 'sshd') {
      return true;
    }
    final portText = port?.trim();
    if (portText == null || portText.isEmpty) return false;
    final normalized = portText.split('/').first;
    final sshTargets = <int>{22, sshPort};
    for (final segment in normalized.split(',')) {
      final part = segment.trim();
      final exact = int.tryParse(part);
      if (exact != null && sshTargets.contains(exact)) return true;
      final rangeSep =
          part.contains(':') ? ':' : (part.contains('-') ? '-' : null);
      if (rangeSep != null) {
        final bounds = part.split(rangeSep);
        if (bounds.length == 2) {
          final start = int.tryParse(bounds[0].trim());
          final end = int.tryParse(bounds[1].trim());
          if (start != null && end != null) {
            for (final target in sshTargets) {
              if (target >= start && target <= end) return true;
            }
          }
        }
      }
    }
    return false;
  }
}

class FirewallStatus {
  const FirewallStatus({
    required this.backend,
    required this.installed,
    required this.active,
    this.defaultIncoming = '',
    this.defaultOutgoing = '',
    this.activeZone = '',
    this.zones = const [],
    this.rules = const [],
    this.sshPort = 22,
  });

  final FirewallBackend backend;
  final bool installed;
  final bool active;
  final String defaultIncoming;
  final String defaultOutgoing;
  final String activeZone;
  final List<String> zones;
  final List<FirewallRule> rules;
  final int sshPort;

  /// Returns true when enabling the firewall risks locking out the active SSH
  /// port because no explicit ALLOW rule exists for [sshPort].
  bool get hasSshLockoutRisk => !rules.any(
        (rule) =>
            rule.action == FirewallAction.allow && rule.touchesSshPort(sshPort),
      );
}

class SshLoginConfig {
  const SshLoginConfig({
    this.port = 22,
    this.passwordAuthentication = true,
    this.pubkeyAuthentication = true,
    this.permitRootLogin = 'prohibit-password',
    this.configPath = '/etc/ssh/sshd_config',
    this.dropInDirExists = false,
  });

  final int port;
  final bool passwordAuthentication;
  final bool pubkeyAuthentication;
  final String permitRootLogin;
  final String configPath;
  final bool dropInDirExists;

  SshLoginConfig copyWith({
    int? port,
    bool? passwordAuthentication,
    bool? pubkeyAuthentication,
    String? permitRootLogin,
    String? configPath,
    bool? dropInDirExists,
  }) =>
      SshLoginConfig(
        port: port ?? this.port,
        passwordAuthentication:
            passwordAuthentication ?? this.passwordAuthentication,
        pubkeyAuthentication: pubkeyAuthentication ?? this.pubkeyAuthentication,
        permitRootLogin: permitRootLogin ?? this.permitRootLogin,
        configPath: configPath ?? this.configPath,
        dropInDirExists: dropInDirExists ?? this.dropInDirExists,
      );
}

class Fail2banJailStatus {
  const Fail2banJailStatus({
    required this.name,
    this.currentlyFailed = 0,
    this.totalFailed = 0,
    this.currentlyBanned = 0,
    this.totalBanned = 0,
    this.bannedIps = const [],
    this.bantime = '',
    this.findtime = '',
    this.maxretry = '',
  });

  final String name;
  final int currentlyFailed;
  final int totalFailed;
  final int currentlyBanned;
  final int totalBanned;
  final List<String> bannedIps;
  final String bantime;
  final String findtime;
  final String maxretry;
}

class Fail2banStatus {
  const Fail2banStatus({
    required this.installed,
    required this.running,
    this.jails = const [],
    this.sshdJail,
    this.recentLogs = '',
  });

  final bool installed;
  final bool running;
  final List<String> jails;
  final Fail2banJailStatus? sshdJail;
  final String recentLogs;
}

class AuthorizedPublicKey {
  const AuthorizedPublicKey({
    required this.index,
    required this.keyType,
    required this.keyBody,
    required this.comment,
    required this.rawLine,
  });

  final int index;
  final String keyType;
  final String keyBody;
  final String comment;
  final String rawLine;

  String get shortPreview {
    if (keyBody.length <= 28) return keyBody;
    return '${keyBody.substring(0, 14)}…${keyBody.substring(keyBody.length - 10)}';
  }
}

class SshManagementSnapshot {
  const SshManagementSnapshot({
    required this.config,
    required this.fail2ban,
    required this.authorizedKeys,
    required this.currentUser,
    required this.activeSshPort,
  });

  final SshLoginConfig config;
  final Fail2banStatus fail2ban;
  final List<AuthorizedPublicKey> authorizedKeys;
  final String currentUser;
  final int activeSshPort;
}
