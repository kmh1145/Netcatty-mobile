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

/// One line of the Catty alert log shown in Settings → Dynamic Island, so a
/// missing alert can be traced: what happened and what the app did.
class CattyAlertLog {
  const CattyAlertLog(this.time, this.event, this.outcome, [this.detail = '']);

  final DateTime time;

  /// `running`, `approval`, `done`, `failed`, `idle`, `background`,
  /// `foreground`, `work` or `heartbeat`.
  final String event;

  /// `remembered` (app on screen), `disabled`, `island` (alert with sound),
  /// `island_quiet`, `notified`, `notification_off`, `island_failed`,
  /// `cleared` or `none`.
  final String outcome;
  final String detail;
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
    // Prompts and commands can hold secrets and show on the Lock Screen:
    // same switch as the last-command line.
    'alertBody':
        settings.liveActivityShowCommand ? _clip(alert?.body ?? '', 140) : '',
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
    // iOS reports background / foreground itself as well, in case the
    // Flutter lifecycle misses a transition.
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'background':
          setBackground(true);
        case 'foreground':
          setBackground(false);
      }
    });
    final state = WidgetsBinding.instance.lifecycleState;
    _background =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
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

  /// What the Dynamic Island shows for Catty (only while in background).
  CattyAlert? _alert;

  /// Catty's ongoing state (running / approval), shown on leaving the app.
  CattyAlert? _catty;
  bool _background = false;

  bool get _supported => !kIsWeb && Platform.isIOS;

  bool get _alertsOn =>
      _ref.read(settingsControllerProvider).aiBackgroundAlerts;

  /// Whether prompts and commands may appear outside the app.
  bool get _showDetails =>
      _ref.read(settingsControllerProvider).liveActivityShowCommand;

  /// Recent Catty alert events, newest first.
  final alertLog = ValueNotifier<List<CattyAlertLog>>(const []);
  String _lastSyncError = '';

  /// Whether the keep-alive audio was paused during the last update, so iOS
  /// applies it (see KeepAliveAudioControl in LiveActivityBridge.swift).
  bool _lastPaused = false;

  void _record(String event, String outcome, [String detail = '']) {
    alertLog.value = [
      CattyAlertLog(DateTime.now(), event, outcome, detail),
      ...alertLog.value,
    ].take(_logSize).toList(growable: false);
  }

  static const _logSize = 30;

  /// Catty's state from the chat sheet: `running`, `approval`, `done`,
  /// `failed` or `idle`. While the app is in the background the Dynamic
  /// Island shows it; `approval`, `done` and `failed` expand it with a sound
  /// (or post a notification when no Live Activity runs). In the foreground
  /// it is only remembered, so leaving the app while Catty works or waits
  /// for approval still shows it.
  void cattyStatus(CattyAlert status) {
    if (_disposed || !_supported) return;
    _trackWork(status);
    final ongoing = status.kind == 'running' || status.kind == 'approval';
    final changed = _catty?.kind != status.kind;
    _catty = ongoing ? status : null;
    if (!_alertsOn) {
      if (changed) _record(status.kind, 'disabled');
      return;
    }
    if (!_background) {
      // Running updates are frequent; log only changes of state.
      if (changed && status.kind != 'idle') {
        _record(status.kind, 'remembered');
      }
      return;
    }
    if (status.kind == 'idle') {
      if (_alert != null) {
        _alert = null;
        schedule();
      }
      _record('idle', 'cleared');
      return;
    }
    unawaited(_show(
      status,
      ping: status.kind != 'running',
      log: changed || status.kind != 'running',
    ));
  }

  bool _working = false;
  Timer? _heartbeat;
  DateTime? _backgroundAt;

  /// Asks iOS to keep the app running while Catty works (see
  /// CattyBackgroundWork in LiveActivityBridge.swift) and reports progress.
  void _trackWork(CattyAlert status) {
    final ongoing = status.kind == 'running' || status.kind == 'approval';
    final details = {
      'title': status.title,
      'subtitle': _showDetails ? _clip(status.body, 80) : '',
      'location': _alertsOn &&
          _ref.read(settingsControllerProvider).aiBackgroundLocation,
    };
    if (ongoing && !_working) {
      _working = true;
      unawaited(_beginWork(details));
    } else if (ongoing) {
      unawaited(_invokeQuietly('cattyWorkProgress', details));
    } else if (_working) {
      _working = false;
      unawaited(_invokeQuietly('cattyWorkEnd'));
    }
  }

  Future<void> _beginWork(Map<String, Object> details) async {
    try {
      final result =
          await _channel.invokeMethod<String>('cattyWorkBegin', details) ?? '';
      final outcome = result.contains('location started')
          ? 'located'
          : (result.startsWith('continued') ? 'continued' : 'limited');
      _record('work', outcome, result == 'continued' ? '' : result);
    } on MissingPluginException {
      // Older iOS builds.
    } on PlatformException catch (error) {
      _record('work', 'limited', error.code);
    }
  }

  /// While Catty works in the background, one log line (replaced every
  /// 20 s) shows the app is still running and how much time iOS grants.
  Future<void> _beat() async {
    if (_disposed || !_background || _catty == null) return;
    final since = _backgroundAt == null
        ? 0
        : DateTime.now().difference(_backgroundAt!).inSeconds;
    var remaining = '';
    var audio = '';
    try {
      final value = await _channel.invokeMethod<num>('backgroundTimeRemaining');
      if (value != null) remaining = value < 0 ? '∞' : '${value.round()}s';
      audio = await _channel.invokeMethod<String>('keepAliveAudio') ?? '';
    } on MissingPluginException {
      // Older iOS builds.
    } on PlatformException {
      // Unknown.
    }
    final entry = CattyAlertLog(
      DateTime.now(),
      'heartbeat',
      'alive',
      [
        '${since}s',
        if (remaining.isNotEmpty) remaining,
        if (audio.isNotEmpty) 'audio $audio',
      ].join(' / '),
    );
    final log = alertLog.value;
    alertLog.value = [
      entry,
      ...(log.isNotEmpty && log.first.event == 'heartbeat' ? log.skip(1) : log),
    ].take(_logSize).toList(growable: false);
  }

  /// The app moved to the background (true) or came back (false). Reported
  /// both by Flutter's lifecycle and by iOS directly; repeats are ignored.
  void setBackground(bool background) {
    if (_disposed || !_supported || background == _background) return;
    _background = background;
    _heartbeat?.cancel();
    _heartbeat = null;
    if (background) {
      _backgroundAt = DateTime.now();
      _heartbeat = Timer.periodic(
        const Duration(seconds: 20),
        (_) => unawaited(_beat()),
      );
      final catty = _catty;
      _record('background', catty?.kind ?? 'none');
      if (catty != null && _alertsOn) {
        unawaited(_show(catty, ping: catty.kind == 'approval'));
      }
      return;
    }
    _record('foreground', 'cleared');
    // Back in the app: the island returns to the session view and
    // delivered Catty notifications are removed.
    if (_alert != null) {
      _alert = null;
      schedule();
    }
    unawaited(_invokeQuietly('clearNotifications'));
  }

  Future<void> _show(
    CattyAlert alert, {
    required bool ping,
    String? event,
    bool log = true,
  }) async {
    if (_disposed) return;
    final name = event ?? alert.kind;
    _alert = alert;
    _debounce?.cancel();
    _lastSyncError = '';
    final shown = await _sync(force: true, ping: ping);
    final paused = shown && _lastPaused;
    // iOS ignores Live Activity updates from an app kept running by
    // background audio; while Catty's background task runs the audio is
    // paused so they apply. Whether iOS applied one cannot be checked, so
    // alerts later in the background also go out as notifications: silent
    // when the audio was paused and the island should have played the sound.
    final since = _backgroundAt == null
        ? Duration.zero
        : DateTime.now().difference(_backgroundAt!);
    final late = _background && since > const Duration(seconds: 3);
    if (shown && !(ping && late)) {
      if (log) {
        _record(
          name,
          ping ? 'island' : (paused ? 'island_paused' : 'island_quiet'),
        );
      }
      return;
    }
    final reason = _lastSyncError.isEmpty
        ? (_ref.read(settingsControllerProvider).liveActivityEnabled
            ? 'no activity'
            : 'live activity off')
        : _lastSyncError;
    if (!ping) {
      if (log) _record(name, 'island_failed', reason);
      return;
    }
    try {
      final posted = await _channel.invokeMethod<bool>('notify', {
        'kind': alert.kind,
        'title': alert.title,
        'body': _showDetails ? _clip(alert.body, 180) : '',
        'sessionId': alert.sessionId,
        'silent': paused,
      });
      _record(
        name,
        posted == true
            ? (paused
                ? 'island_paused_notified'
                : (shown ? 'island_notified' : 'notified'))
            : 'notification_off',
        shown ? '' : reason,
      );
    } on MissingPluginException {
      _record(name, 'island_failed', reason);
    } on PlatformException catch (error) {
      _record(name, 'notification_off', '$reason; ${error.code}');
    }
  }

  /// Asks for location permission (while using the app) for keeping the
  /// app running with location while Catty works. Answers `authorized`,
  /// `denied`, `restricted` or `unsupported`.
  Future<String> requestLocationPermission() async {
    if (_disposed || !_supported) return 'unsupported';
    try {
      return await _channel.invokeMethod<String>('requestLocation') ??
          'unsupported';
    } on MissingPluginException {
      return 'unsupported';
    } on PlatformException {
      return 'unsupported';
    }
  }

  /// Asks once for notification permission, used when Live Activities are
  /// off and Catty alerts have to fall back to notifications.
  Future<void> requestNotificationPermission() =>
      _invokeQuietly('requestNotifications');

  Future<void> _invokeQuietly(String method, [Object? arguments]) async {
    if (_disposed || !_supported) return;
    try {
      await _channel.invokeMethod<void>(method, arguments);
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
      _lastPaused = false;
      if (!force && encoded == _lastSent) return true;
      _lastSent = encoded;
      final reply = await _channel.invokeMethod<Object?>(
        'sync',
        ping ? {...payload, 'alert': true} : payload,
      );
      _lastPaused = reply == 'paused';
      return true;
    } on MissingPluginException {
      // Older iOS builds without the widget extension.
      return false;
    } on PlatformException catch (error) {
      // ActivityKit refused (disabled in Settings, or requested while the app
      // was in the background); the next change retries.
      _lastSent = null;
      _lastSyncError =
          [error.code, if (error.message != null) error.message].join(': ');
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _refresh?.cancel();
    _heartbeat?.cancel();
    alertLog.dispose();
  }
}
