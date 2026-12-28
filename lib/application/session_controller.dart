import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../domain/models/host.dart';
import '../infrastructure/ssh/host_auth_resolver.dart';
import '../infrastructure/ssh/ssh_service.dart';
import '../infrastructure/ssh/server_monitor_service.dart';
import '../infrastructure/ssh/shell_command_capture.dart';
import '../infrastructure/ssh/terminal_session_reset.dart';
import 'port_forward_controller.dart';
import 'vault_controller.dart';

enum PendingConnectionPhase { connecting, failed }

class PendingTerminalConnection {
  const PendingTerminalConnection({
    required this.id,
    required this.host,
    this.phase = PendingConnectionPhase.connecting,
    this.error,
  });

  final String id;
  final HostProfile host;
  final PendingConnectionPhase phase;
  final Object? error;

  PendingTerminalConnection copyWith({
    PendingConnectionPhase? phase,
    Object? error,
  }) =>
      PendingTerminalConnection(
        id: id,
        host: host,
        phase: phase ?? this.phase,
        error: error ?? this.error,
      );
}

class SessionState {
  const SessionState({
    this.sessions = const [],
    this.activeIndex = 0,
    this.pendingConnections = const [],
    this.activePendingId,
    this.error,
    this.backgroundKeepAliveExhausted = false,
  });

  static const _notProvided = Object();

  final List<ActiveTerminalSession> sessions;
  final int activeIndex;
  final List<PendingTerminalConnection> pendingConnections;
  final String? activePendingId;
  final Object? error;
  final bool backgroundKeepAliveExhausted;

  ActiveTerminalSession? get active => sessions.isEmpty
      ? null
      : sessions[activeIndex.clamp(0, sessions.length - 1)];

  PendingTerminalConnection? get selectedPending {
    for (final pending in pendingConnections) {
      if (pending.id == activePendingId) return pending;
    }
    return null;
  }

  int get tabCount => sessions.length + pendingConnections.length;

  SessionState copyWith({
    List<ActiveTerminalSession>? sessions,
    int? activeIndex,
    List<PendingTerminalConnection>? pendingConnections,
    Object? activePendingId = _notProvided,
    Object? error = _notProvided,
    bool? backgroundKeepAliveExhausted,
  }) =>
      SessionState(
        sessions: sessions ?? this.sessions,
        activeIndex: activeIndex ?? this.activeIndex,
        pendingConnections: pendingConnections ?? this.pendingConnections,
        activePendingId: identical(activePendingId, _notProvided)
            ? this.activePendingId
            : activePendingId as String?,
        error: identical(error, _notProvided) ? this.error : error,
        backgroundKeepAliveExhausted:
            backgroundKeepAliveExhausted ?? this.backgroundKeepAliveExhausted,
      );
}

final sshServiceProvider = Provider((ref) => SshService());

final sessionControllerProvider =
    StateNotifierProvider<SessionController, SessionState>(
  (ref) => SessionController(
    ref.watch(sshServiceProvider),
    ref.watch(vaultControllerProvider.notifier),
    ref,
    portForwardController: ref.watch(portForwardControllerProvider.notifier),
  ),
);

class SessionController extends StateNotifier<SessionState> {
  SessionController(
    this.service,
    this.vaultController,
    this.ref, {
    this.portForwardController,
  }) : super(const SessionState());

  final SshService service;
  final VaultController vaultController;
  final Ref ref;
  final PortForwardController? portForwardController;
  bool _reconnecting = false;
  bool _backgrounded = false;
  bool _backgroundMaintenanceRunning = false;
  Timer? _backgroundMaintenanceTimer;
  DateTime? _nextBackgroundReconnect;
  int _backgroundReconnectAttempt = 0;
  final _cancelledConnectionIds = <String>{};
  final _lastCommands = <String, String>{};

  /// Called after a shell command is submitted; the Live Activity listens.
  void Function()? onCommandCaptured;

  /// The last command typed at a shell prompt in [sessionId] (kept across
  /// reconnects of the same tab).
  String? lastCommandFor(String sessionId) => _lastCommands[sessionId];

