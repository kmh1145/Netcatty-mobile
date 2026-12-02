/// One process on the remote host, as shown by the process list.
class ServerProcess {
  const ServerProcess({
    required this.pid,
    required this.ppid,
    required this.user,
    required this.state,
    required this.cpuPercent,
    required this.memPercent,
    required this.rssBytes,
    required this.vszBytes,
    required this.elapsedSeconds,
    required this.command,
    required this.name,
    this.nice,
  });

  final int pid;
  final int ppid;

  /// Owner, empty when unknown (BusyBox without `ps -o user`).
  final String user;

  /// `ps` STAT, e.g. `Ssl`; only the first letter is the state.
  final String state;

  /// Share of one CPU core, like `top`: a busy multithreaded process can
  /// exceed 100.
  final double cpuPercent;
  final double memPercent;
  final int rssBytes;
  final int vszBytes;

  /// Time since the process started, null when unknown.
  final int? elapsedSeconds;

  /// Full command line (truncated by the sampler for very long ones).
  final String command;

  /// Short name for titles: the executable without path or arguments.
  final String name;

  /// Nice value, null for real-time processes or when unknown.
  final int? nice;

  /// Kernel threads have no command line (`ps` shows `[name]`) and no memory.
  bool get kernelThread =>
      pid == 2 || ppid == 2 || (command.startsWith('[') && rssBytes == 0);

  ProcessStatus get status => switch (state.isEmpty ? '' : state[0]) {
        'R' => ProcessStatus.running,
        'S' => ProcessStatus.sleeping,
        'D' => ProcessStatus.diskSleep,
        'T' || 't' => ProcessStatus.stopped,
        'Z' => ProcessStatus.zombie,
        'I' => ProcessStatus.idle,
        _ => ProcessStatus.other,
      };

  /// The executable name in a `ps` command line: `/usr/sbin/sshd -D` and
  /// `sshd: root@pts/0` are both `sshd`; kernel threads keep their name.
  static String nameFromCommand(String command) {
    final text = command.trim();
    if (text.isEmpty) return '?';
    if (text.startsWith('[') && text.endsWith(']') && text.length > 2) {
      return text.substring(1, text.length - 1);
    }
    var first = text.split(RegExp(r'\s+')).first;
    if (first.endsWith(':') && first.length > 1) {
      first = first.substring(0, first.length - 1);
    }
    final slash = first.lastIndexOf('/');
    if (slash >= 0 && slash < first.length - 1) {
      first = first.substring(slash + 1);
    }
    return first;
  }

  /// Parses `ps` etime, `[[dd-]hh:]mm:ss`.
  static int? parseElapsed(String value) {
    final match =
        RegExp(r'^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)$').firstMatch(value.trim());
    if (match == null) return null;
    int part(int index) => int.tryParse(match.group(index) ?? '') ?? 0;
    return part(1) * 86400 + part(2) * 3600 + part(3) * 60 + part(4);
  }
}

enum ProcessStatus {
  running,
  sleeping,
  diskSleep,
  stopped,
  zombie,
  idle,
  other
}

/// Signals offered for a process, as in the desktop process manager.
enum ProcessSignal {
  term('TERM'),
  kill('KILL'),
  stop('STOP'),
  cont('CONT');

  const ProcessSignal(this.name);
  final String name;
}

/// One sample of the remote process table.
class ProcessSnapshot {
  const ProcessSnapshot({
    required this.processes,
    required this.sampledAt,
    required this.liveCpu,
  });

  final List<ServerProcess> processes;
  final DateTime sampledAt;

  /// True when CPU figures are measured over the last interval; false when
  /// they are `ps` lifetime averages (systems without /proc).
  final bool liveCpu;

  List<ServerProcess> topByCpu([int count = 5]) {
    final sorted = [...processes]..sort((a, b) {
        final byCpu = b.cpuPercent.compareTo(a.cpuPercent);
        return byCpu != 0 ? byCpu : b.rssBytes.compareTo(a.rssBytes);
      });
    return sorted.take(count).toList(growable: false);
  }

  List<ServerProcess> topByMemory([int count = 5]) {
    final sorted = [...processes]..sort((a, b) {
        final byMemory = b.rssBytes.compareTo(a.rssBytes);
        return byMemory != 0 ? byMemory : b.cpuPercent.compareTo(a.cpuPercent);
      });
    return sorted.take(count).toList(growable: false);
  }
}
