import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../infrastructure/ssh/ssh_service.dart';

enum ForwardKind { local, remote, dynamic }

class ActivePortForward {
  ActivePortForward({
    required this.id,
    required this.sessionId,
    required this.hostLabel,
    required this.kind,
    required this.localPort,
    this.bindAddress = '127.0.0.1',
    this.remoteHost,
    this.remotePort,
    this.server,
    this.remote,
    this.dynamic,
    Set<Socket>? activeSockets,
  }) : activeSockets = activeSockets ?? <Socket>{};

  final String id;
  final String sessionId;
  final String hostLabel;
  final ForwardKind kind;
  final int localPort;
  final String bindAddress;
  final String? remoteHost;
  final int? remotePort;
  final ServerSocket? server;
  final SSHRemoteForward? remote;
  final SSHDynamicForward? dynamic;
  final Set<Socket> activeSockets;
  StreamSubscription<SSHForwardChannel>? _remoteSubscription;
  bool _closed = false;

  void attachRemoteSubscription(StreamSubscription<SSHForwardChannel> sub) {
    _remoteSubscription = sub;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final sockets = activeSockets.toList(growable: false);
    activeSockets.clear();
    for (final socket in sockets) {
      socket.destroy();
    }
    try {
      await _remoteSubscription?.cancel();
    } on Object {
      // Ignore subscription cancel failures during teardown.
    }
    try {
      await server?.close();
    } on Object {
      // Ignore close errors.
    }
    try {
      remote?.close();
    } on Object {
      // Ignore close errors.
    }
    try {
      await dynamic?.close();
    } on Object {
      // Ignore close errors.
    }
  }
}

void _bridgeBidirectional(
  Socket socket,
  SSHForwardChannel channel,
  Set<Socket> activeSockets,
) {
  activeSockets.add(socket);
  var closed = false;
  void teardown() {
    if (closed) return;
    closed = true;
    activeSockets.remove(socket);
    socket.destroy();
    channel.destroy();
  }

  final up = socket.cast<List<int>>().listen(
        channel.sink.add,
        onError: (Object _) => teardown(),
        onDone: () {
          unawaited(channel.sink.close().catchError((Object _) {}));
        },
        cancelOnError: true,
      );
  final down = channel.stream.listen(
    socket.add,
    onError: (Object _) => teardown(),
    onDone: () {
      unawaited(socket.close().catchError((Object _) {}));
    },
    cancelOnError: true,
  );
  unawaited(
    Future.wait([
      up.asFuture<void>().catchError((Object _) {}),
      down.asFuture<void>().catchError((Object _) {}),
    ]).whenComplete(teardown),
  );
}

final portForwardControllerProvider =
    StateNotifierProvider<PortForwardController, List<ActivePortForward>>(
  (ref) => PortForwardController(),
);

class PortForwardController extends StateNotifier<List<ActivePortForward>> {
  PortForwardController() : super(const []);

  Future<void> startLocal({
    required ActiveTerminalSession session,
    required int localPort,
    required String remoteHost,
    required int remotePort,
  }) async {
    final client = session.sshClient;
    if (client == null) throw StateError('需要活动 SSH 会话');
    final server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      localPort,
    );
    final sockets = <Socket>{};
    final entry = ActivePortForward(
      id: 'local-${session.id}-${server.port}-$remoteHost-$remotePort',
      sessionId: session.id,
      hostLabel: session.host.label,
      kind: ForwardKind.local,
      localPort: server.port,
      remoteHost: remoteHost,
      remotePort: remotePort,
      server: server,
      activeSockets: sockets,
    );
    server.listen((socket) async {
      try {
        final channel = await client.forwardLocal(remoteHost, remotePort);
        _bridgeBidirectional(socket, channel, sockets);
      } on Object {
        socket.destroy();
      }
    }, onError: (Object _) {});
    state = [...state, entry];
  }

  Future<void> startRemote({
    required ActiveTerminalSession session,
    required int remotePort,
    String remoteBindAddress = '127.0.0.1',
    required String localHost,
    required int localPort,
  }) async {
    final client = session.sshClient;
    if (client == null) throw StateError('需要活动 SSH 会话');
    final effectiveBind = remoteBindAddress.trim().isEmpty
        ? '127.0.0.1'
        : remoteBindAddress.trim();
    final effectiveLocalHost =
        localHost.trim().isEmpty ? '127.0.0.1' : localHost.trim();
    final remote = await client.forwardRemote(
      host: effectiveBind,
      port: remotePort,
    );
    if (remote == null) {
      throw StateError('服务器拒绝了远程端口转发请求');
    }
    final sockets = <Socket>{};
    final entry = ActivePortForward(
      id: 'remote-${session.id}-${remote.port}-$effectiveLocalHost-$localPort',
      sessionId: session.id,
      hostLabel: session.host.label,
      kind: ForwardKind.remote,
      localPort: localPort,
      bindAddress: effectiveBind,
      remoteHost: effectiveLocalHost,
      remotePort: remote.port,
      remote: remote,
      activeSockets: sockets,
    );
    final sub = remote.connections.listen((channel) async {
      try {
        final socket = await Socket.connect(
          effectiveLocalHost,
          localPort,
          timeout: const Duration(seconds: 10),
        );
        _bridgeBidirectional(socket, channel, sockets);
      } on Object {
        channel.destroy();
      }
    }, onError: (Object _) {});
    entry.attachRemoteSubscription(sub);
    state = [...state, entry];
  }

  Future<void> startDynamic({
    required ActiveTerminalSession session,
    required int localPort,
  }) async {
    final client = session.sshClient;
    if (client == null) throw StateError('需要活动 SSH 会话');
    final dynamic = await client.forwardDynamic(bindPort: localPort);
    state = [
      ...state,
      ActivePortForward(
        id: 'dynamic-${session.id}-${dynamic.port}',
        sessionId: session.id,
        hostLabel: session.host.label,
        kind: ForwardKind.dynamic,
        localPort: dynamic.port,
        dynamic: dynamic,
      ),
    ];
  }

  Future<void> stop(String id) async {
    ActivePortForward? item;
    for (final value in state) {
      if (value.id == id) {
        item = value;
        break;
      }
    }
    await item?.close();
    state = state.where((value) => value.id != id).toList();
  }

  Future<void> stopForSession(String sessionId) async {
    final matching =
        state.where((value) => value.sessionId == sessionId).toList();
    if (matching.isEmpty) return;
    state = state.where((value) => value.sessionId != sessionId).toList();
    await Future.wait(matching.map((item) => item.close()));
  }

  Future<void> stopAll() async {
    final existing = state.toList(growable: false);
    if (existing.isEmpty) return;
    state = const [];
    await Future.wait(existing.map((item) => item.close()));
  }

  @override
  void dispose() {
    for (final item in state) {
      unawaited(item.close());
    }
    super.dispose();
  }
}