  static const _backgroundMaintenanceInterval = Duration(seconds: 8);
  static const _maxBackgroundReconnectAttempts = 20;
  static const _backgroundReconnectDelays = <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  Future<void> connect(
    HostProfile host,
    HostKeyVerifier verifyHostKey, {
    KeyboardInteractiveHandler? keyboardInteractive,
    KeyPassphraseHandler? requestPassphrase,
    String? sessionId,
    bool selectPending = true,
    bool activateOnConnect = true,
  }) async {
    final resolvedSessionId = sessionId ?? const Uuid().v4();
    final pending = PendingTerminalConnection(
      id: resolvedSessionId,
      host: host,
    );
    state = state.copyWith(
      pendingConnections: [...state.pendingConnections, pending],
      activePendingId:
          selectPending ? resolvedSessionId : state.activePendingId,
      error: null,
    );
    try {
      final vault = await vaultController.ready();
      final connectionHost = host.data['_ephemeralTerminal'] == true
          ? host
          : vault.hosts.firstWhere(
              (value) => value.id == host.id,
              orElse: () => host,
            );
      final session = await service.connect(
        sessionId: resolvedSessionId,
        host: connectionHost,
        hosts: vault.hosts,
        keys: vault.keys,
        proxyProfiles: vault.proxyProfiles,
        identities: vaultIdentitiesOf(vault),
        groupConfigs: vaultGroupConfigsOf(vault),
        verifyHostKey: verifyHostKey,
        keyboardInteractive: keyboardInteractive,
        requestPassphrase: requestPassphrase,
      );
      if (_cancelledConnectionIds.remove(resolvedSessionId)) {
        await session.close();
        return;
      }
      final sessions = [...state.sessions, session];
      final wasSelected = state.activePendingId == resolvedSessionId;
      state = state.copyWith(
        sessions: sessions,
        activeIndex: (wasSelected || activateOnConnect)
            ? sessions.length - 1
            : state.activeIndex,
        pendingConnections: state.pendingConnections
            .where((value) => value.id != resolvedSessionId)
            .toList(growable: false),
        activePendingId: wasSelected ? null : state.activePendingId,
        error: null,
        backgroundKeepAliveExhausted: false,
      );
      _watchSession(session);
      _syncMonitorStates();
      _ensureBackgroundMaintenance();
      if (connectionHost.data['_ephemeralTerminal'] == true) {
        session.systemInfo = connectionHost.systemInfo;
      } else {
        unawaited(vaultController.markConnected(connectionHost));
        unawaited(_detectSystem(session, connectionHost));
      }
    } catch (error) {
      if (_cancelledConnectionIds.remove(resolvedSessionId) ||
          error is ConnectionCancelledException) {
        state = state.copyWith(
          pendingConnections: state.pendingConnections
              .where((value) => value.id != resolvedSessionId)
              .toList(growable: false),
          activePendingId: state.activePendingId == resolvedSessionId
              ? null
              : state.activePendingId,
          error: null,
        );
        return;
      }
      state = state.copyWith(
        pendingConnections: state.pendingConnections
            .map(
              (value) => value.id == resolvedSessionId
                  ? value.copyWith(
                      phase: PendingConnectionPhase.failed,
                      error: error,
                    )
                  : value,
            )
            .toList(growable: false),
        error: error,
      );
      rethrow;
    }
  }

  /// Opens an independent second session to [source]'s server for split-screen
  /// use without stealing focus from the primary pane while connecting.
  String openSplitSession(ActiveTerminalSession source) {
    final sessionId = const Uuid().v4();
    final hostData = Map<String, dynamic>.from(source.host.data);
    if (hostData['_ephemeralTerminal'] == true) {
      hostData.remove('_ephemeralTerminal');
      hostData.remove('startupCommand');
    }
    final targetHost = HostProfile(hostData);
    unawaited(
      connect(
        targetHost,
        source.verifyHostKey,
        keyboardInteractive: source.keyboardInteractive,
        requestPassphrase: source.requestPassphrase,
        sessionId: sessionId,
        selectPending: false,
        activateOnConnect: false,
      ).catchError((_) {}),
    );
    return sessionId;
  }

