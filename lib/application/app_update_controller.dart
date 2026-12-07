import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../infrastructure/http_client_provider.dart';
import '../infrastructure/update_check_service.dart';

final updateCheckServiceProvider = Provider<UpdateCheckService>((ref) {
  final service = UpdateCheckService(client: ref.watch(httpClientProvider));
  ref.onDispose(service.close);
  return service;
});

final currentAppVersionProvider = FutureProvider<String>((ref) async {
  final info = await PackageInfo.fromPlatform();
  return info.version;
});

final updateReleaseLauncherProvider = Provider<Future<bool> Function(Uri)>(
  (ref) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);

/// Deduplicates GitHub Release checks between the cold-launch popup and
/// Settings within the same app process.
class AppUpdateSession {
  Future<UpdateCheckResult>? _pendingOrLast;
  bool? _lastIncludePrerelease;

  Future<UpdateCheckResult> check({
    required Future<String> Function() loadVersion,
    required UpdateCheckService service,
    bool includePrerelease = false,
    bool forceRefresh = false,
  }) {
    final existing = _pendingOrLast;
    if (!forceRefresh &&
        existing != null &&
        _lastIncludePrerelease == includePrerelease) {
      return existing;
    }
    late final Future<UpdateCheckResult> future;
    future = () async {
      final version = await loadVersion();
      return service.check(version, includePrerelease: includePrerelease);
    }();
    _pendingOrLast = future;
    _lastIncludePrerelease = includePrerelease;
    unawaited(
      future.then<void>(
        (_) {},
        onError: (_) {
          if (identical(_pendingOrLast, future)) {
            _pendingOrLast = null;
            _lastIncludePrerelease = null;
          }
        },
      ),
    );
    return future;
  }
}

final appUpdateSessionProvider = Provider<AppUpdateSession>(
  (ref) => AppUpdateSession(),
);

/// Ensures the automatic startup update prompt only runs once per cold launch.
final startupUpdateCheckTriggeredProvider = StateProvider<bool>((ref) => false);
