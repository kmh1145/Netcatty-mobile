import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/host.dart';
import '../infrastructure/ssh/host_probe_service.dart';

final hostProbeServiceProvider = Provider<HostProbeService>(
  (ref) => const HostProbeService(),
);

final hostProbeControllerProvider =
    StateNotifierProvider<HostProbeController, Map<String, HostProbeResult>>(
  (ref) => HostProbeController(ref.watch(hostProbeServiceProvider)),
);

/// Coordinates bounded-concurrency TCP reachability/latency probes with a
/// short-lived cache and immediate cancellation on navigation/background.
class HostProbeController extends StateNotifier<Map<String, HostProbeResult>> {
  HostProbeController(
    this._service, {
    this.maxConcurrent = 6,
    this.cacheTtl = const Duration(seconds: 30),
  }) : super(const {});

  final HostProbeService _service;
  final int maxConcurrent;
  final Duration cacheTtl;

  int _generation = 0;

  Future<void> probeHosts(
    List<HostProfile> hosts, {
    List<Map<String, dynamic>> groupConfigs = const [],
    List<ProxyProfile> proxyProfiles = const [],
    List<SshKeyProfile> keys = const [],
    Duration timeout = const Duration(milliseconds: 2500),
    bool force = false,
  }) async {
    if (hosts.isEmpty) return;
    final now = DateTime.now();
    final queue = Queue<HostProfile>();

    for (final host in hosts) {
      if (host.id.isEmpty) continue;
      final existing = state[host.id];
      if (!force && existing != null) {
        if (existing.status == HostProbeStatus.probing) continue;
        final checkedAt = existing.checkedAt;
        if (checkedAt != null && now.difference(checkedAt) < cacheTtl) {
          continue;
        }
      }
      queue.add(host);
    }

    if (queue.isEmpty) return;

    final token = force ? ++_generation : _generation;
    final nextState = Map<String, HostProbeResult>.of(state);
    if (force) {
      // Clear stale probing markers from superseded runs.
      nextState.removeWhere(
        (_, value) => value.status == HostProbeStatus.probing,
      );
    }
    for (final host in queue) {
      final previous = nextState[host.id];
      nextState[host.id] = HostProbeResult(
        status: HostProbeStatus.probing,
        latencyMs: previous?.latencyMs,
        checkedAt: previous?.checkedAt,
        note: previous?.note,
      );
    }
    state = Map<String, HostProbeResult>.unmodifiable(nextState);

    final workerCount = math.min(maxConcurrent, queue.length);
    Future<void> worker() async {
      while (mounted && token == _generation && queue.isNotEmpty) {
        final host = queue.removeFirst();
        final result = await _service.probeHost(
          host,
          groupConfigs: groupConfigs,
          proxyProfiles: proxyProfiles,
          keys: keys,
          timeout: timeout,
        );
        if (!mounted || token != _generation) return;
        state = Map<String, HostProbeResult>.unmodifiable({
          ...state,
          host.id: result,
        });
      }
    }

    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);
  }

  void cancelAll() {
    _generation++;
    if (!mounted) return;
    final hasProbing =
        state.values.any((value) => value.status == HostProbeStatus.probing);
    if (!hasProbing) return;
    final next = <String, HostProbeResult>{};
    for (final entry in state.entries) {
      if (entry.value.status == HostProbeStatus.probing) {
        if (entry.value.checkedAt != null && entry.value.latencyMs != null) {
          next[entry.key] = HostProbeResult(
            status: HostProbeStatus.online,
            latencyMs: entry.value.latencyMs,
            checkedAt: entry.value.checkedAt,
            note: entry.value.note,
          );
        }
      } else {
        next[entry.key] = entry.value;
      }
    }
    state = Map<String, HostProbeResult>.unmodifiable(next);
  }

  void clear() {
    _generation++;
    if (mounted) state = const {};
  }
}
