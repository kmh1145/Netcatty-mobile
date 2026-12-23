import 'ai_agent_step.dart';

/// Classifies a shell command for the agent's approval modes.
///
/// It is deliberately conservative: anything it cannot prove read-only is a
/// change, and destructive patterns are dangerous wherever they appear (even
/// inside `sh -c '…'`). It is a safety net, not a sandbox.
CommandRisk classifyCommand(String command) {
  final text = command.trim();
  if (text.isEmpty) return CommandRisk.change;
  if (_dangerous.any((pattern) => pattern.hasMatch(text))) {
    return CommandRisk.dangerous;
  }
  final segments = _segments(text);
  if (segments.any(_dangerousSegment)) return CommandRisk.dangerous;
  if (_redirectsToFile(text)) return CommandRisk.change;
  if (segments.isEmpty) return CommandRisk.change;
  for (final words in segments) {
    if (!_readOnlySegment(words)) return CommandRisk.change;
  }
  return CommandRisk.readOnly;
}

final _dangerous = <RegExp>[
  // Deleting or overwriting data.
  RegExp(r'(^|[\s;&|(`])(sudo\s+(-\S+\s+)*)?(rm|shred|unlink)\s'),
  RegExp(r'\b(mkfs(\.\w+)?|mkswap|wipefs|cfdisk|sgdisk|gdisk|blkdiscard)\b'),
  // `fdisk -l` and `parted -l` only list partitions.
  RegExp(r'\b(s?fdisk|parted)\b(?!\s+(-l|--list)\b)'),
  RegExp(r'\bdd\b[^|;&]*\bof='),
  RegExp(r'>\s*/dev/(sd|hd|vd|xvd|nvme|mmcblk|md|dm-)'),
  RegExp(r'\btruncate\s'),
  RegExp(r'\bmv\s+\S.*\s/dev/null\b'),
  RegExp(r'>\s*/etc/(passwd|shadow|group|gshadow|sudoers|fstab|hosts)\b'),
  // Power, boot and the init system.
  RegExp(r'(?<![\w./-])(?<!last )(shutdown|reboot|halt|poweroff|kexec)\b'),
  RegExp(r'\b(tel)?init\s+[0156]\b'),
  RegExp(
      r'\bsystemctl\s+(\S+\s+)*(reboot|poweroff|halt|kexec|isolate|mask|default|emergency|rescue)\b'),
  // Accounts, access and the firewall.
  RegExp(
      r'(?<![\w./-])(userdel|deluser|groupdel|delgroup|passwd|chpasswd|chage|visudo)\b'),
  RegExp(r'\busermod\s+.*-[a-zA-Z]*[LeU]'),
  RegExp(r'\bcrontab\s+(-\S*\s+)*-r\b'),
  RegExp(
      r'\b(ip6?tables|ebtables)\s+.*(-F|--flush|-X|--delete-chain|-P\s+\S+\s+DROP)\b'),
  RegExp(r'\bnft\s+(flush|delete)\b'),
  RegExp(r'\bufw\s+(--force\s+)?(disable|reset)\b'),
  RegExp(r'\bfirewall-cmd\s+.*--panic-on\b'),
  RegExp(r'\bch(mod|own|grp)\s+(-\S*\s+)*(-[a-zA-Z]*R[a-zA-Z]*|--recursive)\b'),
  RegExp(
      r'\bch(mod|own)\s+(-\S+\s+)*\S+\s+/(\s|$|etc\b|usr\b|bin\b|boot\b|lib\b|var\b|root\b)'),
  // Killing processes broadly.
  RegExp(r'\b(killall|pkill|killall5)\b'),
  RegExp(r'\bkill\s+(-\S+\s+)*(-1|1)\b'),
  // Removing software, containers, volumes and data stores.
  RegExp(r'\b(apt|apt-get|aptitude)\s+(\S+\s+)*(remove|purge|autoremove)\b'),
  RegExp(
      r'\b(yum|dnf|zypper|apk|pacman)\s+(\S+\s+)*(remove|erase|autoremove|del|-R\S*)\b'),
  RegExp(
      r'\b(rpm\s+(-\S+\s+)*-e|dpkg\s+(-\S+\s+)*(-r|-P|--remove|--purge)|snap\s+remove)\b'),
  RegExp(
      r'\b(docker|podman)\s+(\S+\s+)*(system\s+prune|volume\s+(rm|prune)|image\s+prune|container\s+prune|rm\s+-\S*f|rmi\s+-\S*f)\b'),
  RegExp(r'\bdocker\s+compose\s+(\S+\s+)*down\s+(\S+\s+)*(-v|--volumes)\b'),
  RegExp(r'\bkubectl\s+(\S+\s+)*(delete|drain|cordon|replace\s+--force)\b'),
  RegExp(r'\b(zfs|zpool)\s+(destroy|labelclear)\b'),
  RegExp(r'\b(lvremove|vgremove|pvremove)\b'),
  RegExp(r'\bmdadm\s+.*--zero'),
  RegExp(r'\b(DROP|TRUNCATE)\s+(TABLE|DATABASE|SCHEMA)\b',
      caseSensitive: false),
  RegExp(r'\bFLUSHALL\b|\bFLUSHDB\b', caseSensitive: false),
  // Rewriting history and running downloaded scripts.
  RegExp(
      r'\bgit\s+(\S+\s+)*(reset\s+--hard|clean\s+-\S*f|push\s+(\S+\s+)*(-f|--force))'),
  RegExp(r'\b(curl|wget)\b[^|;&]*\|\s*(sudo\s+)?(ba|z|k|da|fi)?sh\b'),
  RegExp(r':\(\)\s*\{'),
];