  Future<void> openManagedTerminal(
    ActiveTerminalSession parent, {
    required String label,
    required String command,
  }) {
    final host = HostProfile({
      ...parent.host.data,
      'id': 'managed-${const Uuid().v4()}',
      'label': label,
      'startupCommand': command,
      '_ephemeralTerminal': true,
    });
    return connect(
      host,
      parent.verifyHostKey,
      keyboardInteractive: parent.keyboardInteractive,
      requestPassphrase: parent.requestPassphrase,
    );
  }

  Future<void> reconnectDisconnected() async {
    if (_reconnecting ||
        state.pendingConnections.any(
          (value) => value.phase == PendingConnectionPhase.connecting,
        )) {
      return;
    }
    _reconnecting = true;
    try {
      for (final old in [...state.sessions]) {
        if (old.connected || old.closedByUser) continue;
        final index = state.sessions.indexWhere((value) => value.id == old.id);
        if (index < 0) continue;
        try {
          final vault = await vaultController.ready();
          // The program on the dropped connection (zellij, vim…) left its
          // modes on; the new shell would receive mouse reports as text.
          resetTerminalForNewSession(old.terminal);
          old.terminal.write('\r\n\x1b[33m正在恢复连接…\x1b[0m\r\n');
          final replacement = await service.connect(
            sessionId: old.id,
            host: old.host,
            hosts: vault.hosts,
            keys: vault.keys,
            proxyProfiles: vault.proxyProfiles,
            identities: vaultIdentitiesOf(vault),
            groupConfigs: vaultGroupConfigsOf(vault),
            verifyHostKey: old.verifyHostKey,
            keyboardInteractive: old.keyboardInteractive,
            requestPassphrase: old.requestPassphrase,
            terminal: old.terminal,
          );
          final sessions = [...state.sessions];
          final current = sessions.indexWhere((value) => value.id == old.id);
          if (current >= 0) {
            sessions[current] = replacement;
          }
          old.abort();
          old.input.dispose();
          state = state.copyWith(
            sessions: sessions,
            activeIndex: state.activeIndex.clamp(0, sessions.length - 1),
            error: null,
          );
          _watchSession(replacement);
          _syncMonitorStates();
          _backgroundReconnectAttempt = 0;
          _nextBackgroundReconnect = null;
          if (state.backgroundKeepAliveExhausted) {
            state = state.copyWith(backgroundKeepAliveExhausted: false);
          }
          unawaited(_detectSystem(replacement, old.host));
        } catch (error) {
          old.terminal.write('\r\n\x1b[31m恢复连接失败：$error\x1b[0m\r\n');
          state = state.copyWith(error: error);
        }
      }
    } finally {
      _reconnecting = false;
    }
  }

  void _watchSession(ActiveTerminalSession session) {
    _captureCommands(session);
    if (session.isSsh) {
      session.monitor ??= SessionMonitor(session);
      session.monitor!.start();
    }
    unawaited(session.done.then((_) {
      _markDisconnected(session);
    }));
  }

  void _captureCommands(ActiveTerminalSession session) {
    final forward = session.terminal.onOutput;
    if (forward == null) return;
    session.terminal.onOutput = (data) {
      // Read the prompt line before the shell receives Enter and echoes the
      // newline; this keeps tab completion / history recall accurate.
      if (data.contains('\r')) {
        final command = captureShellCommand(session.terminal);
        if (command != null && _lastCommands[session.id] != command) {
          _lastCommands[session.id] = command;
          onCommandCaptured?.call();
        }
      }
      forward(data);
    };
  }

  void _syncMonitorStates() {
    final activeId = state.active?.id;
    for (final session in state.sessions) {
      final pauseStats = _backgrounded ||
          (session.id != activeId && !(session.monitor?.isWatched ?? false));
      session.monitor?.setPaused(pauseStats);
      session.processMonitor?.setPaused(_backgrounded);
      session.networkMonitor?.setPaused(_backgrounded);
    }
  }

