import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/server_stats.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ssh/server_monitor_service.dart';
import 'package:netcatty_mobile/infrastructure/ssh/sftp_service.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/custom_background.dart';

void main() {
  test('curated themes come in light/dark pairs with terminal palettes', () {
    final light = NetcattyTheme.presets(Brightness.light);
    final dark = NetcattyTheme.presets(Brightness.dark);
    expect(light, hasLength(8));
    expect(light.map((theme) => theme.id), dark.map((theme) => theme.id));
    expect(light.first.id, 'claude');
    for (final theme in [...light, ...dark]) {
      expect(theme.ansi, hasLength(16), reason: theme.id);
    }
    expect(
      NetcattyTheme.resolve(Brightness.dark, 'tokyo-night').name,
      'Tokyo Night',
    );
    // Ids from the old 62-theme catalogue fall back to the Claude theme.
    expect(NetcattyTheme.resolve(Brightness.dark, 'midnight').id, 'claude');
    final built = NetcattyTheme.build(Brightness.light, 'github');
    expect(built.brightness, Brightness.light);
    expect(built.extension<TerminalPalette>()?.ansi, hasLength(16));
    expect(identical(built, NetcattyTheme.build(Brightness.light, 'github')),
        isTrue);
    expect(const AppSettings().uiThemeId, 'claude');
  });

  test('new appearance and server view settings round-trip safely', () {
    final settings = AppSettings.fromJson({
      'themeMode': 'system',
      'uiThemeId': 'catppuccin',
      'serverViewMode': 'tree',
      'terminalSecureKeyboard': true,
      'autoSyncEnabled': true,
      'customBackgroundEnabled': true,
      'customBackgroundPath': '/app/background.jpg',
      'customBackgroundOpacity': 0.65,
      'customBackgroundAlignment': 'bottomRight',
      'customBackgroundScope': 'terminal',
      'language': 'en',
    });
    expect(settings.uiThemeId, 'catppuccin');
    expect(settings.serverViewMode, 'tree');
    expect(settings.terminalSecureKeyboard, isTrue);
    expect(settings.autoSyncEnabled, isTrue);
    expect(settings.customBackgroundEnabled, isTrue);
    expect(settings.customBackgroundPath, '/app/background.jpg');
    expect(settings.customBackgroundOpacity, 0.65);
    expect(settings.customBackgroundAlignment, 'bottomRight');
    expect(settings.customBackgroundScope, 'terminal');
    expect(settings.floatingNavigationBar, isTrue);
    expect(settings.tabAnimation, 'fade');
    expect(settings.liquidGlassMode, 'none');
    expect(settings.language, 'en');
    expect(AppSettings.fromJson({'serverViewMode': 'invalid'}).serverViewMode,
        'grid');
    expect(settings.toJson()['serverViewMode'], 'tree');
    expect(settings.toJson()['terminalSecureKeyboard'], isTrue);
    expect(settings.toJson()['autoSyncEnabled'], isTrue);
    expect(settings.toJson()['customBackgroundPath'], '/app/background.jpg');
    expect(settings.toJson()['customBackgroundScope'], 'terminal');
    expect(settings.toJson()['floatingNavigationBar'], isTrue);
    expect(settings.toJson()['tabAnimation'], 'fade');
    expect(settings.toJson()['liquidGlassMode'], 'none');
    expect(const AppSettings().autoSyncEnabled, isFalse);
    expect(const AppSettings().floatingNavigationBar, isTrue);
    expect(const AppSettings().tabAnimation, 'fade');
    expect(const AppSettings().liquidGlassMode, 'none');

    final customUi = AppSettings.fromJson({
      'floatingNavigationBar': false,
      'tabAnimation': 'slide',
      'liquidGlassMode': 'ultra',
    });
    expect(customUi.floatingNavigationBar, isFalse);
    expect(customUi.tabAnimation, 'slide');
    expect(customUi.liquidGlassMode, 'ultra');
    expect(customUi.toJson()['floatingNavigationBar'], isFalse);
    expect(customUi.toJson()['tabAnimation'], 'slide');
    expect(customUi.toJson()['liquidGlassMode'], 'ultra');
    expect(
      AppSettings.fromJson({
        'tabAnimation': 'invalid',
        'liquidGlassMode': 'invalid',
      }),
      predicate<AppSettings>(
        (value) =>
            value.tabAnimation == 'fade' && value.liquidGlassMode == 'none',
      ),
    );
    expect(
      AppSettings.fromJson({
        'customBackgroundOpacity': 5,
        'customBackgroundAlignment': 'invalid',
      }).customBackgroundOpacity,
      1,
    );
    expect(
      AppSettings.fromJson({
        'customBackgroundAlignment': 'invalid',
      }).customBackgroundAlignment,
      'center',
    );
    expect(resolveCustomBackgroundAlignment('topLeft'), Alignment.topLeft);
    expect(resolveCustomBackgroundAlignment('invalid'), Alignment.center);
    expect(customBackgroundAppliesToTab(settings, 0), isFalse);
    expect(customBackgroundAppliesToTab(settings, 1), isTrue);
    expect(hasGlobalCustomBackground(settings), isFalse);
    final global = settings.copyWith(customBackgroundScope: 'global');
    expect(customBackgroundAppliesToTab(global, 4), isTrue);
    expect(hasGlobalCustomBackground(global), isTrue);
    expect(
      AppSettings.fromJson({
        'customBackgroundScope': 'invalid',
      }).customBackgroundScope,
      'global',
    );
  });

  test('desktop and detected OS names normalize to bundled icon ids', () {
    expect(normalizeDistroId('Ubuntu 24.04 LTS'), 'ubuntu');
    expect(normalizeDistroId('Red Hat Enterprise Linux'), 'redhat');
    expect(normalizeDistroId('Anolis OS / Alibaba Linux'), 'alinux');
    expect(normalizeDistroId('Darwin'), 'macos');
    expect(normalizeDistroId('unknown unix'), 'linux');

    final host = HostProfile({
      'id': 'server-1',
      'hostname': 'example.com',
      'username': 'root',
      'systemInfo': {
        'platform': 'linux',
        'distro': 'rocky',
        'prettyName': 'Rocky Linux 9',
        'hostname': 'prod-1',
        'kernel': '6.8.0',
        'cores': 8,
      },
    });
    expect(host.distro, 'rocky');
    expect(host.systemInfo?.cores, 8);
  });

  test('monitor parser calculates deltas and resource percentages', () {
    final service = ServerMonitorService();
    final first = service.parse(
      _sample(cpu: '1000 700', network: '10000 4000'),
      sampledAt: DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final second = service.parse(
      _sample(cpu: '1200 800', network: '13000 5000'),
      sampledAt: DateTime.fromMillisecondsSinceEpoch(2000),
    );

    expect(first.system.distro, 'ubuntu');
    expect(second.cpuPercent, closeTo(50, 0.01));
    expect(second.memoryPercent, closeTo(50, 0.01));
    expect(second.diskPercent, closeTo(25, 0.01));
    expect(second.networkRxBytesPerSecond, 3000);
    expect(second.networkTxBytesPerSecond, 1000);
    expect(second.loadAverage, [0.25, 0.5, 0.75]);
  });

  test('remote path joining is root-safe', () {
    expect(joinRemotePath('/', 'file.txt'), '/file.txt');
    expect(joinRemotePath('/var/log', 'app.log'), '/var/log/app.log');
  });
}

String _sample({required String cpu, required String network}) => '''
PLATFORM=Linux
DISTRO=ubuntu
PRETTY=Ubuntu 24.04 LTS
HOST=prod-1
KERNEL=6.8.0
CORES=4
CPU=$cpu
MEM=10000 5000
DISK=20000 5000
NET=$network
UPTIME=86461
LOAD=0.25 0.50 0.75
''';