/// Output redirection into a file (`>/dev/null`, `2>&1` and friends excluded).
bool _redirectsToFile(String text) {
  final unquoted = _stripQuotes(text)
      .replaceAll(RegExp(r'\d*>&\s*\d+'), ' ')
      .replaceAll(RegExp(r'&>>?\s*/dev/null'), ' ')
      .replaceAll(RegExp(r'\d*>>?\s*/dev/(null|stdout|stderr)'), ' ');
  return unquoted.contains('>');
}

String _stripQuotes(String text) => text
    .replaceAll(RegExp(r"'[^']*'"), "''")
    .replaceAll(RegExp(r'"(?:[^"\\]|\\.)*"'), '""');

/// Splits on unquoted `; && || | & newline`, and treats `$( … )` and
/// backticks as their own commands. Each segment is a list of words.
List<List<String>> _segments(String text) {
  final segments = <List<String>>[];
  var words = <String>[];
  final word = StringBuffer();
  var hasWord = false;
  String? quote;

  void endWord() {
    if (hasWord) words.add(word.toString());
    word.clear();
    hasWord = false;
  }

  void endSegment() {
    endWord();
    if (words.isNotEmpty) segments.add(words);
    words = <String>[];
  }

  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quote == "'") {
      if (c == "'") {
        quote = null;
      } else {
        word.write(c);
      }
      continue;
    }
    if (quote == '"') {
      if (c == r'\' && i + 1 < text.length) {
        word.write(text[++i]);
      } else if (c == '"') {
        quote = null;
      } else if (c == r'$' && i + 1 < text.length && text[i + 1] == '(') {
        // Command substitution inside double quotes still runs.
        endSegment();
        i++;
      } else if (c == '`') {
        endSegment();
      } else {
        word.write(c);
      }
      continue;
    }
    switch (c) {
      case "'" || '"':
        quote = c;
        hasWord = true;
      case r'\':
        if (i + 1 < text.length) word.write(text[++i]);
        hasWord = true;
      case ' ' || '\t':
        endWord();
      // `2>&1` and `&>file` are redirections, not command separators.
      case '&'
          when i > 0 && text[i - 1] == '>' ||
              i + 1 < text.length && text[i + 1] == '>':
        word.write(c);
        hasWord = true;
      case ';' || '\n' || '|' || '&' || '`' || '(' || ')' || '{' || '}':
        endSegment();
      case r'$' when i + 1 < text.length && text[i + 1] == '(':
        endSegment();
        i++;
      default:
        word.write(c);
        hasWord = true;
    }
  }
  endSegment();
  return segments;
}

final _assignment = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*=');

bool _envUsesSplitString(List<String> args) {
  for (final arg in args) {
    if (arg == '--') break;
    if (!arg.startsWith('-')) break;
    if (arg == '-S' ||
        arg.startsWith('--split-string') ||
        (!arg.startsWith('--') && RegExp(r'^-[a-zA-Z]*S').hasMatch(arg))) {
      return true;
    }
    if (arg == '-u' || arg == '-C') continue;
  }
  return false;
}

String? _extractEnvSplitString(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--') break;
    if (!arg.startsWith('-')) break;
    if (arg == '-S') {
      return i + 1 < args.length ? args[i + 1] : null;
    }
    if (arg.startsWith('--split-string=')) {
      return arg.substring('--split-string='.length);
    }
    if (arg == '--split-string') {
      return i + 1 < args.length ? args[i + 1] : null;
    }
    if (!arg.startsWith('--') && RegExp(r'^-[a-zA-Z]*S').hasMatch(arg)) {
      final idx = arg.indexOf('S');
      if (idx + 1 < arg.length) return arg.substring(idx + 1);
      return i + 1 < args.length ? args[i + 1] : null;
    }
    if (arg == '-u' || arg == '-C') i++;
  }
  return null;
}

