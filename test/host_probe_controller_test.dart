import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/application/host_probe_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ssh/host_probe_service.dart';
import 'package:netcatty_mobile/infrastructure/storage/vault_repository.dart';
import 'package:netcatty_mobile/presentation/screens/vault_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('HostProbeService & HostProbeController', () {
    test('strips IPv6 brackets, enforces max 6 concurrency, and caches 30s',
        () async {
      var active = 0;
      var maxActive = 0;
      final probedHosts = <String>[];
      final completers = <Completer<void>>[];

      final service = HostProbeService(
        connector: (host, port, timeout) async {
          probedHosts.add('$host:$port');
          active++;
          if (active > maxActive) maxActive = active;
          final c = Completer<void>();
          completers.add(c);
          await c.future;
          active--;
        },
      );

      final ctrl = HostProbeController(
        service,
        maxConcurrent: 6,
        cacheTtl: const Duration(seconds: 30),
      );
      addTearDown(ctrl.dispose);

      final hosts = [
        for (var i = 0; i < 10; i++)
          HostProfile.create(
            id: 'h$i',
            label: 'Host $i',
            hostname: i == 0 ? '[2001:db8::1]' : '192.0.2.${i + 1}',
            username: 'root',
            port: 2222,
          ),
      ];

      final future = ctrl.probeHosts(hosts);
      await Future<void>.delayed(Duration.zero);
      expect(maxActive, 6);
      expect(completers.length, 6);

      // Complete first batch, allowing remaining 4 to start.
      for (final c in completers) {
        c.complete();
      }
      await Future<void>.delayed(Duration.zero);
      for (final c in completers.skip(6)) {
        c.complete();
      }
      await future;

      expect(probedHosts, contains('2001:db8::1:2222'));
      expect(ctrl.state.length, 10);
      expect(
        ctrl.state.values.every((r) => r.status == HostProbeStatus.online),
        isTrue,
      );

      // Cached within 30s: calling without force skips all probes.
      final callsBefore = probedHosts.length;
      await ctrl.probeHosts(hosts);
      expect(probedHosts.length, callsBefore);

      // force: true bypasses the cache.
      final forceFuture = ctrl.probeHosts([hosts.first], force: true);
      await Future<void>.delayed(Duration.zero);
      completers.last.complete();
      await forceFuture;
      expect(probedHosts.length, callsBefore + 1);
    });

    test('marks jump-host, proxy, inherited groupConfig proxy, and unreachable',
        () async {
      final service = HostProbeService(
        connector: (host, port, timeout) async {
          if (host == 'down.example.com') {
            throw const SocketException('Connection refused');
          }
        },
      );

      final jumpHost = HostProfile({
        'id': 'jump',
        'label': 'Via Jump',
        'hostname': '10.0.0.5',
        'username': 'root',
        'hostChain': {
          'hostIds': ['bastion'],
        },
      });
      final groupProxied = HostProfile({
        'id': 'g-proxy',
        'label': 'Group Proxied',
        'hostname': '10.0.0.6',
        'username': 'root',
        'group': 'Internal',
      });
      final downHost = HostProfile.create(
        id: 'down',
        label: 'Down',
        hostname: 'down.example.com',
        username: 'root',
      );
      final groupConfigs = [
        {
          'path': 'Internal',
          'proxyConfig': {
            'type': 'socks5',
            'host': '127.0.0.1',
            'port': 1080,
          },
        },
      ];

      final jumpRes = await service.probeHost(jumpHost);
      expect(jumpRes.status, HostProbeStatus.proxied);
      expect(jumpRes.note, 'jump');

      final groupRes = await service.probeHost(
        groupProxied,
        groupConfigs: groupConfigs,
      );
      expect(groupRes.status, HostProbeStatus.proxied);
      expect(groupRes.note, 'proxy');

      final downRes = await service.probeHost(downHost);
      expect(downRes.status, HostProbeStatus.unreachable);
    });

    test('cancelAll stops queued probes and discards in-flight completions',
        () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      final service = HostProbeService(
        connector: (host, port, timeout) async {
          if (!started.isCompleted) started.complete();
          await gate.future;
        },
      );
      final ctrl = HostProbeController(service, maxConcurrent: 1);
      addTearDown(ctrl.dispose);

      final hosts = [
        HostProfile.create(
          id: 'h1',
          label: 'One',
          hostname: '192.0.2.1',
          username: 'root',
        ),
        HostProfile.create(
          id: 'h2',
          label: 'Two',
          hostname: '192.0.2.2',
          username: 'root',
        ),
      ];

      unawaited(ctrl.probeHosts(hosts));
      await started.future;
      expect(ctrl.state['h1']?.status, HostProbeStatus.probing);

      ctrl.cancelAll();
      expect(ctrl.state.containsKey('h1'), isFalse);

      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.state, isEmpty);
    });
  });

  group('VaultScreen probe UI across views', () {
    for (final viewMode in const ['grid', 'list', 'tree']) {
      testWidgets('renders probe badges cleanly in $viewMode view',
          (tester) async {
        SharedPreferences.setMockInitialValues({
          'netcatty_mobile_settings_v1': jsonEncode(
            AppSettings(
              serverViewMode: viewMode,
              hostProbeEnabled: true,
            ).toJson(),
          ),
          'netcatty_mobile_vault_v1': jsonEncode({
            'hosts': [
              {
                'id': 'h-fast',
                'label': 'Fast Node',
                'hostname': '192.0.2.10',
                'username': 'root',
                'port': 22,
                'group': 'Prod',
              },
              {
                'id': 'h-down',
                'label': 'Down Node',
                'hostname': '192.0.2.11',
                'username': 'root',
                'port': 22,
                'group': 'Prod',
              },
            ],
            'keys': const [],
            'snippets': const [],
            'customGroups': const ['Prod'],
          }),
        });
        final repo = await VaultRepository.open();
        final fakeService = HostProbeService(
          connector: (host, port, timeout) async {
            if (host == '192.0.2.11') {
              throw const SocketException('Timeout');
            }
          },
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              vaultRepositoryProvider.overrideWithValue(repo),
              hostProbeServiceProvider.overrideWithValue(fakeService),
            ],
            child: const MaterialApp(home: Scaffold(body: VaultScreen())),
          ),
        );
        await tester.pumpAndSettle();

        expect(
            find.byKey(const ValueKey('vault-probe-refresh')), findsOneWidget);
        expect(find.byKey(const ValueKey('host-probe-badge-h-fast')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('host-probe-badge-h-down')),
            findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
