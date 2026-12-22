import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../../domain/models/server_process.dart';
import 'ssh_service.dart';

/// Live process table for one session. Samples only while something on
/// screen listens (the CPU/memory details or the process page), so closed
/// panels cost nothing.
class ProcessMonitor extends ChangeNotifier {
  ProcessMonitor(this.session, {ServerProcessService? service})
      : service = service ?? ServerProcessService();

  final ActiveTerminalSession session;
  final ServerProcessService service;
  ProcessSnapshot? snapshot;
  Object? error;
  bool polling = false;
  bool _stopped = false;
  bool _paused = false;
  Timer? _timer;

  static const interval = Duration(seconds: 3);

  void setPaused(bool paused) {
    if (_paused == paused || _stopped) return;
    _paused = paused;
    if (paused) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (hasListeners && !polling) {
      unawaited(refresh());
    }
  }

  @override
  void addListener(VoidCallback listener) {
    final wasWatched = hasListeners;
    super.addListener(listener);
    if (!wasWatched && !_stopped && !_paused) {
      _timer?.cancel();
      _timer = null;
      unawaited(refresh());
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> refresh() async {
    if (_stopped || _paused || polling) return;
    if (!session.connected) {
      stop();
      return;
    }
    polling = true;
    try {
      final value = await service.poll(session);
      if (_stopped) return;
      snapshot = value;
      error = null;
    } catch (e) {
      if (!_stopped) error = e;
    } finally {
      polling = false;
      if (!_stopped) {
        notifyListeners();
        _timer?.cancel();
        _timer = hasListeners && !_paused
            ? Timer(interval, () => unawaited(refresh()))
            : null;
      }
    }
  }

  /// Sends [signal] to [pid] and refreshes the table.
  Future<void> signal(int pid, ProcessSignal signal) async {
    await service.signal(session, pid, signal);
    unawaited(refresh());
  }

  Future<void> renice(int pid, int nice) async {
    await service.renice(session, pid, nice);
    unawaited(refresh());
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

class ServerProcessService {
  final _previousTicks = <int, int>{};
  int? _previousTotal;
  DateTime? _previousAt;

  /// After this long without a sample, CPU deltas would average over the
  /// gap; take a fresh one-second baseline instead.
  static const _baselineMaxAge = Duration(seconds: 15);

  Future<ProcessSnapshot> poll(ActiveTerminalSession session) async {
    final client = session.sshClient;
    if (client == null) throw UnsupportedError('进程列表仅支持 SSH 连接');
    final previous = _previousAt;
    final baseline = _previousTotal == null ||
        previous == null ||
        DateTime.now().difference(previous) > _baselineMaxAge;
    final raw = await _execute(client, processCommand(baseline: baseline));
    return parse(raw);
  }

  /// The sampling script. With [baseline] it records CPU ticks, waits one
  /// second and samples again, so the first figures are already current.
  static String processCommand({required bool baseline}) =>
      _processScript.replaceFirst(
        '__BASELINE__',
        baseline ? 'ticks 0; sleep 1' : ':',
      );

  ProcessSnapshot parse(String raw, {DateTime? sampledAt}) {
    final now = sampledAt ?? DateTime.now();
    var self = -1;
    var cores = 1;
    int? memoryKb;
    var pageKb = 4;
    int? total;
    int? baselineTotal;
    final ticks = <int, int>{};
    final baselineTicks = <int, int>{};
    final rows = <_Row>[];
    for (final line in const LineSplitter().convert(raw)) {
      if (line.startsWith('P ')) {
        final row = _Row.parsePs(line);
        if (row != null) rows.add(row);
      } else if (line.startsWith('F ')) {
        final row = _Row.parseProc(line);
        if (row != null) rows.add(row);
      } else if (line.startsWith('T ') || line.startsWith('T0 ')) {
        final parts = line.split(' ');
        if (parts.length < 3) continue;
        final pid = int.tryParse(parts[1]);
        final value = int.tryParse(parts[2]);
        if (pid == null || value == null) continue;
        (parts[0] == 'T' ? ticks : baselineTicks)[pid] = value;
      } else {
        final separator = line.indexOf('=');
        if (separator <= 0) continue;
        final key = line.substring(0, separator);
        final value = int.tryParse(line.substring(separator + 1).trim());
        if (value == null) continue;
        switch (key) {
          case 'SELF':
            self = value;
          case 'CORES':
            cores = value < 1 ? 1 : value;
          case 'MEMKB':
            memoryKb = value;
          case 'PAGEKB':
            pageKb = value < 1 ? 4 : value;
          case 'TOTAL':
            total = value;
          case 'TOTAL0':
            baselineTotal = value;
        }
      }
    }
    for (final row in rows) {
      if (row.fromProc) row.rssKb *= pageKb;
    }

    // CPU over the last interval, as a share of one core (like top).
    final previousTotal = baselineTotal ?? _previousTotal;
    // Copied: the stored ticks are replaced with this sample below.
    final previousTicks = baselineTotal != null
        ? baselineTicks
        : Map<int, int>.of(_previousTicks);
    var liveCpu = false;
    var perCore = 0.0;
    if (total != null &&
        previousTotal != null &&
        total > previousTotal &&
        ticks.isNotEmpty) {
      liveCpu = true;
      perCore = (total - previousTotal) / cores;
    }
    if (total != null && ticks.isNotEmpty) {
      _previousTotal = total;
      _previousTicks
        ..clear()
        ..addAll(ticks);
      _previousAt = now;
    }

    // The sampler's own shell and everything it started.
    final excluded = <int>{if (self > 0) self};
    var grew = true;
    while (grew) {
      grew = false;
      for (final row in rows) {
        if (!excluded.contains(row.pid) && excluded.contains(row.ppid)) {
          excluded.add(row.pid);
          grew = true;
        }
      }
    }

    final processes = <ServerProcess>[];
    for (final row in rows) {
      if (excluded.contains(row.pid)) continue;
      var cpu = row.cpuPercent;
      if (liveCpu) {
        final current = ticks[row.pid];
        final before = previousTicks[row.pid];
        cpu = current == null || (before != null && current < before)
            ? 0.0
            : ((current - (before ?? 0)) / perCore * 100)
                .clamp(0.0, cores * 100.0)
                .toDouble();
      }
      final rssBytes = row.rssKb * 1024;
      final memPercent = memoryKb != null && memoryKb > 0
          ? row.rssKb / memoryKb * 100
          : row.memPercent;
      processes.add(ServerProcess(
        pid: row.pid,
        ppid: row.ppid,
        user: row.user,
        state: row.state,
        cpuPercent: cpu,
        memPercent: memPercent.clamp(0, 100).toDouble(),
        rssBytes: rssBytes,
        vszBytes: row.vszBytes,
        elapsedSeconds: row.elapsedSeconds,
        command: row.command,
        name: row.name,
        nice: row.nice,
      ));
    }
    return ProcessSnapshot(
      processes: processes,
      sampledAt: now,
      liveCpu: liveCpu,
    );
  }

  Future<void> signal(
    ActiveTerminalSession session,
    int pid,
    ProcessSignal signal,
  ) =>
      _privileged(session, 'kill -s ${signal.name} $pid');

  Future<void> renice(ActiveTerminalSession session, int pid, int nice) {
    if (nice < -20 || nice > 19) {
      throw RangeError(
        '优先级必须在 -20 到 19 之间',
      );
    }
    return _privileged(session, 'renice $nice -p $pid');
  }

  /// Runs [command] as the login user; when that is refused and passwordless
  /// sudo is available, retries with `sudo -n`. Otherwise reports the
  /// original error (e.g. "Operation not permitted").
  Future<void> _privileged(
      ActiveTerminalSession session, String command) async {
    final client = session.sshClient;
    if (client == null) throw UnsupportedError('进程管理仅支持 SSH 连接');
    final script = "LC_ALL=C sh -c '$command >/dev/null 2>&1 && exit 0; "
        'if [ "\$(id -u)" != 0 ] && sudo -n true 2>/dev/null; '
        "then exec sudo -n $command; fi; exec $command'";
    await _execute(client, script, requireSuccess: true);
  }

  static Future<String> _execute(
    SSHClient client,
    String command, {
    bool requireSuccess = false,
  }) async {
    final process = await client.execute(command);
    const decoder = Utf8Decoder(allowMalformed: true);
    final stdout = decoder.bind(process.stdout).join();
    final stderr = decoder.bind(process.stderr).join();
    try {
      final values = await Future.wait<String>([stdout, stderr])
          .timeout(const Duration(seconds: 15));
      await process.done.timeout(const Duration(seconds: 2));
      final output = values[0];
      final error = values[1].trim();
      final failed = process.exitCode != null && process.exitCode != 0;
      if (failed && (requireSuccess || output.isEmpty)) {
        throw StateError(error.isEmpty ? '远程命令失败' : error);
      }
      return output;
    } on TimeoutException {
      process.close();
      throw TimeoutException('读取进程列表超时');
    }
  }
}

class _Row {
  _Row({
    required this.pid,
    required this.ppid,
    required this.user,
    required this.state,
    required this.cpuPercent,
    required this.memPercent,
    required this.rssKb,
    required this.vszBytes,
    required this.nice,
    required this.elapsedSeconds,
    required this.command,
    required this.name,
    required this.fromProc,
  });

  final int pid;
  final int ppid;
  final String user;
  final String state;
  final double cpuPercent;
  final double memPercent;
  int rssKb;
  final int vszBytes;
  final int? nice;
  final int? elapsedSeconds;
  final String command;
  final String name;

  /// From /proc (no `ps -o`): RSS is in pages and there is no user.
  final bool fromProc;

  static final _psLine = RegExp(
    r'^P\s+(\d+)\s+(\d+)\s+(\S+)\s+(\S+)\s+([\d.]+)\s+([\d.]+)\s+(\d+)\s+(\d+)\s+(-?\d+|-)\s+(\S+)\s?(.*)$',
  );

  /// `P pid ppid user stat pcpu pmem rss vsz ni etime args`
  static _Row? parsePs(String line) {
    final match = _psLine.firstMatch(line);
    if (match == null) return null;
    final command = match.group(11)!.trim();
    return _Row(
      pid: int.parse(match.group(1)!),
      ppid: int.parse(match.group(2)!),
      user: match.group(3)!,
      state: match.group(4)!,
      cpuPercent: double.tryParse(match.group(5)!) ?? 0,
      memPercent: double.tryParse(match.group(6)!) ?? 0,
      rssKb: int.parse(match.group(7)!),
      vszBytes: int.parse(match.group(8)!) * 1024,
      nice: int.tryParse(match.group(9)!),
      elapsedSeconds: ServerProcess.parseElapsed(match.group(10)!),
      command: command,
      name: ServerProcess.nameFromCommand(command),
      fromProc: false,
    );
  }

  /// `F pid ppid state rss_pages vsize_bytes nice comm` from `/proc/<pid>/stat`.
  static _Row? parseProc(String line) {
    final parts = line.split(' ');
    if (parts.length < 8) return null;
    final pid = int.tryParse(parts[1]);
    final ppid = int.tryParse(parts[2]);
    if (pid == null || ppid == null) return null;
    final comm = parts.sublist(7).join(' ');
    final kernel = ppid == 2 || pid == 2;
    return _Row(
      pid: pid,
      ppid: ppid,
      user: '',
      state: parts[3],
      cpuPercent: 0,
      memPercent: 0,
      rssKb: int.tryParse(parts[4]) ?? 0,
      vszBytes: int.tryParse(parts[5]) ?? 0,
      nice: int.tryParse(parts[6]),
      elapsedSeconds: null,
      command: kernel ? '[$comm]' : comm,
      name: comm,
      fromProc: true,
    );
  }
}

/// `T`/`T0` lines carry utime+stime per pid from `/proc/<pid>/stat` (the
/// command name in parentheses may contain spaces, so fields are counted
/// after its closing parenthesis); `P` lines are `ps` rows; `F` lines are a
/// /proc fallback for systems without `ps -o` (BusyBox).
const _processScript = r'''LC_ALL=C sh -c '
echo "SELF=$$"
echo "CORES=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)"
[ -r /proc/meminfo ] && awk "/^MemTotal:/ {print \"MEMKB=\" \$2; exit}" /proc/meminfo
ticks() {
  if [ -r /proc/stat ]; then
    awk -v tag="$1" "NR==1 {t=0; for(i=2;i<=9 && i<=NF;i++) t+=\$i; print \"TOTAL\" tag \"=\" t; exit}" /proc/stat
    awk -v tag="$1" "{p=\$1; s=\$0; sub(/^.*\\) /,\"\",s); n=split(s,a,\" \"); if(n>=13) print \"T\" tag \" \" p \" \" a[12]+a[13]}" /proc/[0-9]*/stat 2>/dev/null
  fi
}
__BASELINE__
ticks ""
out=$(ps -eo pid=,ppid=,user:32=,stat=,pcpu=,pmem=,rss=,vsz=,ni=,etime=,args= 2>/dev/null)
[ -n "$out" ] || out=$(ps -axo pid=,ppid=,user=,stat=,pcpu=,pmem=,rss=,vsz=,ni=,etime=,args= 2>/dev/null)
if [ -n "$out" ]; then
  printf "%s\n" "$out" | cut -c1-360 | sed "s/^/P /"
elif [ -d /proc/1 ]; then
  echo "PAGEKB=$(( $(getconf PAGESIZE 2>/dev/null || echo 4096) / 1024 ))"
  awk "{p=\$1; c=\$0; sub(/^[^(]*\\(/,\"\",c); sub(/\\) [^)]*\$/,\"\",c); s=\$0; sub(/^.*\\) /,\"\",s); split(s,a,\" \"); print \"F \" p \" \" a[2] \" \" a[1] \" \" a[22] \" \" a[21] \" \" a[17] \" \" c}" /proc/[0-9]*/stat 2>/dev/null
fi
'
''';