bool _dangerousSegment(List<String> input) {
  var words = input.where((word) => word.isNotEmpty).toList();
  while (words.isNotEmpty) {
    final first = words.first;
    final base = first.split('/').last;
    if (_assignment.hasMatch(first)) {
      words = words.sublist(1);
    } else if (base == 'sudo' || base == 'doas') {
      words = _skipOptions(words.sublist(1),
          withValue: const {'-u', '-g', '-h', '-p', '-C', '-D', '-U'});
    } else if (base == 'env') {
      final rest = words.sublist(1);
      final splitCmd = _extractEnvSplitString(rest);
      if (splitCmd != null && splitCmd.trim().isNotEmpty) {
        final splitSegments = _segments(splitCmd);
        if (_dangerous.any((p) => p.hasMatch(splitCmd)) ||
            splitSegments.any(_dangerousSegment)) {
          return true;
        }
      }
      words = _skipOptions(rest, withValue: const {'-u', '-C', '-S'});
    } else if (base == 'timeout') {
      words = _skipOptions(words.sublist(1),
          withValue: const {'-s', '-k', '--signal', '--kill-after'});
      if (words.isNotEmpty) words = words.sublist(1);
    } else if (base == 'nice' || base == 'ionice' || base == 'stdbuf') {
      words = _skipOptions(words.sublist(1),
          withValue: const {'-n', '-c', '-p', '-o', '-e', '-i'});
    } else if (base == 'time' ||
        base == 'nohup' ||
        base == 'busybox' ||
        base == 'command' && words.length > 1 && !words[1].startsWith('-')) {
      words = words.sublist(1);
    } else {
      break;
    }
  }
  if (words.isEmpty) return false;
  final name = words.first.split('/').last;
  final args = words.sublist(1);

  if (name == 'xargs') {
    return _dangerousSegment(_skipOptions(args,
        withValue: const {'-n', '-I', '-P', '-d', '-L', '-s', '-a', '-E'}));
  }
  if (name == 'rm' || name == 'shred' || name == 'unlink') return true;
  if (name == 'find' && args.contains('-delete')) return true;
  if (name == 'docker-compose') {
    return _composeDownWithVolumes(args);
  }
  if (name == 'docker' || name == 'podman') {
    final pos = args.where((a) => !a.startsWith('-')).toList();
    if (pos.isEmpty) return false;
    final sub = pos.first;
    final sub2 = pos.length > 1 ? pos[1] : null;
    if (sub == 'compose') return _composeDownWithVolumes(args.sublist(1));
    if (sub == 'system' && sub2 == 'prune') return true;
    if (sub == 'volume' && (sub2 == 'rm' || sub2 == 'prune')) return true;
    if (sub == 'image' && sub2 == 'prune') return true;
    if (sub == 'container' && sub2 == 'prune') return true;
    if (sub == 'rm' || sub == 'rmi') {
      final hasForce = args.any((a) =>
          a == '-f' ||
          a == '--force' ||
          (!a.startsWith('--') && RegExp(r'^-[a-zA-Z]*f').hasMatch(a)));
      if (hasForce) return true;
    }
  }
  return false;
}

bool _composeDownWithVolumes(List<String> args) {
  final downIndex = args.indexOf('down');
  if (downIndex < 0) return false;
  final downArgs = args.sublist(downIndex + 1);
  return downArgs.any((a) =>
      a == '-v' ||
      a == '--volumes' ||
      (!a.startsWith('--') && RegExp(r'^-[a-zA-Z]*v').hasMatch(a)));
}

