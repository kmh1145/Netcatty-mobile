import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/settings.dart';
import '../infrastructure/ssh/ssh_service.dart';
import 'session_controller.dart';
import 'settings_controller.dart';

/// Max sessions listed in the expanded Dynamic Island (keeps the payload far
/// below ActivityKit's 4 KB limit).
const maxLiveActivitySessions = 6;

/// A Catty event shown in the Dynamic Island while the app is in the
/// background: `done`, `failed` or `approval`.
class CattyAlert {
  const CattyAlert({
    required this.kind,
    required this.title,
    required this.body,
    required this.sessionId,
  });

  final String kind;
  final String title;
  final String body;

  /// Session whose terminal Catty works on; tapping the alert opens it.
  final String sessionId;
}

/// Builds the payload sent to the iOS Live Activity, or null when no activity
/// should be shown.
Map<String, Object?>? buildLiveActivityPayload({
  required SessionState sessions,
  required AppSettings settings,
  required String? Function(String sessionId) lastCommandFor,
  required bool english,
  CattyAlert? alert,
}) {
  if (!settings.liveActivityEnabled || sessions.sessions.isEmpty) return null;
  final active = sessions.active!;
  Map<String, Object?> describe(ActiveTerminalSession session) => {
        'name': _label(session),
        'distro': session.systemInfo?.distro ?? session.host.distro,
        'connected': session.connected,
      };
  final listed = <ActiveTerminalSession>[
    active,
    ...sessions.sessions.where((session) => session.id != active.id),
  ].take(maxLiveActivitySessions);
  final host = active.host;
  final user = host.username.trim();
  final address = host.hostname.trim();
  return {
    'lang': english ? 'en' : 'zh',
    'activeId': active.id,
    'activeName': _label(active),
    'activeDistro': active.systemInfo?.distro ?? host.distro,
    'activeConnected': active.connected,
    'activeAddress': user.isEmpty ? address : '$user@$address',
    'command':
        settings.liveActivityShowCommand ? lastCommandFor(active.id) ?? '' : '',
    'connectedSince': active.connectedAt.millisecondsSinceEpoch,
    'count': sessions.sessions.length,
    'sessions': listed.map(describe).toList(growable: false),
    'alertKind': alert?.kind ?? '',
    'alertTitle': _clip(alert?.title ?? '', 60),
    'alertBody': _clip(alert?.body ?? '', 140),
    'alertSessionId': alert?.sessionId ?? '',
  };
}

String _clip(String text, int max) =>
    text.length > max ? '${text.substring(0, max)}…' : text;

/// The session id in a Live Activity deep link, or null for other links.
///
/// The activity opens `netcatty:///session/<id>`; depending on the engine,
/// Flutter reports either that full URI or only its path.
String? sessionIdFromDeepLink(Uri uri) {
  if (uri.scheme.isNotEmpty && uri.scheme != 'netcatty') return null;
  final segments = [
    if (uri.host.isNotEmpty) uri.host,
    ...uri.pathSegments.where((segment) => segment.isNotEmpty),
  ];
  if (segments.length != 2 || segments.first != 'session') return null;
  return segments.last;
}

String _label(ActiveTerminalSession session) {
  final label = session.host.label.trim();
  return label.isEmpty ? session.host.hostname : label;
}

final liveActivityControllerProvider = Provider<LiveActivityController>((ref) {
  final controller = LiveActivityController(ref);
  ref.onDispose(controller.dispose);
  return controller;
});

/// Mirrors the open terminal sessions into an iOS Live Activity (Dynamic
/// Island + Lock Screen). A no-op on other platforms.
class LiveActivityController {
  LiveActivityController(this._ref) {
    if (!_supported) return;
    final sessions = _ref.read(sessionControllerProvider.notifier);
    sessions.onCommandCaptured = schedule;
    _ref.listen(sessionControllerProvider, (_, __) => schedule());
    _ref.listen(settingsControllerProvider, (previous, next) {
      if (previous?.liveActivityEnabled != next.liveActivityEnabled ||
          previous?.liveActivityShowCommand != next.liveActivityShowCommand ||
          previous?.language != next.language) {
        schedule();
      }
    });
    // Clears an activity left over from a previous launch.
    schedule();
  }