  void setBackgrounded(bool backgrounded) {
    if (_backgrounded == backgrounded) return;
    _backgrounded = backgrounded;
    _syncMonitorStates();
    if (backgrounded) {
      _ensureBackgroundMaintenance();
      unawaited(_maintainBackgroundConnections());
      return;
    }
    _backgroundMaintenanceTimer?.cancel();
    _backgroundMaintenanceTimer = null;
    _backgroundReconnectAttempt = 0;
    _nextBackgroundReconnect = null;
    if (state.backgroundKeepAliveExhausted) {
      state = state.copyWith(backgroundKeepAliveExhausted: false);
    }
    unawaited(reconnectDisconnected());
  }

  void _ensureBackgroundMaintenance() {
    if (!_backgrounded || state.sessions.isEmpty) return;
    _backgroundMaintenanceTimer ??= Timer.periodic(
      _backgroundMaintenanceInterval,
      (_) => unawaited(_maintainBackgroundConnections()),
    );
  }

  Future<void> _maintainBackgroundConnections() async {
    if (!_backgrounded || _backgroundMaintenanceRunning || !mounted) return;
    _backgroundMaintenanceRunning = true;
    try {
      for (final session in [...state.sessions]) {
        if (!session.connected || session.closedByUser) continue;
        try {
          await session.ping();
        } on Object {
          _markDisconnected(session);
          session.abort();
        }
      }
      if (!state.sessions.any(
        (session) => !session.connected && !session.closedByUser,
      )) {
        _backgroundReconnectAttempt = 0;
        _nextBackgroundReconnect = null;
        return;
      }
      final now = DateTime.now();
      final next = _nextBackgroundReconnect;
      if (next != null && now.isBefore(next)) return;
      await reconnectDisconnected();
      if (state.sessions.any(
        (session) => !session.connected && !session.closedByUser,
      )) {
        final delay =
            _backgroundReconnectDelays[_backgroundReconnectAttempt.clamp(
          0,
          _backgroundReconnectDelays.length - 1,
        )];
        _backgroundReconnectAttempt++;
        _nextBackgroundReconnect = DateTime.now().add(delay);
        final allDisconnected = !state.sessions.any(
          (session) => session.connected && !session.closedByUser,
        );
        if (allDisconnected &&
            _backgroundReconnectAttempt >= _maxBackgroundReconnectAttempts) {
          _backgroundMaintenanceTimer?.cancel();
          _backgroundMaintenanceTimer = null;
          if (mounted) {
            state = state.copyWith(backgroundKeepAliveExhausted: true);
          }
        }
      } else {
        _backgroundReconnectAttempt = 0;
        _nextBackgroundReconnect = null;
        if (mounted && state.backgroundKeepAliveExhausted) {
          state = state.copyWith(backgroundKeepAliveExhausted: false);
        }
      }
    } finally {
      _backgroundMaintenanceRunning = false;
    }
  }

  void _markDisconnected(ActiveTerminalSession session) {
    session.monitor?.stop();
    session.processMonitor?.stop();
    session.networkMonitor?.stop();
    final forwards = portForwardController;
    if (forwards != null) unawaited(forwards.stopForSession(session.id));
    if (session.closedByUser || !session.connected) return;
    session.connected = false;
    session.terminal.write(
      _backgrounded
          ? '\r\n\x1b[33m连接已断开，正在后台自动恢复…\x1b[0m\r\n'
          : '\r\n\x1b[33m连接已断开，返回前台后将自动重连。\x1b[0m\r\n',
    );
    if (!mounted) return;
    state = state.copyWith(sessions: [...state.sessions]);
    _ensureBackgroundMaintenance();
    if (_backgrounded) unawaited(_maintainBackgroundConnections());
  }

  Future<void> _detectSystem(
    ActiveTerminalSession session,
    HostProfile host,
  ) async {
    if (!session.isSsh) return;
    if (host.data['_ephemeralTerminal'] == true) {
      session.systemInfo = host.systemInfo;
      return;
    }
    try {
      final info = await ServerMonitorService().detect(session);
      session.systemInfo = info;
      await vaultController.recordSystemInfo(host.id, {
        'os': info.platform,
        'distro': info.distro,
        'systemInfo': info.toJson(),
      });
      if (!mounted) return;
      state = state.copyWith(
        sessions: [...state.sessions],
      );
    } on Object {
      // Detection is best effort and must never interrupt an SSH session.
    }
  }