bool _sedWritesOrExecutes(List<String> args) {
  final scripts = <String>[];
  var hasExplicitScript = false;
  var endOfOptions = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (!endOfOptions && arg == '--') {
      endOfOptions = true;
      continue;
    }
    if (!endOfOptions && arg.startsWith('-')) {
      if (arg == '-e' || arg == '--expression') {
        hasExplicitScript = true;
        if (i + 1 < args.length) scripts.add(args[++i]);
        continue;
      }
      if (arg.startsWith('--expression=')) {
        hasExplicitScript = true;
        scripts.add(arg.substring('--expression='.length));
        continue;
      }
      if (!arg.startsWith('--') && RegExp(r'^-[a-zA-Z]*e').hasMatch(arg)) {
        hasExplicitScript = true;
        final idx = arg.indexOf('e');
        if (idx + 1 < arg.length) {
          scripts.add(arg.substring(idx + 1));
        } else if (i + 1 < args.length) {
          scripts.add(args[++i]);
        }
        continue;
      }
      if (arg == '-f' || arg == '--file') {
        hasExplicitScript = true;
        if (i + 1 < args.length) i++;
        continue;
      }
      continue;
    }
    if (!hasExplicitScript) {
      scripts.add(arg);
      hasExplicitScript = true;
    }
  }
  final standaloneWE = RegExp(r'(^|;)\s*(\d+|\$)?\s*[we](\s|$)');
  for (final script in scripts) {
    if (standaloneWE.hasMatch(script)) return true;
    if (_sedSubstitutionHasFlag(script, const {'w', 'e'})) return true;
  }
  return false;
}

bool _sedSubstitutionHasFlag(String script, Set<String> forbidden) {
  var i = 0;
  while (i < script.length) {
    final ch = script[i];
    if (ch == ' ' || ch == '\t' || ch == ';') {
      i++;
      continue;
    }
    if (ch == 's' && i + 1 < script.length) {
      final prevIsStart = i == 0 ||
          '; \t\n{}'.contains(script[i - 1]) ||
          _isSedAddrChar(script[i - 1]);
      if (prevIsStart) {
        final delim = script[i + 1];
        if (delim == ' ' || delim == '\t' || delim == '\n') {
          i++;
          continue;
        }
        var delimCount = 0;
        var j = i + 2;
        while (j < script.length && delimCount < 2) {
          if (script[j] == r'\') {
            j += 2;
            continue;
          }
          if (script[j] == delim) delimCount++;
          j++;
        }
        if (delimCount == 2) {
          while (j < script.length && !';\n}'.contains(script[j])) {
            final f = script[j];
            if (f == ' ' || f == '\t') {
              // e.g. `w /tmp/out` stops after `w`
              break;
            }
            if (forbidden.contains(f)) return true;
            j++;
          }
          i = j;
          continue;
        }
      }
    }
    i++;
  }
  return false;
}

bool _isSedAddrChar(String c) =>
    c == r'$' || (c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57);

