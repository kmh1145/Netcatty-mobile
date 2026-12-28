import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/host_probe_controller.dart';
import '../../application/session_controller.dart';
import '../../application/settings_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../domain/services/totp_service.dart';
import '../../infrastructure/ssh/host_auth_resolver.dart';
import '../../infrastructure/ssh/host_connection_info_formatter.dart';
import '../../infrastructure/ssh/host_probe_service.dart';
import '../../application/home_navigation.dart';
import '../../application/host_sorting.dart';
import '../widgets/empty_state.dart';
import '../widgets/host_editor.dart';
import '../theme.dart';
import '../widgets/apple_controls.dart';
import '../widgets/context_menu.dart';
import '../widgets/glass.dart';
import '../widgets/host_system_icon.dart';
import '../widgets/ssh_auth_dialogs.dart';
import '../widgets/ssh_key_deploy_dialog.dart';
import 'notes_screen.dart';

class VaultScreen extends ConsumerStatefulWidget {
  const VaultScreen({super.key});

  @override
  ConsumerState<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends ConsumerState<VaultScreen>
    with WidgetsBindingObserver {
  static const _capsule = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(22)),
    borderSide: BorderSide.none,
  );

  final _search = TextEditingController();
  String? _group;
  late final HostProbeController _probeController;
  ProviderSubscription<int>? _tabSubscription;
  ProviderSubscription<(bool, int)>? _probeSettingsSubscription;
  ProviderSubscription<VaultState>? _vaultSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _probeController = ref.read(hostProbeControllerProvider.notifier);

    _tabSubscription = ref.listenManual<int>(
      homeTabProvider,
      (previous, next) {
        if (next != homeTabIndex) {
          _probeController.cancelAll();
        } else if (ref.read(settingsControllerProvider).hostProbeEnabled) {
          _scheduleProbe();
        }
      },
    );

    _probeSettingsSubscription = ref.listenManual<(bool, int)>(
      settingsControllerProvider.select(
        (s) => (s.hostProbeEnabled, s.hostProbeTimeoutMs),
      ),
      (previous, next) {
        if (!next.$1) {
          _probeController.clear();
        } else {
          _scheduleProbe(force: previous != null && previous.$2 != next.$2);
        }
      },
    );

    _vaultSubscription = ref.listenManual<VaultState>(
      vaultControllerProvider,
      (previous, next) {
        if (ref.read(settingsControllerProvider).hostProbeEnabled &&
            ref.read(homeTabProvider) == homeTabIndex &&
            (next.data?.hosts.isNotEmpty ?? false)) {
          _scheduleProbe();
        }
      },
    );

    if (ref.read(settingsControllerProvider).hostProbeEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scheduleProbe();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _probeController.cancelAll();
    } else if (state == AppLifecycleState.resumed &&
        ref.read(homeTabProvider) == homeTabIndex &&
        ref.read(settingsControllerProvider).hostProbeEnabled) {
      _scheduleProbe();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabSubscription?.close();
    _probeSettingsSubscription?.close();
    _vaultSubscription?.close();
    _probeController.cancelAll();
    _search.dispose();
    super.dispose();
  }

  void _scheduleProbe({bool force = false}) {
    if (!mounted) return;
    if (ref.read(homeTabProvider) != homeTabIndex) return;
    final vault = ref.read(vaultControllerProvider).data;
    if (vault == null || vault.hosts.isEmpty) return;
    final settings = ref.read(settingsControllerProvider);
    unawaited(
      _probeController.probeHosts(
        vault.hosts,
        groupConfigs: vaultGroupConfigsOf(vault),
        proxyProfiles: vault.proxyProfiles,
        keys: vault.keys,
        timeout: Duration(milliseconds: settings.hostProbeTimeoutMs),
        force: force,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(vaultControllerProvider);
    final settings = ref.watch(
      settingsControllerProvider.select(
        (value) => (
          serverViewMode: value.serverViewMode,
          hostSortMode: value.hostSortMode,
          hostOrder: value.hostOrder,
          hostProbeEnabled: value.hostProbeEnabled,
          language: value.language,
        ),
      ),
    );
    final connectedHostIds = ref
        .watch(
          sessionControllerProvider.select(
            (value) => {
              for (final session in value.sessions)
                if (session.connected) session.host.id,
            }.join('\n'),
          ),
        )
        .split('\n')
        .toSet();
    final viewMode = settings.serverViewMode;
    final vault = state.data;
    final controller = ref.read(vaultControllerProvider.notifier);
    final vaultLoadError = state.error != null && vault == null;
    final groups = vault?.customGroups ?? const <String>[];
    final selectedGroup = groups.contains(_group) ? _group : null;
    if (_group != null && selectedGroup == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _group != null && !groups.contains(_group)) {
          setState(() => _group = null);
        }
      });
    }
    final filtered = (vault?.hosts ?? const <HostProfile>[]).where((host) {
      final query = _search.text.trim().toLowerCase();
      final matchesQuery = query.isEmpty ||
          host.label.toLowerCase().contains(query) ||
          host.hostname.toLowerCase().contains(query) ||
          host.username.toLowerCase().contains(query) ||
          '${host.hostname}:${host.port}'.toLowerCase().contains(query) ||
          host.tags.any((tag) => tag.toLowerCase().contains(query));
      final hostGroup = host.group?.trim() ?? '';
      final matchesGroup = selectedGroup == null ||
          hostGroup == selectedGroup ||
          hostGroup.startsWith('$selectedGroup/');
      return matchesQuery && matchesGroup;
    });
    final hosts = sortHosts(
      filtered,
      mode: settings.hostSortMode,
      manualOrder: settings.hostOrder,
    );

    // Lists scroll under the floating tab bar and stop just above it.
    final listBottom = MediaQuery.paddingOf(context).bottom + 12;
    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
            child: Row(
              children: [
                Icon(Icons.pets, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 10),
                LText(
                  'Netcatty',
                  // Serif wordmark, like the "Claude" title in Claude's app.
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontFamily: NetcattyTheme.displayFont,
                        fontSize: 26,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.3,
                      ),
                ),
                const Spacer(),
                if (settings.hostProbeEnabled) ...[
                  GlassIconButton(
                    key: const ValueKey('vault-probe-refresh'),
                    tooltip: localized('探测延迟'),
                    onPressed: () => _scheduleProbe(force: true),
                    icon: const Icon(Icons.network_ping),
                  ),
                  const SizedBox(width: 10),
                ],
                ApplePopupMenuButton<String>(
                  key: const ValueKey('vault-view-menu'),
                  tooltip: localized('服务器视图'),
                  onSelected: (value) {
                    final notifier =
                        ref.read(settingsControllerProvider.notifier);
                    if (value == 'reorder') {
                      _reorderHosts();
                    } else if (value == 'notes') {
                      Navigator.of(context).push<void>(
                        MaterialPageRoute(builder: (_) => const NotesScreen()),
                      );
                    } else if (value == 'probe') {
                      _scheduleProbe(force: true);
                    } else if (value.startsWith('sort:')) {
                      final currentSettings =
                          ref.read(settingsControllerProvider);
                      notifier.update(
                        currentSettings.copyWith(
                          hostSortMode: value.substring(5),
                        ),
                      );
                    } else {
                      final currentSettings =
                          ref.read(settingsControllerProvider);
                      notifier.update(
                        currentSettings.copyWith(serverViewMode: value),
                      );
                    }
                  },
                  itemBuilder: (_) => [
                    for (final (label, mode, icon) in const [
                      ('网格视图', 'grid', Icons.grid_view_outlined),
                      ('列表视图', 'list', Icons.view_list_outlined),
                      ('树形视图', 'tree', Icons.account_tree_outlined),
                    ])
                      AppleMenuEntry(
                        value: mode,
                        label: label,
                        icon: icon,
                        checked: viewMode == mode,
                      ),
                    for (final (index, item) in const [
                      ('按名称排序', 'name', Icons.sort_by_alpha),
                      ('按最近连接排序', 'recent', Icons.history),
                      ('自定义顺序', 'manual', Icons.low_priority),
                    ].indexed)
                      AppleMenuEntry(
                        value: 'sort:${item.$2}',
                        label: item.$1,
                        icon: item.$3,
                        checked: settings.hostSortMode == item.$2,
                        startsSection: index == 0,
                      ),
                    const AppleMenuEntry(
                      key: ValueKey('vault-reorder'),
                      value: 'reorder',
                      label: '调整顺序…',
                      icon: Icons.swap_vert,
                      startsSection: true,
                    ),
                    const AppleMenuEntry(
                      key: ValueKey('vault-probe-menu-item'),
                      value: 'probe',
                      label: '刷新在线状态',
                      icon: Icons.network_ping,
                    ),
                    const AppleMenuEntry(
                      key: ValueKey('vault-notes-menu-item'),
                      value: 'notes',
                      label: '笔记',
                      icon: Icons.description_outlined,
                      startsSection: true,
                    ),
                  ],
                  // The menu button handles the tap; the glass button is
                  // only the visual (its own onPressed stays null).
                  child: GlassIconButton(
                    icon: Icon(switch (viewMode) {
                      'list' => Icons.view_list_outlined,
                      'tree' => Icons.account_tree_outlined,
                      _ => Icons.grid_view_outlined,
                    }),
                  ),
                ),
                const SizedBox(width: 10),
                GlassIconButton(
                  key: const ValueKey('vault-add-host'),
                  tooltip: localized('添加主机'),
                  onPressed: vaultLoadError ? null : () => _editHost(),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: LInputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '搜索主机、地址或标签',
                isDense: true,
                filled: true,
                fillColor: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.055),
                border: _capsule,
                enabledBorder: _capsule,
                focusedBorder: _capsule.copyWith(
                  borderSide: BorderSide(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.6),
                  ),
                ),
              ),
            ),
          ),
          if (groups.isNotEmpty)
            SizedBox(
              height: 48,
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                scrollDirection: Axis.horizontal,
                children: [
                  _VaultGroupChip(
                    key: const ValueKey('vault-group-chip-all'),
                    label: '全部',
                    selected: selectedGroup == null,
                    onSelected: () => setState(() => _group = null),
                  ),
                  const SizedBox(width: 8),
                  for (final group in groups) ...[
                    _VaultGroupChip(
                      key: ValueKey('vault-group-chip-$group'),
                      label: group,
                      selected: selectedGroup == group,
                      onSelected: () => setState(() => _group = group),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
          Expanded(
            child: state.loading && vault == null
                ? const Center(child: CircularProgressIndicator())
                : vaultLoadError
                    ? EmptyState(
                        icon: Icons.error_outline,
                        title: '无法读取保险库',
                        subtitle: '本地保险库数据可能已损坏，已暂停写入以防覆盖原有数据。',
                        action: Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              key: const ValueKey('vault-retry-load'),
                              onPressed: () => controller.load(),
                              icon: const Icon(Icons.refresh),
                              label: const LText('重试读取'),
                            ),
                            if (controller.hasBackup)
                              OutlinedButton.icon(
                                key: const ValueKey('vault-restore-backup'),
                                onPressed: () => controller.restoreFromBackup(),
                                icon: const Icon(Icons.restore),
                                label: const LText('从备份恢复'),
                              ),
                          ],
                        ),
                      )
                    : hosts.isEmpty
                        ? EmptyState(
                            icon: Icons.dns_outlined,
                            title: '还没有服务器',
                            subtitle: '添加 SSH 或 Telnet 连接，云同步后也会出现在这里。',
                            action: ApplePress(
                              child: FilledButton.icon(
                                onPressed: () => _editHost(),
                                icon: const Icon(Icons.add),
                                label: const LText('添加主机'),
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: () async {
                              await ref
                                  .read(vaultControllerProvider.notifier)
                                  .load();
                              if (settings.hostProbeEnabled) {
                                _scheduleProbe(force: true);
                              }
                            },
                            child: switch (viewMode) {
                              'grid' => GridView.builder(
                                  padding: EdgeInsets.fromLTRB(
                                      12, 8, 12, listBottom),
                                  gridDelegate:
                                      SliverGridDelegateWithMaxCrossAxisExtent(
                                    maxCrossAxisExtent: 230,
                                    mainAxisExtent: _HostCard.extent(
                                      context,
                                      withGroup: hosts.any(
                                        (host) =>
                                            host.group?.isNotEmpty == true,
                                      ),
                                    ),
                                    crossAxisSpacing: 8,
                                    mainAxisSpacing: 8,
                                  ),
                                  itemCount: hosts.length,
                                  itemBuilder: (_, index) => _HostCard(
                                    host: hosts[index],
                                    connected: connectedHostIds
                                        .contains(hosts[index].id),
                                    onTap: () => _onHostTap(hosts[index]),
                                    onLongPress: (item) =>
                                        _onHostLongPress(hosts[index], item),
                                    onEdit: () => _editHost(hosts[index]),
                                  ),
                                ),
                              'tree' => _HostTree(
                                  hosts: hosts,
                                  bottomPadding: listBottom,
                                  connectedHostIds: connectedHostIds,
                                  onTap: _onHostTap,
                                  onLongPress: _onHostLongPress,
                                  onEdit: _editHost,
                                ),
                              _ => ListView.separated(
                                  padding: EdgeInsets.fromLTRB(
                                      12, 8, 12, listBottom),
                                  itemCount: hosts.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 6),
                                  itemBuilder: (_, index) => _HostTile(
                                    host: hosts[index],
                                    connected: connectedHostIds
                                        .contains(hosts[index].id),
                                    onTap: () => _onHostTap(hosts[index]),
                                    onLongPress: (item) =>
                                        _onHostLongPress(hosts[index], item),
                                    onEdit: () => _editHost(hosts[index]),
                                  ),
                                ),
                            },
                          ),
          ),
        ],
      ),
    );
  }

  Future<void> _reorderHosts() async {
    final vault = await ref.read(vaultControllerProvider.notifier).ready();
    if (!mounted) return;
    final settings = ref.read(settingsControllerProvider);
    final working = sortHosts(
      vault.hosts,
      mode: settings.hostSortMode,
      manualOrder: settings.hostOrder,
    );
    final order = await showAppleBottomSheet<List<String>>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SizedBox(
          height: MediaQuery.sizeOf(context).height * .85,
          child: Column(
            children: [
              ListTile(
                title: const LText('调整服务器顺序'),
                subtitle: const LText('按住右侧手柄拖动；保存后改为自定义顺序'),
                trailing: TextButton(
                  onPressed: () => setSheetState(
                    () => working.sort(
                      (a, b) => a.label
                          .toLowerCase()
                          .compareTo(b.label.toLowerCase()),
                    ),
                  ),
                  child: const LText('按名称重排'),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: working.length,
                  onReorderItem: (oldIndex, newIndex) => setSheetState(() {
                    final host = working.removeAt(oldIndex);
                    working.insert(newIndex, host);
                  }),
                  itemBuilder: (context, index) {
                    final host = working[index];
                    return ListTile(
                      key: ValueKey('reorder-${host.id}'),
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: HostSystemIcon(host: host, size: 30),
                      title: LText(host.label),
                      subtitle: LText(host.hostname),
                      trailing: ReorderableDragStartListener(
                        index: index,
                        child: const Padding(
                          padding: EdgeInsets.all(8),
                          child: Icon(Icons.drag_handle),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('reorder-save'),
                    onPressed: () => Navigator.pop(
                      context,
                      [for (final host in working) host.id],
                    ),
                    child: const LText('保存顺序'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (order == null || !mounted) return;
    final latest = ref.read(settingsControllerProvider);
    await ref.read(settingsControllerProvider.notifier).update(
          latest.copyWith(hostSortMode: 'manual', hostOrder: order),
        );
  }

  DateTime? _lastDirectConnect;

  void _onHostTap(HostProfile host) {
    if (!ref.read(settingsControllerProvider).hostTapConnects) {
      _showHostDetails(host);
      return;
    }
    // Ignore an accidental double tap opening two sessions.
    final now = DateTime.now();
    final last = _lastDirectConnect;
    if (last != null && now.difference(last) < const Duration(seconds: 1)) {
      return;
    }
    _lastDirectConnect = now;
    _connect(host);
  }

  Future<void> _onHostLongPress(HostProfile host, BuildContext item) async {
    HapticFeedback.mediumImpact();
    final connected = ref
        .read(sessionControllerProvider)
        .sessions
        .any((session) => session.connected && session.host.id == host.id);
    final action = await showContextMenu<_HostMenu>(
      context: context,
      anchor: globalRectOf(item),
      preview: _HostPreview(host: host, connected: connected),
      actions: [
        const ContextMenuAction(
          value: _HostMenu.connect,
          label: '连接',
          icon: Icons.terminal,
        ),
        if (host.protocol == HostProtocol.ssh)
          const ContextMenuAction(
            value: _HostMenu.deployKey,
            label: '部署公钥',
            icon: Icons.vpn_key_outlined,
          ),
        if (host.totpUri?.isNotEmpty == true)
          const ContextMenuAction(
            value: _HostMenu.copyTotp,
            label: '复制 TOTP 验证码',
            icon: Icons.security_outlined,
          ),
        const ContextMenuAction(
          value: _HostMenu.copyIp,
          label: '复制 IP',
          icon: Icons.copy_rounded,
        ),
        const ContextMenuAction(
          value: _HostMenu.copyConnectionInfo,
          label: '复制连接信息',
          icon: Icons.assignment_outlined,
        ),
        const ContextMenuAction(
          value: _HostMenu.details,
          label: '查看详情',
          icon: Icons.info_outline,
        ),
        const ContextMenuAction(
          value: _HostMenu.edit,
          label: '编辑',
          icon: Icons.edit_outlined,
        ),
        const ContextMenuAction(
          value: _HostMenu.delete,
          label: '删除',
          icon: Icons.delete_outline,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _HostMenu.connect:
        _connect(host);
      case _HostMenu.deployKey:
        showDeployPublicKeyDialog(
          context: context,
          ref: ref,
          initialHost: host,
        );
      case _HostMenu.copyTotp:
        _copyHostTotp(host);
      case _HostMenu.copyIp:
        _copyHostIp(host);
      case _HostMenu.copyConnectionInfo:
        await _copyHostConnectionInfo(host);
      case _HostMenu.details:
        _showHostDetails(host);
      case _HostMenu.edit:
        _editHost(host);
      case _HostMenu.delete:
        _confirmDeleteHost(host);
    }
  }

  void _copyHostTotp(HostProfile host) {
    final uri = host.totpUri;
    if (uri == null || uri.isEmpty) return;
    try {
      final result = TotpEngine.generateNow(TotpEngine.parseInput(uri));
      Clipboard.setData(ClipboardData(text: result.code));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: LText(
            '已复制 TOTP 验证码（剩余 ${result.secondsRemaining} 秒）',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    } on FormatException catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: LText('TOTP 密钥无效：${e.message}')),
      );
    }
  }

  void _copyHostIp(HostProfile host) {
    Clipboard.setData(ClipboardData(text: host.hostname));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: LText('已复制 IP'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _copyHostConnectionInfo(HostProfile host) async {
    final vault = await ref.read(vaultControllerProvider.notifier).ready();
    final info = formatHostConnectionInfoForAgent(host, vault);
    await Clipboard.setData(ClipboardData(text: info));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: LText('已复制服务器连接信息（不含私钥内容）'),
        duration: Duration(seconds: 3),
      ),
    );
  }

  Future<void> _connect(HostProfile host) async {
    ref.read(homeTabProvider.notifier).state = 1;
    try {
      await ref.read(sessionControllerProvider.notifier).connect(
        host,
        _verifyHostKey,
        keyboardInteractive: (name, instruction, prompts) {
          final vault = ref.read(vaultControllerProvider).data;
          final latestHost = vault?.hosts.firstWhere(
                (value) => value.id == host.id,
                orElse: () => host,
              ) ??
              host;
          final effectiveTotpUri = vault == null
              ? latestHost.totpUri
              : resolveHostAuth(
                  latestHost,
                  identities: vaultIdentitiesOf(vault),
                  groupConfigs: vaultGroupConfigsOf(vault),
                  proxyProfiles: vault.proxyProfiles,
                  keys: vault.keys,
                ).totpUri;
          return _promptKeyboardInteractive(
            name,
            instruction,
            prompts,
            totpUri: effectiveTotpUri,
          );
        },
        requestPassphrase: _promptKeyPassphrase,
      );
      // No "connected" snackbar: it covered the terminal toolbar for four
      // seconds, and the tab and host list already show the connection.
      await _savePendingPassphrases();
    } catch (error) {
      _passphrasesToSave.clear();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: LText('连接失败：$error')));
      }
    }
  }

  /// True while a host details dialog or editor is opening or open. The first
  /// tap waits for the keychain, and a second tap in that window used to
  /// stack a second dialog on top of the first.
  bool _hostDialogBusy = false;

  Future<void> _showHostDetails(HostProfile host) async {
    if (_hostDialogBusy) return;
    _hostDialogBusy = true;
    final ({_HostAction action, HostProfile host})? picked;
    try {
      picked = await _pickHostAction(host);
    } finally {
      _hostDialogBusy = false;
    }
    if (!mounted || picked == null) return;
    switch (picked.action) {
      case _HostAction.edit:
        await _editHost(picked.host);
      case _HostAction.connect:
        await _connect(picked.host);
    }
  }

  Future<({_HostAction action, HostProfile host})?> _pickHostAction(
    HostProfile host,
  ) async {
    final vault = await ref.read(vaultControllerProvider.notifier).ready();
    host = vault.hosts.firstWhere(
      (value) => value.id == host.id,
      orElse: () => host,
    );
    if (!mounted) return null;
    final resolved = resolveHostAuth(
      host,
      identities: vaultIdentitiesOf(vault),
      groupConfigs: vaultGroupConfigsOf(vault),
      proxyProfiles: vault.proxyProfiles,
      keys: vault.keys,
    );
    final key = vault.keys.cast<SshKeyProfile?>().firstWhere(
          (value) => value?.id == resolved.identityFileId,
          orElse: () => null,
        );
    final jumps = host.hostChainIds
        .map((id) => vault.hosts.cast<HostProfile?>().firstWhere(
              (value) => value?.id == id,
              orElse: () => null,
            ))
        .whereType<HostProfile>()
        .toList();
    final profile = vault.proxyProfiles.cast<ProxyProfile?>().firstWhere(
          (value) => value?.id == host.proxyProfileId,
          orElse: () => null,
        );
    final proxy = profile?.config ?? host.proxyConfig;
    final action = await showAppleDialog<_HostAction>(
      context: context,
      builder: (context) => AppleAlertDialog(
        icon: HostSystemIcon(host: host, size: 52),
        title: LText(host.label, textAlign: TextAlign.center),
        maxWidth: 420,
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DetailRow(
                icon: Icons.link,
                label: '连接地址',
                value:
                    '${host.protocol.name.toUpperCase()}  ${resolved.username}@${host.hostname}:${resolved.effectiveHost.port}',
              ),
              if (host.systemInfo != null)
                _DetailRow(
                  icon: Icons.memory_outlined,
                  label: '系统',
                  value: [
                    host.systemInfo!.prettyName,
                    if (host.systemInfo!.kernel.isNotEmpty)
                      host.systemInfo!.kernel,
                    if (host.systemInfo!.cores > 0)
                      '${host.systemInfo!.cores} 核',
                  ].join(' · '),
                ),
              _DetailRow(
                icon: Icons.key_outlined,
                label: '认证',
                value: key == null
                    ? (resolved.password?.isNotEmpty == true
                        ? '密码'
                        : '自动 / 交互式')
                    : (key.privateKey.trim().isEmpty
                        ? '私钥 · ${key.label}（无私钥内容）'
                        : '私钥 · ${key.label}'),
              ),
              if (jumps.isNotEmpty)
                _DetailRow(
                  icon: Icons.alt_route,
                  label: '跳板机',
                  value: jumps.map((value) => value.label).join(' → '),
                ),
              if (proxy != null)
                _DetailRow(
                  icon: Icons.public,
                  label: '代理',
                  value:
                      '${proxy.type.name.toUpperCase()} · ${proxy.host}:${proxy.port}',
                ),
              if (host.group?.isNotEmpty == true)
                _DetailRow(
                  icon: Icons.folder_outlined,
                  label: '分组',
                  value: host.group!,
                ),
              if (host.tags.isNotEmpty)
                _DetailRow(
                  icon: Icons.sell_outlined,
                  label: '标签',
                  value: host.tags.join('、'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            key: const ValueKey('host-copy-ip'),
            onPressed: () {
              Navigator.pop(context);
              _copyHostIp(host);
            },
            icon: const Icon(Icons.copy_rounded),
            label: const LText('复制 IP'),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, _HostAction.edit),
            icon: const Icon(Icons.edit_outlined),
            label: const LText('编辑'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, _HostAction.connect),
            icon: const Icon(Icons.terminal),
            label: const LText('连接'),
          ),
        ],
      ),
    );
    if (action == null) return null;
    return (action: action, host: host);
  }

  Future<bool> _verifyHostKey(
    HostProfile host,
    String algorithm,
    String fingerprint,
  ) =>
      verifyHostKeyWithVault(
        context: context,
        ref: ref,
        host: host,
        algorithm: algorithm,
        fingerprint: fingerprint,
      );

  Future<List<String>?> _promptKeyboardInteractive(
    String name,
    String instruction,
    List<({bool echo, String text})> prompts, {
    String? totpUri,
  }) =>
      promptKeyboardInteractiveDialog(
        context: context,
        name: name,
        instruction: instruction,
        prompts: prompts,
        generateTotp: totpUri?.isNotEmpty == true
            ? () => TotpEngine.currentCodeFromInput(totpUri)
            : null,
      );

  /// Passphrases the user asked to remember. They are written to the vault
  /// only after the connection succeeded, so a mistyped one is never saved.
  final _passphrasesToSave = <String, String>{};

  Future<String?> _promptKeyPassphrase(
    SshKeyProfile key, {
    required bool retry,
  }) =>
      promptKeyPassphraseDialog(
        context: context,
        key: key,
        retry: retry,
        onSubmitted: (value, remember) {
          if (remember) {
            _passphrasesToSave[key.id] = value;
          } else {
            _passphrasesToSave.remove(key.id);
          }
        },
      );

  Future<void> _savePendingPassphrases() async {
    if (_passphrasesToSave.isEmpty) return;
    final pending = Map<String, String>.of(_passphrasesToSave);
    _passphrasesToSave.clear();
    await ref
        .read(vaultControllerProvider.notifier)
        .saveKeyPassphrases(pending);
  }

  Future<void> _editHost([HostProfile? host]) async {
    if (_hostDialogBusy) return;
    _hostDialogBusy = true;
    try {
      await _openHostEditor(host);
    } finally {
      _hostDialogBusy = false;
    }
  }

  Future<void> _openHostEditor(HostProfile? host) async {
    final vault = await ref.read(vaultControllerProvider.notifier).ready();
    var resolvedHost = host;
    if (host != null) {
      resolvedHost = vault.hosts.firstWhere(
        (value) => value.id == host.id,
        orElse: () => host,
      );
    }
    if (!mounted) return;
    final result = await showAppleBottomSheet<HostProfile>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => HostEditor(
        host: resolvedHost,
        onDelete: resolvedHost == null
            ? null
            : () => _confirmDeleteHost(resolvedHost!),
      ),
    );
    if (result != null) {
      await ref.read(vaultControllerProvider.notifier).upsertHost(result);
    }
  }

  Future<bool> _confirmDeleteHost(HostProfile host) async {
    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (context) => AppleAlertDialog(
            icon: const Icon(Icons.delete_outline),
            title: const LText('删除服务器？'),
            destructive: true,
            content: LText('将从保险库中删除“${host.label}”，此操作可通过云同步传播到其他设备。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LText('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return false;
    await ref.read(vaultControllerProvider.notifier).deleteHost(host.id);
    return true;
  }
}

class _VaultGroupChip extends StatelessWidget {
  const _VaultGroupChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 36,
        child: ChoiceChip(
          selected: selected,
          showCheckmark: false,
          onSelected: (_) => onSelected(),
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
          padding: EdgeInsets.zero,
          labelPadding: const EdgeInsets.symmetric(horizontal: 8),
          label: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 52, minHeight: 28),
            child: Center(
              child: LText(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
      );
}

class _HostTree extends StatelessWidget {
  const _HostTree({
    required this.hosts,
    required this.onTap,
    required this.onLongPress,
    required this.onEdit,
    this.connectedHostIds = const {},
    this.bottomPadding = 12,
  });

  final double bottomPadding;
  final List<HostProfile> hosts;
  final Set<String> connectedHostIds;
  final ValueChanged<HostProfile> onTap;
  final void Function(HostProfile host, BuildContext item) onLongPress;
  final ValueChanged<HostProfile> onEdit;

  @override
  Widget build(BuildContext context) {
    final grouped = <String, List<HostProfile>>{};
    for (final host in hosts) {
      grouped
          .putIfAbsent(
              host.group?.trim().isNotEmpty == true
                  ? host.group!.trim()
                  : '未分组',
              () => <HostProfile>[])
          .add(host);
    }
    final groups = grouped.keys.toList()
      ..sort((a, b) {
        if (a == '未分组') return 1;
        if (b == '未分组') return -1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(12, 8, 12, bottomPadding),
      itemCount: groups.length,
      itemBuilder: (context, index) {
        final group = groups[index];
        final children = grouped[group]!;
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            initiallyExpanded: true,
            leading: Icon(
              group == '未分组'
                  ? Icons.folder_open_outlined
                  : Icons.folder_outlined,
              color: Theme.of(context).colorScheme.primary,
            ),
            title: LText(group),
            subtitle: LText('${children.length} 台服务器'),
            children: [
              for (final host in children)
                Builder(
                  builder: (item) => ListTile(
                    dense: true,
                    visualDensity: const VisualDensity(vertical: -2),
                    contentPadding: const EdgeInsets.only(left: 20, right: 4),
                    onTap: () => onTap(host),
                    onLongPress: () => onLongPress(host, item),
                    leading: _HostIcon(
                      host: host,
                      size: 34,
                      connected: connectedHostIds.contains(host.id),
                    ),
                    title: LText(host.label),
                    subtitle:
                        LText('${host.username}@${host.hostname}:${host.port}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _HostProbeBadge(hostId: host.id),
                        IconButton(
                          tooltip: localized('编辑'),
                          onPressed: () => onEdit(host),
                          icon: const Icon(Icons.more_vert),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Host icon with a green dot while a terminal session to it is open.
class _HostIcon extends StatelessWidget {
  const _HostIcon({
    required this.host,
    required this.size,
    required this.connected,
  });
  final HostProfile host;
  final double size;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final icon = HostSystemIcon(host: host, size: size);
    if (!connected) return icon;
    final dot = size * 0.28;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        icon,
        Positioned(
          right: -dot * 0.2,
          bottom: -dot * 0.2,
          child: Tooltip(
            message: localized('已连接'),
            child: Container(
              key: ValueKey('host-connected-${host.id}'),
              width: dot,
              height: dot,
              decoration: BoxDecoration(
                color: const Color(0xff2fb344),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).colorScheme.surface,
                  width: 2,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HostCard extends StatelessWidget {
  const _HostCard({
    required this.host,
    required this.onTap,
    required this.onLongPress,
    required this.onEdit,
    this.connected = false,
  });
  final HostProfile host;
  final bool connected;
  final VoidCallback onTap;

  /// Receives the item's context, to anchor the context menu.
  final ValueChanged<BuildContext> onLongPress;
  final VoidCallback onEdit;

  /// Card height: icon row + name + address (+ group), scaled with the
  /// system text size so large accessibility fonts do not overflow.
  static double extent(BuildContext context, {required bool withGroup}) {
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return 58 + (withGroup ? 54 : 38) * textScale;
  }

  @override
  // The press highlight follows the card's rounded corners via the ink
  // shape, so the card itself needs no clip layer.
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          onLongPress: () => onLongPress(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _HostIcon(host: host, size: 32, connected: connected),
                    Flexible(
                      child: _HostProbeBadge(
                        hostId: host.id,
                        leadingSpacing: 6,
                      ),
                    ),
                    const Spacer(),
                    if (host.pinned) const Icon(Icons.push_pin, size: 14),
                    IconButton(
                      onPressed: onEdit,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints.tightFor(width: 32, height: 32),
                      style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      iconSize: 20,
                      icon: const Icon(Icons.more_horiz),
                    ),
                  ],
                ),
                const Spacer(),
                LText(
                  host.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 15),
                ),
                const SizedBox(height: 2),
                LText(
                  '${host.username}@${host.hostname}:${host.port}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (host.group?.isNotEmpty == true)
                  LText(
                    host.group!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
}

class _HostTile extends StatelessWidget {
  const _HostTile({
    required this.host,
    required this.onTap,
    required this.onLongPress,
    required this.onEdit,
    this.connected = false,
  });
  final HostProfile host;
  final bool connected;
  final VoidCallback onTap;

  /// Receives the item's context, to anchor the context menu.
  final ValueChanged<BuildContext> onLongPress;
  final VoidCallback onEdit;
  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          // Without a shape the press highlight was a square band that stuck
          // out past the card's rounded corners.
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
          dense: true,
          visualDensity: const VisualDensity(vertical: -2),
          contentPadding: const EdgeInsets.only(left: 12, right: 4),
          onTap: onTap,
          onLongPress: () => onLongPress(context),
          leading: _HostIcon(host: host, size: 36, connected: connected),
          title: LText(
            host.label,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          subtitle: LText('${host.username}@${host.hostname}:${host.port}'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _HostProbeBadge(hostId: host.id),
              IconButton(
                onPressed: onEdit,
                icon: const Icon(Icons.more_vert),
              ),
            ],
          ),
        ),
      );
}

class _HostProbeBadge extends ConsumerWidget {
  const _HostProbeBadge({
    required this.hostId,
    this.leadingSpacing = 0,
  });

  final String hostId;
  final double leadingSpacing;

  static String _proxiedNoteLabel(String? note) {
    if (note == 'jump') {
      return '跳板';
    }
    if (note == 'mosh') {
      return 'Mosh';
    }
    return '代理';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(
      hostProbeControllerProvider.select((results) => results[hostId]),
    );
    if (result == null || result.status == HostProbeStatus.idle) {
      return const SizedBox.shrink();
    }
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final (Color color, String label) = switch (result.status) {
      HostProbeStatus.online => () {
          final ms = result.latencyMs ?? 0;
          final c = ms < 80
              ? const Color(0xff2fb344)
              : ms <= 200
                  ? const Color(0xffe6a23c)
                  : const Color(0xfff97316);
          return (c, '${ms}ms');
        }(),
      HostProbeStatus.unreachable => (const Color(0xffef4444), localized('离线')),
      HostProbeStatus.proxied => (
          muted,
          localized(_proxiedNoteLabel(result.note)),
        ),
      HostProbeStatus.probing => (muted, '…'),
      HostProbeStatus.idle => (muted, ''),
    };
    final badge = Container(
      key: ValueKey('host-probe-badge-$hostId'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
    if (leadingSpacing > 0) {
      return Padding(
        padding: EdgeInsets.only(left: leadingSpacing),
        child: badge,
      );
    }
    return badge;
  }
}

enum _HostAction { connect, edit }

enum _HostMenu {
  connect,
  deployKey,
  copyTotp,
  copyIp,
  copyConnectionInfo,
  details,
  edit,
  delete,
}

/// The lifted card shown above the long-press menu.
class _HostPreview extends StatelessWidget {
  const _HostPreview({required this.host, required this.connected});

  final HostProfile host;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final system = host.systemInfo?.prettyName ?? '';
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 16, 14),
        child: Row(
          children: [
            _HostIcon(host: host, size: 46, connected: connected),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  LText(
                    host.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  LText(
                    '${host.username}@${host.hostname}:${host.port}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                  if (system.isNotEmpty)
                    LText(
                      system,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: small,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 19, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 12),
            SizedBox(
              width: 62,
              child: LText(
                label,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Expanded(child: LSelectableText(value)),
          ],
        ),
      );
}
