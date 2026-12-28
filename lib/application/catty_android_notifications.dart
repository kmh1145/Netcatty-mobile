import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../presentation/localization/localized_widgets.dart';
import 'live_activity_controller.dart';
import 'settings_controller.dart';

final cattyAndroidNotificationsProvider =
    Provider<CattyAndroidNotifications>((ref) {
  final bridge = CattyAndroidNotifications(ref);
  ref.onDispose(bridge.dispose);
  return bridge;
});

/// Handles Android background notifications for Catty Agent, including inline
/// Allow / Deny action buttons for command approval. A no-op on other platforms.
class CattyAndroidNotifications {
  CattyAndroidNotifications(this._ref) {
    if (!_supported) return;
    _channel.setMethodCallHandler(_handleCall);
  }

  static const _channel =
      MethodChannel('app.netcatty.mobile/catty_notifications');

  final Ref _ref;
  bool _background = false;
  bool _disposed = false;
  CattyAlert? _pendingAlert;

  void Function(String sessionId, bool allowed)? onApprovalDecision;
  void Function(String sessionId)? onOpenSession;

  bool get _supported => !kIsWeb && Platform.isAndroid;

  bool get _alertsOn =>
      _ref.read(settingsControllerProvider).aiBackgroundAlerts;

  bool get _showDetails =>
      _ref.read(settingsControllerProvider).liveActivityShowCommand;

  Future<void> _handleCall(MethodCall call) async {
    if (_disposed) return;
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final sessionId = args['sessionId']?.toString() ?? '';
    if (sessionId.isEmpty) return;
    switch (call.method) {
      case 'approvalDecision':
        final allowed = args['allowed'] == true;
        onApprovalDecision?.call(sessionId, allowed);
      case 'openSession':
        onOpenSession?.call(sessionId);
    }
  }

  void setBackground(bool background) {
    if (_disposed || !_supported || background == _background) return;
    _background = background;
    if (!background) {
      _pendingAlert = null;
      unawaited(_invokeQuietly('clearNotifications'));
      return;
    }
    final pending = _pendingAlert;
    if (pending != null && _alertsOn) {
      unawaited(_notify(pending));
    }
  }

  void cattyStatus(CattyAlert status) {
    if (_disposed || !_supported) return;
    if (status.kind == 'approval') {
      _pendingAlert = status;
    } else if (status.kind == 'idle' || status.kind == 'running') {
      _pendingAlert = null;
    }
    if (!_alertsOn || !_background) return;
    if (status.kind == 'idle' || status.kind == 'running') {
      unawaited(_invokeQuietly('clearNotifications'));
      return;
    }
    unawaited(_notify(status));
  }

  Future<void> _notify(CattyAlert alert) {
    final allowLabel = localized('允许执行');
    final denyLabel = localized('拒绝');
    return _invokeQuietly('notify', {
      'kind': alert.kind,
      'title': alert.title,
      'body': _showDetails ? _clip(alert.body, 180) : '',
      'sessionId': alert.sessionId,
      'allowLabel': allowLabel,
      'denyLabel': denyLabel,
    });
  }

  String _clip(String text, int max) =>
      text.length > max ? '${text.substring(0, max)}…' : text;

  Future<void> _invokeQuietly(String method, [Object? arguments]) async {
    if (_disposed || !_supported) return;
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Unsupported or test environment.
    } on PlatformException {
      // Notification unavailable.
    }
  }

  void dispose() {
    _disposed = true;
    if (_supported) {
      _channel.setMethodCallHandler(null);
    }
  }
}