bool _readOnlySegment(List<String> input) {
  var words = input.where((word) => word.isNotEmpty).toList();
  // Leading variable assignments and harmless wrappers.
  while (words.isNotEmpty) {
    final first = words.first;
    if (_assignment.hasMatch(first)) {
      words = words.sublist(1);
    } else if (first == 'sudo' || first == 'doas') {
      words = _skipOptions(words.sublist(1),
          withValue: const {'-u', '-g', '-h', '-p', '-C', '-D', '-U'});
    } else if (first == 'env') {
      final rest = words.sublist(1);
      if (_envUsesSplitString(rest)) return false;
      words = _skipOptions(rest, withValue: const {'-u', '-C'});
    } else if (first == 'timeout') {
      words = _skipOptions(words.sublist(1),
          withValue: const {'-s', '-k', '--signal', '--kill-after'});
      if (words.isNotEmpty) words = words.sublist(1); // the duration
    } else if (first == 'nice' || first == 'ionice' || first == 'stdbuf') {
      words = _skipOptions(words.sublist(1),
          withValue: const {'-n', '-c', '-p', '-o', '-e', '-i'});
    } else if (first == 'time' ||
        first == 'command' && words.length > 1 && !words[1].startsWith('-')) {
      words = words.sublist(1);
    } else {
      break;
    }
  }
  if (words.isEmpty) return true;
  final name = words.first.split('/').last;
  final args = words.sublist(1);
  bool has(Pattern pattern) => args.any((arg) => arg.contains(pattern));
  bool hasAny(Iterable<String> flags) => args.any(flags.contains);
  final sub = args.where((arg) => !arg.startsWith('-')).firstOrNull;

  if (_alwaysReadOnly.contains(name)) return true;
  return switch (name) {
    'sed' => !args.any((arg) =>
            arg == '-i' ||
            arg.startsWith('-i') ||
            arg.startsWith('--in-place') ||
            (!arg.startsWith('--') && RegExp(r'^-[a-zA-Z]*i').hasMatch(arg))) &&
        !_sedWritesOrExecutes(args),
    'yq' => !args.any((arg) =>
        arg == '-i' ||
        arg == '--inplace' ||
        arg.startsWith('--inplace=') ||
        (!arg.startsWith('--') && RegExp(r'^-[a-zA-Z]*i').hasMatch(arg))),
    'awk' || 'gawk' || 'mawk' || 'nawk' => !has('system(') &&
        !has(RegExp(r'print[f]?\s*[^;]*>')) &&
        !hasAny(['-i', '--inplace']),
    'find' => !hasAny([
        '-delete',
        '-exec',
        '-execdir',
        '-ok',
        '-okdir',
        '-fprint',
        '-fprintf',
        '-fls'
      ]),
    'xargs' => _readOnlySegment(_skipOptions(args,
        withValue: const {'-n', '-I', '-P', '-d', '-L', '-s', '-a', '-E'})),
    'sort' => !hasAny(['-o']) && !has('--output'),
    'date' => !hasAny(['-s', '--set']),
    'hostname' => args.every((arg) => arg.startsWith('-')),
    'dmesg' => !hasAny([
        '-c',
        '-C',
        '--clear',
        '-D',
        '-E',
        '--console-off',
        '--console-on',
        '-n'
      ]),
    'journalctl' => !has('--vacuum') &&
        !hasAny([
          '--rotate',
          '--flush',
          '--sync',
          '--relinquish-var',
          '--smart-relinquish-var',
          '--setup-keys'
        ]),
    'systemctl' => sub == null || _systemctlRead.contains(sub),
    'service' =>
      args.length >= 2 && args[1] == 'status' || args.contains('--status-all'),
    'timedatectl' ||
    'hostnamectl' ||
    'localectl' ||
    'loginctl' ||
    'networkctl' ||
    'resolvectl' ||
    'busctl' ||
    'coredumpctl' =>
      sub == null ||
          sub == 'status' ||
          sub == 'show' ||
          sub.startsWith('list') ||
          sub == 'query' ||
          sub == 'statistics' ||
          sub == 'dns' ||
          sub == 'domain' ||
          sub == 'info',
    'ip' => !hasAny([
          'add',
          'del',
          'delete',
          'change',
          'replace',
          'set',
          'flush',
          'append',
          'prepend',
          'save',
          'restore',
          'exec',
          'netns'
        ]) ||
        args.length >= 2 && args[0] == 'netns' && args[1] == 'list',
    'ifconfig' => args.length <= 1 || args.length == 2 && args[0] == '-a',
    'route' => !hasAny(['add', 'del', 'delete', 'flush']),
    'arp' => !hasAny(['-d', '-s', '-f']),
    'mount' => args.every((arg) => arg.startsWith('-')) &&
        !hasAny(['-a', '--all', '-o', '--bind', '--move', '-B', '-M']),
    'swapon' => args.isEmpty || hasAny(['--show', '-s', '--summary']),
    'sysctl' =>
      !hasAny(['-w', '--write', '-p', '--load', '--system']) && !has('='),
    'crontab' =>
      args.contains('-l') && !args.contains('-r') && !args.contains('-e'),
    'iptables' ||
    'ip6tables' ||
    'iptables-save' ||
    'ip6tables-save' =>
      name.endsWith('save') ||
          args.any((arg) =>
                  arg == '-L' ||
                  arg == '-S' ||
                  arg == '--list' ||
                  arg == '--list-rules' ||
                  RegExp(r'^-[a-zA-Z]*[LS][a-zA-Z]*$').hasMatch(arg)) &&
              !args.any((arg) =>
                  RegExp(r'^-[ADIRFPXNZE]$').hasMatch(arg) ||
                  [
                    '--append',
                    '--delete',
                    '--insert',
                    '--replace',
                    '--flush',
                    '--policy',
                    '--zero'
                  ].contains(arg)),
    'nft' => sub == 'list',
    'ufw' => sub == 'status' || sub == 'show' || sub == 'version',
    'firewall-cmd' => args.isNotEmpty &&
        args.every((arg) =>
            arg.startsWith('--list') ||
            arg.startsWith('--get') ||
            arg.startsWith('--query') ||
            arg == '--state' ||
            arg.startsWith('--zone') ||
            arg == '--permanent'),
    'docker' || 'podman' || 'nerdctl' => _containerRead(args),
    'crictl' => const {
        'ps',
        'images',
        'pods',
        'logs',
        'inspect',
        'inspecti',
        'inspectp',
        'info',
        'version',
        'stats'
      }.contains(sub),
    'kubectl' ||
    'k3s' =>
      _kubectlRead(name == 'k3s' && sub == 'kubectl' ? args.sublist(1) : args),
    'git' => const {
          'status',
          'log',
          'diff',
          'show',
          'rev-parse',
          'describe',
          'blame',
          'ls-files',
          'ls-remote',
          'shortlog',
          'reflog',
          'grep',
          'cat-file',
          'whatchanged',
          'version',
          '--version'
        }.contains(sub) ||
        sub == 'remote' &&
            (args.length == 1 ||
                args.contains('-v') ||
                args.contains('show')) ||
        sub == 'branch' &&
            !hasAny([
              '-d',
              '-D',
              '-m',
              '-M',
              '-c',
              '-C',
              '--delete',
              '--move',
              '--copy',
              '-u',
              '--set-upstream-to'
            ]) &&
            args.where((a) => !a.startsWith('-')).length == 1 ||
        sub == 'tag' && (args.length == 1 || hasAny(['-l', '--list'])) ||
        sub == 'config' &&
            hasAny(['--get', '--get-all', '--list', '-l', '--get-regexp']),
    'apt' || 'apt-cache' => const {
        'list',
        'show',
        'search',
        'policy',
        'depends',
        'rdepends',
        'showpkg',
        'stats',
        'madison',
        'changelog'
      }.contains(sub),
    'dpkg' => args.isNotEmpty &&
        args.every((arg) =>
            !arg.startsWith('-') ||
            const {
              '-l',
              '-L',
              '-s',
              '-S',
              '-p',
              '--list',
              '--listfiles',
              '--status',
              '--search',
              '--print-avail',
              '--print-architecture',
              '--get-selections',
              '--audit',
              '-C',
              '--version'
            }.contains(arg)),
    'dpkg-query' => true,
    'rpm' => args.isNotEmpty && args.first.startsWith('-q') ||
        args.contains('--query') ||
        hasAny(['--version', '-V', '--verify']),
    'yum' || 'dnf' => const {
          'list',
          'info',
          'search',
          'repolist',
          'check-update',
          'provides',
          'whatprovides',
          'deplist',
          'repoquery',
          'history'
        }.contains(sub) &&
        !hasAny(['undo', 'redo', 'rollback']),
    'zypper' => const {
        'search',
        'se',
        'info',
        'if',
        'list-updates',
        'lu',
        'repos',
        'lr',
        'packages',
        'pa'
      }.contains(sub),
    'apk' => const {'info', 'search', 'list', 'policy', 'stats', 'version'}
        .contains(sub),
    'pacman' => args.isNotEmpty && RegExp(r'^-Q').hasMatch(args.first),
    'snap' || 'flatpak' => const {
        'list',
        'info',
        'version',
        'services',
        'connections',
        'search'
      }.contains(sub),
    'pip' || 'pip3' => const {
          'list',
          'show',
          'freeze',
          'check',
          '--version',
          '-V'
        }.contains(sub) ||
        hasAny(['--version', '-V']),
    'npm' || 'pnpm' || 'yarn' => const {
          'ls',
          'list',
          'view',
          'info',
          'outdated',
          'why',
          'root',
          '--version',
          '-v'
        }.contains(sub) ||
        hasAny(['--version', '-v']),
    'node' ||
    'python' ||
    'python3' ||
    'php' ||
    'ruby' ||
    'perl' ||
    'go' ||
    'java' ||
    'rustc' ||
    'cargo' ||
    'dotnet' ||
    'gcc' ||
    'make' ||
    'cmake' =>
      args.length == 1 &&
          const {'-v', '-V', '--version', '-version', 'version'}
              .contains(args.first),
    'nginx' => args.isNotEmpty &&
        args.every((arg) => const {'-t', '-T', '-v', '-V', '-q'}.contains(arg)),
    'apachectl' || 'apache2ctl' || 'httpd' => args.isNotEmpty &&
        args.every((arg) => const {
              '-t',
              '-S',
              '-v',
              '-V',
              '-M',
              '-l',
              'configtest',
              '-D',
              'DUMP_VHOSTS',
              'DUMP_MODULES'
            }.contains(arg)),
    'sshd' => args.isNotEmpty &&
        args.every((arg) => const {'-t', '-T', '-V'}.contains(arg)),
    'openssl' => const {
          's_client',
          'x509',
          'version',
          'ciphers',
          'verify',
          'crl',
          'asn1parse',
          'list'
        }.contains(sub) &&
        !args.any((arg) =>
            arg == '-out' ||
            arg == '-keyout' ||
            arg.startsWith('-out=') ||
            arg.startsWith('-keyout=')),
    'curl' => !hasAny([
          '-o',
          '--output',
          '-O',
          '--remote-name',
          '--remote-name-all',
          '-d',
          '--data',
          '--data-binary',
          '--data-raw',
          '--data-urlencode',
          '-F',
          '--form',
          '-T',
          '--upload-file',
          '-K',
          '--config',
          '-c',
          '--cookie-jar',
          '-D',
          '--dump-header'
        ]) &&
        !args.any((arg) =>
            arg.startsWith('--data') ||
            arg.startsWith('--output=') ||
            arg.startsWith('--upload-file=') ||
            arg.startsWith('--config=') ||
            arg.startsWith('--cookie-jar=') ||
            arg.startsWith('--dump-header=') ||
            arg.startsWith('--form=') ||
            arg.startsWith('--form-string=') ||
            RegExp(r'^-[a-zA-Z]*[oOdFTcDK]').hasMatch(arg) &&
                !arg.startsWith('--')) &&
        !_curlMethodWrites(args),
    // Only prints to stdout or checks the URL; anything else writes a file.
    'wget' => hasAny(['--spider']) ||
        args.any((arg) =>
            RegExp(r'^-q?O-$').hasMatch(arg) || arg == '--output-document=-') ||
        _valueAfter(args, const {'-O', '-qO', '--output-document'}) == '-',
    'smartctl' => args.every((arg) =>
        !arg.startsWith('-') ||
        const {
          '-a',
          '-A',
          '-H',
          '-i',
          '-x',
          '-c',
          '-l',
          '--all',
          '--health',
          '--info',
          '--xall',
          '--scan',
          '-d',
          '--json',
          '-j'
        }.contains(arg) ||
        arg.startsWith('--log') ||
        arg.startsWith('-d')),
    'nvidia-smi' => !args.any((arg) => RegExp(
            r'^(-r|--gpu-reset|-pm|--persistence-mode|-pl|--power-limit|-ac|--applications-clocks|-rac|-e|--ecc-config|-c|--compute-mode|-mig|-lgc|-rgc|-lmc|-rmc)')
        .hasMatch(arg)),
    'virsh' => const {
        'list',
        'dominfo',
        'domstate',
        'domifaddr',
        'net-list',
        'pool-list',
        'vol-list',
        'nodeinfo',
        'version',
        'capabilities',
        'dumpxml'
      }.contains(sub),
    'zfs' ||
    'zpool' =>
      const {'list', 'status', 'get', 'iostat', 'history'}.contains(sub),
    'lvs' ||
    'vgs' ||
    'pvs' ||
    'lvdisplay' ||
    'vgdisplay' ||
    'pvdisplay' =>
      true,
    'mdadm' => hasAny(['--detail', '-D', '--examine', '-E', '--query', '-Q']),
    'fail2ban-client' =>
      sub == 'status' || sub == 'get' || sub == 'version' || sub == 'ping',
    'certbot' => sub == 'certificates' || hasAny(['--version']),
    'top' => true,
    'fdisk' ||
    'sfdisk' ||
    'parted' =>
      args.isNotEmpty && (args.first == '-l' || args.first == '--list'),
    _ => false,
  };
}