  static const _channel = MethodChannel('app.netcatty.mobile/live_activity');

  /// Activities are marked stale after this long without an update, so an
  /// app killed in the background stops claiming a live connection.
  static const _refreshInterval = Duration(minutes: 4);

  final Ref _ref;
  Timer? _debounce;
  Timer? _refresh;
  String? _lastSent;
  bool _sentEnd = false;
  bool _disposed = false;
  CattyAlert? _alert;

  bool get _supported => !kIsWeb && Platform.isIOS;

  /// Shows a Catty event in the Dynamic Island with sound, or as a
  /// notification when no Live Activity is running. Ignored while the app is
  /// on screen, where the chat itself shows it.
  Future<void> alert(CattyAlert alert) async {
    if (_disposed || !_supported) return;
    if (!_ref.read(settingsControllerProvider).aiBackgroundAlerts) return;
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive) {
      return;
    }
    _alert = alert;
    _debounce?.cancel();
    final shown = await _sync(force: true, ping: true);
    if (!shown) {
      try {
        await _channel.invokeMethod<bool>('notify', {
          'kind': alert.kind,
          'title': alert.title,
          'body': _clip(alert.body, 180),
          'sessionId': alert.sessionId,
        });
      } on MissingPluginException {
        // Older iOS builds.
      } on PlatformException {
        // Notifications are off.
      }
    }
  }

  /// Back in the app: the Dynamic Island returns to the session view and
  /// delivered Catty notifications are removed.
  void clearAlert() {
    if (_disposed || !_supported) return;
    if (_alert != null) {
      _alert = null;
      schedule();
    }
    unawaited(_invokeQuietly('clearNotifications'));
  }

  /// Asks once for notification permission, used when Live Activities are
  /// off and Catty alerts have to fall back to notifications.
  Future<void> requestNotificationPermission() =>
      _invokeQuietly('requestNotifications');

  Future<void> _invokeQuietly(String method) async {
    if (_disposed || !_supported) return;
    try {
      await _channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // Older iOS builds.
    } on PlatformException {
      // Not available.
    }
  }

  void schedule() {
    if (_disposed || !_supported) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _sync);
  }

  /// Returns whether the activity was updated; with [ping] the update
  /// carries an alert (sound and an expanded Dynamic Island).
  Future<bool> _sync({bool force = false, bool ping = false}) async {
    if (_disposed) return false;
    final sessions = _ref.read(sessionControllerProvider);
    final settings = _ref.read(settingsControllerProvider);
    final payload = buildLiveActivityPayload(
      sessions: sessions,
      settings: settings,
      lastCommandFor:
          _ref.read(sessionControllerProvider.notifier).lastCommandFor,
      english: settings.language == 'en',
      alert: _alert,
    );
    try {
      if (payload == null) {
        _refresh?.cancel();
        _refresh = null;
        _lastSent = null;
        if (_sentEnd) return false;
        _sentEnd = true;
        await _channel.invokeMethod<void>('end');
        return false;
      }
      _sentEnd = false;
      _refresh ??= Timer.periodic(
        _refreshInterval,
        (_) => unawaited(_sync(force: true)),
      );
      final encoded = jsonEncode(payload);
      if (!force && encoded == _lastSent) return true;
      _lastSent = encoded;
      await _channel.invokeMethod<void>(
        'sync',
        ping ? {...payload, 'alert': true} : payload,
      );
      return true;
    } on MissingPluginException {
      // Older iOS builds without the widget extension.
      return false;
    } on PlatformException {
      // ActivityKit refused (disabled in Settings, or requested while the app
      // was in the background); the next change retries.
      _lastSent = null;
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _refresh?.cancel();
  }
}