  void activate(int index) {
    if (index < 0 || index >= state.tabCount) return;
    if (index < state.sessions.length) {
      state = state.copyWith(activeIndex: index, activePendingId: null);
      _syncMonitorStates();
      return;
    }
    final pending = state.pendingConnections[index - state.sessions.length];
    state = state.copyWith(activePendingId: pending.id);
  }

  void dismissPending(String id) {
    final pending =
        state.pendingConnections.where((value) => value.id == id).firstOrNull;
    if (pending == null || pending.phase == PendingConnectionPhase.connecting) {
      return;
    }
    state = state.copyWith(
      pendingConnections: state.pendingConnections
          .where((value) => value.id != id)
          .toList(growable: false),
      activePendingId:
          state.activePendingId == id ? null : state.activePendingId,
      error: null,
    );
  }

  void cancelPendingConnection(String id) {
    final exists = state.pendingConnections.any(
      (value) =>
          value.id == id && value.phase == PendingConnectionPhase.connecting,
    );
    if (!exists) return;
    _cancelledConnectionIds.add(id);
    service.cancelConnection(id);
    state = state.copyWith(
      pendingConnections: state.pendingConnections
          .where((value) => value.id != id)
          .toList(growable: false),
      activePendingId:
          state.activePendingId == id ? null : state.activePendingId,
      error: null,
    );
  }

  void reorderSessionTab(int oldIndex, int newIndex) {
    final sessions = [...state.sessions];
    if (oldIndex < 0 || oldIndex >= sessions.length) return;
    final activeId = state.active?.id;
    final insertionIndex = newIndex.clamp(0, sessions.length - 1);
    if (insertionIndex == oldIndex) return;
    final moved = sessions.removeAt(oldIndex);
    sessions.insert(insertionIndex, moved);
    final activeIndex = activeId == null
        ? 0
        : sessions.indexWhere((session) => session.id == activeId);
    state = state.copyWith(
      sessions: sessions,
      activeIndex: activeIndex < 0 ? 0 : activeIndex,
    );
  }

  Future<void> close(int index) async {
    if (index < 0 || index >= state.sessions.length) return;
    final sessions = [...state.sessions];
    final removed = sessions.removeAt(index);
    _lastCommands.remove(removed.id);
    final forwards = portForwardController;
    if (forwards != null) unawaited(forwards.stopForSession(removed.id));
    await removed.close();
    var activeIndex = state.activeIndex;
    if (index < activeIndex) {
      activeIndex--;
    } else if (index == activeIndex && activeIndex >= sessions.length) {
      activeIndex = sessions.length - 1;
    }
    state = state.copyWith(
      sessions: sessions,
      activeIndex:
          sessions.isEmpty ? 0 : activeIndex.clamp(0, sessions.length - 1),
    );
    if (sessions.isEmpty) {
      _backgroundMaintenanceTimer?.cancel();
      _backgroundMaintenanceTimer = null;
      if (state.backgroundKeepAliveExhausted) {
        state = state.copyWith(backgroundKeepAliveExhausted: false);
      }
    } else {
      _syncMonitorStates();
    }
  }

  void send(String text, {bool enter = false}) {
    final session = state.active;
    if (session == null) return;
    sendToSession(session.id, text, enter: enter);
  }

  void sendToSession(String sessionId, String text, {bool enter = false}) {
    final session =
        state.sessions.where((value) => value.id == sessionId).firstOrNull;
    if (session == null) {
      throw StateError('目标终端会话已关闭');
    }
    if (!session.connected) {
      throw StateError('目标终端连接已断开');
    }
    session.terminal.textInput(enter ? '$text\r' : text);
  }

  @override
  void dispose() {
    for (final session in state.sessions) {
      session.monitor?.stop();
      session.processMonitor?.stop();
      session.networkMonitor?.stop();
    }
    final forwards = portForwardController;
    if (forwards != null) unawaited(forwards.stopAll());
    _backgroundMaintenanceTimer?.cancel();
    super.dispose();
  }
}