String? _valueAfter(List<String> args, Set<String> flags) {
  for (var i = 0; i + 1 < args.length; i++) {
    if (flags.contains(args[i])) return args[i + 1];
  }
  return null;
}

bool _curlMethodWrites(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    String? method;
    if ((arg == '-X' || arg == '--request') && i + 1 < args.length) {
      method = args[i + 1];
    } else if (arg.startsWith('-X') && arg.length > 2) {
      method = arg.substring(2);
    } else if (arg.startsWith('--request=')) {
      method = arg.substring(10);
    }
    if (method != null &&
        !const {'GET', 'HEAD', 'OPTIONS'}.contains(method.toUpperCase())) {
      return true;
    }
  }
  return false;
}

bool _containerRead(List<String> args) {
  final words = args.where((arg) => !arg.startsWith('-')).toList();
  if (words.isEmpty) {
    return args.every((arg) => arg == '--version' || arg == '-v');
  }
  final sub = words.first;
  if (const {
    'ps',
    'images',
    'logs',
    'inspect',
    'info',
    'version',
    'top',
    'port',
    'history',
    'diff',
    'search',
    'events'
  }.contains(sub)) {
    return true;
  }
  if (sub == 'stats') return true;
  final second = words.length > 1 ? words[1] : null;
  if (const {
    'container',
    'image',
    'network',
    'volume',
    'node',
    'service',
    'stack',
    'context',
    'buildx',
    'plugin',
    'secret',
    'config'
  }.contains(sub)) {
    return const {
      'ls',
      'list',
      'inspect',
      'logs',
      'ps',
      'top',
      'port',
      'history',
      'stats',
      'diff'
    }.contains(second);
  }
  if (sub == 'compose') {
    final composeWords =
        words.skip(1).where((word) => !word.contains('.y')).toList();
    final action = composeWords.firstOrNull;
    return const {
      'ps',
      'logs',
      'config',
      'ls',
      'images',
      'top',
      'version',
      'port',
      'events'
    }.contains(action);
  }
  if (sub == 'system') {
    return second == 'df' || second == 'info' || second == 'events';
  }
  return false;
}

bool _kubectlRead(List<String> args) {
  final words = args.where((arg) => !arg.startsWith('-')).toList();
  final sub = words.firstOrNull;
  if (sub == null) return false;
  if (const {
    'get',
    'describe',
    'logs',
    'top',
    'version',
    'explain',
    'api-resources',
    'api-versions',
    'cluster-info',
    'events'
  }.contains(sub)) {
    return true;
  }
  if (sub == 'config') {
    return const {'view', 'get-contexts', 'current-context', 'get-clusters'}
        .contains(words.length > 1 ? words[1] : null);
  }
  if (sub == 'auth') return words.length > 1 && words[1] == 'can-i';
  if (sub == 'rollout') {
    return words.length > 1 && (words[1] == 'status' || words[1] == 'history');
  }
  return false;
}

List<String> _skipOptions(List<String> words,
    {required Set<String> withValue}) {
  var index = 0;
  while (index < words.length && words[index].startsWith('-')) {
    if (words[index] == '--') {
      index++;
      break;
    }
    index += withValue.contains(words[index]) ? 2 : 1;
  }
  return index >= words.length ? const [] : words.sublist(index);
}

const _systemctlRead = {
  'status',
  'show',
  'cat',
  'list-units',
  'list-unit-files',
  'list-timers',
  'list-sockets',
  'list-dependencies',
  'list-jobs',
  'list-machines',
  'is-active',
  'is-enabled',
  'is-failed',
  'is-system-running',
  'get-default',
  'show-environment',
  'help',
};

const _alwaysReadOnly = {
  'ls',
  'dir',
  'vdir',
  'cat',
  'tac',
  'head',
  'tail',
  'more',
  'less',
  'grep',
  'egrep',
  'fgrep',
  'zgrep',
  'zegrep',
  'rg',
  'ag',
  'wc',
  'uniq',
  'cut',
  'tr',
  'column',
  'nl',
  'fold',
  'fmt',
  'paste',
  'join',
  'comm',
  'diff',
  'cmp',
  'stat',
  'file',
  'du',
  'df',
  'free',
  'uptime',
  'uname',
  'whoami',
  'id',
  'groups',
  'w',
  'who',
  'users',
  'last',
  'lastb',
  'lastlog',
  'cal',
  'printenv',
  'echo',
  'printf',
  'pwd',
  'which',
  'whereis',
  'type',
  'command',
  'ps',
  'pgrep',
  'pstree',
  'pidof',
  'vmstat',
  'iostat',
  'mpstat',
  'sar',
  'pidstat',
  'lscpu',
  'lsblk',
  'lsmem',
  'lspci',
  'lsusb',
  'lsmod',
  'lsof',
  'lshw',
  'lsipc',
  'lslocks',
  'lslogins',
  'lsns',
  'dmidecode',
  'blkid',
  'findmnt',
  'ss',
  'netstat',
  'ping',
  'ping6',
  'traceroute',
  'traceroute6',
  'tracepath',
  'mtr',
  'dig',
  'nslookup',
  'host',
  'whois',
  'getent',
  'nproc',
  'arch',
  'getconf',
  'locale',
  'ulimit',
  'test',
  '[',
  'true',
  'false',
  'sleep',
  'seq',
  'basename',
  'dirname',
  'realpath',
  'readlink',
  'md5sum',
  'sha1sum',
  'sha224sum',
  'sha256sum',
  'sha384sum',
  'sha512sum',
  'b2sum',
  'cksum',
  'base64',
  'xxd',
  'hexdump',
  'od',
  'strings',
  'ldd',
  'tree',
  'jq',
  'zcat',
  'bzcat',
  'xzcat',
  'zstdcat',
  'zless',
  'zmore',
  'cd',
  'pwdx',
  'tty',
  'nm',
  'objdump',
  'readelf',
  'sensors',
  'getenforce',
  'sestatus',
  'aa-status',
  'apparmor_status',
  'iotop',
  'iftop',
  'nethogs',
  'ipcs',
  'lsattr',
  'getfacl',
  'namei',
  'numastat',
  'tload',
  'slabtop',
  'pmap',
  'expr',
  'bc',
};
