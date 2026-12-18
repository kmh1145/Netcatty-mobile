import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoRouteTransitionMixin;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../application/app_update_controller.dart';
import '../../application/auto_sync_controller.dart';
import '../../application/home_navigation.dart';
import '../../application/live_activity_controller.dart';
import '../../application/settings_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/settings.dart';
import '../../domain/models/vault.dart';
import '../../infrastructure/autocomplete/command_history_store.dart';
import '../../infrastructure/storage/background_image_service.dart';
import '../../infrastructure/storage/vault_repository.dart';
import '../../infrastructure/storage/vault_export_service.dart';
import '../../infrastructure/http_client_provider.dart';
import '../../infrastructure/sync/cloud_sync_service.dart';
import '../../infrastructure/sync/sync_safety.dart';
import '../../infrastructure/sync/github_auth_service.dart';
import '../../infrastructure/update_check_service.dart';
import '../theme.dart';
import '../localization/localized_widgets.dart';
import '../widgets/appearance_preview.dart';
import '../widgets/apple_controls.dart';
import '../widgets/keychain_sheet.dart';
import '../widgets/custom_background.dart';
import '../widgets/ai_providers_page.dart';
import '../widgets/github_manual_config.dart';
import '../widgets/home_back_scope.dart';
import '../widgets/prism_bridge.dart';
import '../widgets/terminal_highlight_rules_page.dart';
import '../../infrastructure/ai/ai_agent_step.dart';
import '../widgets/ai_approval.dart';

part 'settings_screen_dialogs.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final Future<PackageInfo> _packageInfo;
  final _backgroundImageService = BackgroundImageService();
  Future<UpdateCheckResult>? _updateCheck;
  final endpoint = TextEditingController();
  final username = TextEditingController();
  final providerSecret = TextEditingController();
  final resourceId = TextEditingController();
  final s3Region = TextEditingController(text: 'us-east-1');
  final s3Bucket = TextEditingController();
  final s3AccessKeyId = TextEditingController();
  final s3SessionToken = TextEditingController();
  final s3Prefix = TextEditingController();
  final masterPassword = TextEditingController();
  var provider = SyncProviderType.webdav;
  var s3ForcePathStyle = true;
  var s3AllowInsecure = false;
  var themeMode = 'dark';
  var uiThemeId = 'claude';
  var terminalFontSize = 14.0;
  var sftpSyntaxHighlight = true;
  var terminalSecureKeyboard = false;
  var customBackgroundEnabled = false;
  var customBackgroundPath = '';
  var customBackgroundOpacity = 0.35;
  var customBackgroundAlignment = 'center';
  var customBackgroundScope = 'global';
  var floatingNavigationBar = true;
  var tabAnimation = 'fade';
  var liquidGlassMode = 'none';
  var _persistedBackgroundPath = '';
  var _savingTerminalSecureKeyboard = false;
  var autoSyncEnabled = false;
  var _savingAutoSync = false;
  var language = 'zh-CN';
  var _loaded = false;
  var _busy = false;
  var _checkingSyncVersions = false;
  _SettingsSection? _section;
  var _showHighlightRules = false;
  final _navigatorKey = GlobalKey<NavigatorState>();
  final Set<_SettingsPageRoute<void>> _exitingSectionRoutes = {};
  late final _SettingsRouteObserver _routeObserver = _SettingsRouteObserver(
    onRoutePopped: _handleSectionRoutePopped,
  );
  late final ProviderSubscription<int> _tabSubscription;
  String? _githubUser;
  CloudSyncVersions? _syncVersions;
  Object? _syncVersionsError;

  @override
  void initState() {
    super.initState();
    _packageInfo = PackageInfo.fromPlatform();
    if (ref.read(settingsControllerProvider).autoCheckUpdates) {
      _updateCheck = _checkForUpdates(forceRefresh: false);
    }
    _tabSubscription = ref.listenManual<int>(
      homeTabProvider,
      (previous, next) {
        if (previous == settingsTabIndex && next != settingsTabIndex) {
          _finalizeExitingSections();
        }
      },
    );
    nestedNavigators[settingsTabIndex] = _navigatorKey;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _load();
    }
  }

  @override
  void dispose() {
    if (customBackgroundPath.isNotEmpty &&
        customBackgroundPath != _persistedBackgroundPath) {
      unawaited(_backgroundImageService.remove(customBackgroundPath));
    }
    _tabSubscription.close();
    nestedNavigators.remove(settingsTabIndex);
    endpoint.dispose();
    username.dispose();
    providerSecret.dispose();
    resourceId.dispose();
    s3Region.dispose();
    s3Bucket.dispose();
    s3AccessKeyId.dispose();
    s3SessionToken.dispose();
    s3Prefix.dispose();
    masterPassword.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final repository = ref.read(vaultRepositoryProvider);
    final sync = await repository.loadSyncConnection();
    final settings = await repository.loadSettings();
    endpoint.text = sync?.endpoint ?? '';
    username.text = sync?.username ?? '';
    providerSecret.text = sync?.secret ?? '';
    resourceId.text = sync?.resourceId ?? '';
    s3Region.text =
        sync?.region?.isNotEmpty == true ? sync!.region! : 'us-east-1';
    s3Bucket.text = sync?.bucket ?? '';
    s3AccessKeyId.text = sync?.accessKeyId ?? '';
    s3SessionToken.text = sync?.sessionToken ?? '';
    s3Prefix.text = sync?.prefix ?? '';
    s3ForcePathStyle = sync?.forcePathStyle ?? true;
    s3AllowInsecure = sync?.allowInsecure ?? false;
    masterPassword.text = await repository.readMasterPassword() ?? '';
    autoSyncEnabled = settings.autoSyncEnabled;
    themeMode = settings.themeMode;
    uiThemeId = settings.uiThemeId;
    terminalFontSize = settings.terminalFontSize;
    sftpSyntaxHighlight = settings.sftpSyntaxHighlight;
    terminalSecureKeyboard = settings.terminalSecureKeyboard;
    customBackgroundEnabled = settings.customBackgroundEnabled;
    customBackgroundPath = settings.customBackgroundPath;
    customBackgroundOpacity = settings.customBackgroundOpacity;
    customBackgroundAlignment = settings.customBackgroundAlignment;
    customBackgroundScope = settings.customBackgroundScope;
    floatingNavigationBar = settings.floatingNavigationBar;
    tabAnimation = settings.tabAnimation;
    liquidGlassMode = settings.liquidGlassMode;
    _persistedBackgroundPath = settings.customBackgroundPath;
    language = settings.language;
    _githubUser =
        sync?.type == SyncProviderType.githubGist ? sync?.username : null;
    if (mounted) {
      setState(() => provider = sync?.type ?? SyncProviderType.webdav);
      if ((sync?.type == SyncProviderType.githubGist ||
              sync?.type == SyncProviderType.s3) &&
          sync?.secret?.isNotEmpty == true &&
          masterPassword.text.isNotEmpty) {
        unawaited(_refreshSyncVersions());
      }
    }
  }

  void _scheduleRebuild() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _handleSectionRoutePopped(_SettingsPageRoute<void> route) {
    if (route._page.key == const ValueKey('settings-index')) return;
    _exitingSectionRoutes.add(route);
    _scheduleRebuild();
    unawaited(
      route.completed.whenComplete(() {
        if (_exitingSectionRoutes.remove(route)) {
          _scheduleRebuild();
        }
      }),
    );
  }

  void _finalizeExitingSections() {
    for (final route in _exitingSectionRoutes.toList()) {
      route.finishPopImmediately();
    }
  }

  void _openSection(_SettingsSection section) {
    if (_section != null || _exitingSectionRoutes.isNotEmpty) return;
    setState(() {
      _section = section;
      _showHighlightRules = false;
    });
  }

  void _openHighlightRules() {
    if (_showHighlightRules || _exitingSectionRoutes.isNotEmpty) return;
    setState(() => _showHighlightRules = true);
  }

  @override
  Widget build(BuildContext context) {
    final autoSyncState = ref.watch(autoSyncControllerProvider);
    final isExitingSection = _exitingSectionRoutes.isNotEmpty;
    // Sections open as pages of a nested navigator. The pages are rebuilt
    // from this state, so changes show at once, and iOS swipe-back works.
    // The system Back button is handled by HomeBackScope, which pops this
    // navigator through _navigatorKey.
    return SafeArea(
      // Lists scroll under the floating tab bar.
      bottom: false,
      child: Navigator(
        key: _navigatorKey,
        observers: [_routeObserver],
        pages: [
          _SettingsPage<void>(
            key: const ValueKey('settings-index'),
            child: IgnorePointer(
              ignoring: isExitingSection,
              child: _indexPage(context),
            ),
          ),
          if (_section != null)
            _SettingsPage<void>(
              key: ValueKey('settings-${_section!.name}'),
              child: IgnorePointer(
                ignoring: isExitingSection,
                child: _sectionPage(context, _section!, autoSyncState),
              ),
            ),
          if (_section == _SettingsSection.terminal && _showHighlightRules)
            const _SettingsPage<void>(
              key: ValueKey('settings-highlight-rules'),
              child: TerminalHighlightRulesPage(),
            ),
        ],
        onDidRemovePage: (page) {
          if (!mounted) return;
          if (page.key == const ValueKey('settings-highlight-rules')) {
            if (_showHighlightRules) {
              setState(() => _showHighlightRules = false);
            }
          } else if (_section != null &&
              page.key == ValueKey('settings-${_section!.name}')) {
            setState(() {
              _section = null;
              _showHighlightRules = false;
            });
          }
        },
      ),
    );
  }

  Widget _indexPage(BuildContext context) {
    final settings = ref.watch(settingsControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final themeName =
        NetcattyTheme.resolve(Theme.of(context).brightness, uiThemeId).name;
    return Scaffold(
      appBar: AppBar(title: const LText('设置')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          4,
          16,
          MediaQuery.paddingOf(context).bottom + 20,
        ),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              minTileHeight: 76,
              leading: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.pets, color: scheme.primary),
              ),
              title: const Text(
                'Netcatty Mobile',
                style: TextStyle(
                  fontFamily: NetcattyTheme.displayFont,
                  fontSize: 19,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: FutureBuilder<PackageInfo>(
                future: _packageInfo,
                builder: (context, snapshot) => Text(
                  snapshot.hasData
                      ? 'v${snapshot.data!.version} · GPL-3.0-or-later'
                      : 'GPL-3.0-or-later',
                ),
              ),
            ),
          ),
          _groupLabel('通用'),
          _group([
            _navRow(
              key: const ValueKey('settings-appearance'),
              icon: Icons.palette_outlined,
              title: '外观',
              value: themeName,
              section: _SettingsSection.appearance,
            ),
            _navRow(
              key: const ValueKey('settings-terminal'),
              icon: Icons.terminal,
              title: '终端与连接',
              value: '${terminalFontSize.round()} pt',
              section: _SettingsSection.terminal,
            ),
            if (Platform.isIOS)
              _navRow(
                key: const ValueKey('settings-island'),
                icon: Icons.view_agenda_outlined,
                title: '灵动岛',
                value: settings.liveActivityEnabled ? '开启' : '关闭',
                section: _SettingsSection.island,
              ),
            _navRow(
              key: const ValueKey('settings-language'),
              icon: Icons.translate,
              title: '语言',
              value: _languageLabel(language),
              section: _SettingsSection.language,
            ),
          ]),
          _groupLabel('数据'),
          _group([
            _navRow(
              key: const ValueKey('settings-sync'),
              icon: Icons.cloud_outlined,
              title: '云同步',
              value: switch (provider) {
                SyncProviderType.webdav => 'WebDAV',
                SyncProviderType.githubGist => 'GitHub',
                SyncProviderType.s3 => 'S3',
              },
              section: _SettingsSection.sync,
            ),
            _navRow(
              icon: Icons.key_outlined,
              title: 'SSH 密钥库',
              onTap: () => showAppleBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                useSafeArea: true,
                builder: (_) => const KeychainSheet(),
              ),
            ),
            _navRow(
              icon: Icons.file_upload_outlined,
              title: '导入 Netcatty JSON',
              onTap: _import,
            ),
            _navRow(
              icon: Icons.file_download_outlined,
              title: '导出保险库 JSON',
              subtitle: '导出包含凭据，请妥善保存',
              onTap: _export,
            ),
          ]),
          _groupLabel('Catty Agent'),
          _group([
            _navRow(
              key: const ValueKey('settings-agent'),
              icon: Icons.shield_outlined,
              title: '执行权限',
              value: AiApprovalMode.fromId(settings.aiApprovalMode).label,
              section: _SettingsSection.agent,
            ),
            _navRow(
              icon: Icons.auto_awesome_outlined,
              title: '管理多个 AI 服务商',
              onTap: _openAiProviders,
            ),
          ]),
          _groupLabel('关于'),
          _group([
            _updateCheckTile(),
            AppleSwitchListTile(
              key: const ValueKey('settings-auto-check-updates'),
              secondary: const Icon(Icons.update_outlined, size: 22),
              title: const LText('自动检查更新'),
              subtitle: const LText('启动应用时检查 GitHub 最新 Release'),
              value: settings.autoCheckUpdates,
              onChanged: (value) async {
                await ref
                    .read(settingsControllerProvider.notifier)
                    .updateAutoCheckUpdates(value);
                if (value && _updateCheck == null && mounted) {
                  _retryUpdateCheck();
                }
              },
            ),
            AppleSwitchListTile(
              key: const ValueKey('settings-include-beta-updates'),
              secondary: const Icon(Icons.science_outlined, size: 22),
              title: const LText('接收 Beta 版本更新'),
              subtitle: const LText('开启后检测预发布版本，关闭后仅检测最新正式版'),
              value: settings.includeBetaUpdates,
              onChanged: (value) async {
                await ref
                    .read(settingsControllerProvider.notifier)
                    .updateIncludeBetaUpdates(value);
                if (mounted &&
                    (_updateCheck != null ||
                        ref
                            .read(settingsControllerProvider)
                            .autoCheckUpdates)) {
                  _retryUpdateCheck(includePrerelease: value);
                }
              },
            ),
            _navRow(
              key: const ValueKey('settings-security'),
              icon: Icons.shield_outlined,
              title: '安全与隐私',
              section: _SettingsSection.security,
            ),
          ]),
        ],
      ),
    );
  }

  Widget _sectionPage(
    BuildContext context,
    _SettingsSection section,
    AutoSyncState autoSyncState,
  ) =>
      switch (section) {
        _SettingsSection.appearance => _page('外观', [
            _appearanceLivePreviewCard(),
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    AppleSegmentedControl<String>(
                      segments: const [
                        ('dark', '深色'),
                        ('light', '浅色'),
                        ('system', '系统'),
                      ],
                      value: themeMode,
                      onChanged: (value) =>
                          _setAppearance(() => themeMode = value),
                    ),
                    const SizedBox(height: 12),
                    Builder(
                      builder: (context) {
                        final brightness = _effectiveBrightness(context);
                        final selected =
                            NetcattyTheme.resolve(brightness, uiThemeId);
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            backgroundColor: selected.background,
                            child: Icon(
                              Icons.palette_outlined,
                              color: selected.primary,
                            ),
                          ),
                          title: const LText('界面主题'),
                          subtitle: LText(
                            '${selected.name} · ${NetcattyTheme.presets(brightness).length} 种可选',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _selectTheme(brightness),
                        );
                      },
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('custom-background-switch'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('自定义背景'),
                      subtitle: LText(
                        customBackgroundPath.isEmpty
                            ? '选择图片后可调整显示效果'
                            : '背景图片已保存到 App 本地目录',
                      ),
                      value: customBackgroundEnabled,
                      onChanged: (value) async {
                        if (value && customBackgroundPath.isEmpty) {
                          await _pickBackgroundImage();
                          return;
                        }
                        if (mounted) {
                          _setAppearance(() => customBackgroundEnabled = value);
                        }
                      },
                    ),
                    if (customBackgroundEnabled) ...[
                      AppleSegmentedControl<String>(
                        key: const ValueKey('custom-background-scope'),
                        segments: const [
                          (
                            'global',
                            '全局背景',
                          ),
                          (
                            'terminal',
                            '仅终端',
                          ),
                        ],
                        value: customBackgroundScope,
                        onChanged: (value) => _setAppearance(
                          () => customBackgroundScope = value,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: LText(
                          customBackgroundScope == 'global'
                              ? '背景应用到所有页面、顶部栏和底部导航栏'
                              : '背景仅应用到终端页面',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      const SizedBox(height: 10),
                      _backgroundPreview(),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              key: const ValueKey(
                                'custom-background-picker',
                              ),
                              onPressed: _pickBackgroundImage,
                              icon: const Icon(Icons.image_outlined),
                              label: LText(
                                customBackgroundPath.isEmpty
                                    ? '选择背景图片'
                                    : '更换背景图片',
                              ),
                            ),
                          ),
                          if (customBackgroundPath.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            IconButton.outlined(
                              key: const ValueKey(
                                'custom-background-remove',
                              ),
                              tooltip: localized('移除背景图片'),
                              onPressed: _removeBackgroundImage,
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ],
                      ),
                      Row(
                        children: [
                          const LText('背景不透明度'),
                          Expanded(
                            child: Slider(
                              key: const ValueKey(
                                'custom-background-opacity',
                              ),
                              value: customBackgroundOpacity,
                              min: 0.05,
                              max: 1,
                              divisions: 19,
                              label:
                                  '${(customBackgroundOpacity * 100).round()}%',
                              onChanged: (value) => setState(
                                () => customBackgroundOpacity = value,
                              ),
                              onChangeEnd: (_) => _autoSaveAppearance(),
                            ),
                          ),
                          SizedBox(
                            width: 42,
                            child: LText(
                              '${(customBackgroundOpacity * 100).round()}%',
                              textAlign: TextAlign.end,
                            ),
                          ),
                        ],
                      ),
                      AppleDropdownField<String>(
                        key: ValueKey(
                          'custom-background-alignment-$customBackgroundAlignment',
                        ),
                        value: customBackgroundAlignment,
                        labelText: '背景对齐方式',
                        items: [
                          for (final value
                              in supportedCustomBackgroundAlignments)
                            AppleMenuEntry(
                              value: value,
                              label: _backgroundAlignmentLabel(value),
                            ),
                        ],
                        onChanged: (value) {
                          if (value != null) {
                            _setAppearance(
                              () => customBackgroundAlignment = value,
                            );
                          }
                        },
                      ),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
            ),
            ..._appearanceNavigationCards(),
            _note('外观设置会立即生效；移动端偏好不会覆盖桌面端专属布局字段'),
          ]),
        _SettingsSection.terminal => _page('终端与连接', [
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                child: Column(
                  children: [
                    Row(
                      children: [
                        const LText('终端字号'),
                        Expanded(
                          child: Slider(
                            value: terminalFontSize,
                            min: minTerminalFontSize,
                            max: maxTerminalFontSize,
                            divisions: 18,
                            label: terminalFontSize.toStringAsFixed(0),
                            onChanged: (value) =>
                                setState(() => terminalFontSize = value),
                            onChangeEnd: (_) => _autoSaveAppearance(),
                          ),
                        ),
                        LText(terminalFontSize.toStringAsFixed(0)),
                      ],
                    ),
                    AppleSwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const LText('系统安全键盘'),
                      subtitle: const LText(
                        '使用系统密码键盘并关闭联想学习；终端快捷键仍可输入 Ctrl 组合键',
                      ),
                      value: terminalSecureKeyboard,
                      onChanged: _savingTerminalSecureKeyboard
                          ? null
                          : _setTerminalSecureKeyboard,
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('terminal-ime-suggestions'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('显示输入法联想词'),
                      subtitle: const LText(
                        '打字时输入法候选栏保持稳定、可选择联想词。关闭后每个按键都会清空输入框，候选栏会闪烁、无法选词',
                      ),
                      value: ref
                          .watch(settingsControllerProvider)
                          .terminalImeSuggestions,
                      onChanged: ref
                              .watch(settingsControllerProvider)
                              .terminalSecureKeyboard
                          ? null
                          : (value) => ref
                              .read(settingsControllerProvider.notifier)
                              .updateTerminalImeSuggestions(value),
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('terminal-tap-to-keyboard'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('点击终端弹出键盘'),
                      subtitle: const LText(
                        '关闭后只能用工具栏右下角的键盘按钮弹出键盘；向上翻看历史时点击终端始终不会弹出键盘',
                      ),
                      value: ref
                          .watch(settingsControllerProvider)
                          .terminalTapToKeyboard,
                      onChanged: (value) => ref
                          .read(settingsControllerProvider.notifier)
                          .updateTerminalTapToKeyboard(value),
                    ),
                    AppleSwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const LText('SFTP 代码高亮'),
                      subtitle: const LText('编辑文件时显示语法颜色'),
                      value: sftpSyntaxHighlight,
                      onChanged: (value) =>
                          _setAppearance(() => sftpSyntaxHighlight = value),
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('sftp-packed-download-toggle'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('打包流式下载'),
                      subtitle: const LText(
                        '下载文件夹或多选项目时使用 tar + gzip 流式传输并自动解压（不支持时自动回退）',
                      ),
                      value: ref
                          .watch(settingsControllerProvider)
                          .sftpPackedDownload,
                      onChanged: (value) => ref
                          .read(settingsControllerProvider.notifier)
                          .updateSftpPackedDownload(value),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const LText(
                            '分屏偏好',
                            style: TextStyle(fontSize: 16),
                          ),
                          const SizedBox(height: 4),
                          LText(
                            '单击终端分屏按钮时默认使用的布局；长按分屏按钮可随时选择',
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                          ),
                          const SizedBox(height: 10),
                          AppleSegmentedControl<String>(
                            key: const ValueKey('terminal-split-direction'),
                            segments: const [
                              (
                                'topBottom',
                                '上下分屏',
                              ),
                              (
                                'leftRight',
                                '左右分屏',
                              ),
                            ],
                            value: ref
                                .watch(settingsControllerProvider)
                                .terminalSplitDirection,
                            onChanged: (value) => ref
                                .read(settingsControllerProvider.notifier)
                                .updateTerminalSplitDirection(value),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _groupLabel('自动补全'),
            Builder(
              builder: (context) {
                final currentSettings = ref.watch(settingsControllerProvider);
                final autocompleteEnabled =
                    currentSettings.terminalAutocompleteEnabled;
                return Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Column(
                      children: [
                        AppleSwitchListTile(
                          key: const ValueKey('terminal-autocomplete-enabled'),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('启用自动补全'),
                          subtitle: const LText(
                            '输入时根据历史命令和命令规范显示补全建议',
                          ),
                          value: autocompleteEnabled,
                          onChanged: (value) => ref
                              .read(settingsControllerProvider.notifier)
                              .updateTerminalAutocompleteEnabled(value),
                        ),
                        AppleSwitchListTile(
                          key: const ValueKey(
                            'terminal-autocomplete-ghost-text',
                          ),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('行内建议'),
                          subtitle: const LText(
                            '在光标后显示灰色的建议文本（类似 fish shell）',
                          ),
                          value: currentSettings.terminalAutocompleteGhostText,
                          onChanged: autocompleteEnabled
                              ? (value) => ref
                                  .read(settingsControllerProvider.notifier)
                                  .updateTerminalAutocompleteGhostText(value)
                              : null,
                        ),
                        AppleSwitchListTile(
                          key: const ValueKey(
                            'terminal-autocomplete-popup-menu',
                          ),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('弹出菜单'),
                          subtitle: const LText('显示包含多个建议的浮动列表'),
                          value: currentSettings.terminalAutocompletePopupMenu,
                          onChanged: autocompleteEnabled
                              ? (value) => ref
                                  .read(settingsControllerProvider.notifier)
                                  .updateTerminalAutocompletePopupMenu(value)
                              : null,
                        ),
                        const Divider(height: 1),
                        Opacity(
                          opacity: autocompleteEnabled ? 1.0 : 0.45,
                          child: IgnorePointer(
                            ignoring: !autocompleteEnabled,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const LText(
                                    '历史命令提示范围',
                                    style: TextStyle(fontSize: 16),
                                  ),
                                  const SizedBox(height: 4),
                                  LText(
                                    '选择自动补全的历史建议来自当前主机，还是所有主机上执行过的命令',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.copyWith(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                  const SizedBox(height: 10),
                                  AppleSegmentedControl<String>(
                                    key: const ValueKey(
                                      'terminal-autocomplete-history-scope',
                                    ),
                                    segments: const [
                                      (
                                        'host',
                                        '当前主机',
                                      ),
                                      (
                                        'global',
                                        '全部主机',
                                      ),
                                    ],
                                    value: currentSettings
                                        .terminalAutocompleteHistoryScope,
                                    onChanged: (value) => ref
                                        .read(
                                          settingsControllerProvider.notifier,
                                        )
                                        .updateTerminalAutocompleteHistoryScope(
                                          value,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        AppleSwitchListTile(
                          key: const ValueKey(
                            'terminal-autocomplete-show-snippets',
                          ),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('显示代码片段'),
                          subtitle: const LText(
                            '在补全列表中显示匹配的代码片段。若片段较多、排在列表前面，可关闭此项',
                          ),
                          value:
                              currentSettings.terminalAutocompleteShowSnippets,
                          onChanged: autocompleteEnabled
                              ? (value) => ref
                                  .read(settingsControllerProvider.notifier)
                                  .updateTerminalAutocompleteShowSnippets(
                                    value,
                                  )
                              : null,
                        ),
                        const Divider(height: 1),
                        ListTile(
                          key: const ValueKey(
                            'terminal-autocomplete-clear-history',
                          ),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('清空补全历史'),
                          subtitle: const LText('删除本地记录的命令补全历史'),
                          trailing: const Icon(Icons.delete_outline),
                          onTap: _confirmClearAutocompleteHistory,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            _groupLabel('关键字高亮'),
            Builder(
              builder: (context) {
                final currentSettings = ref.watch(settingsControllerProvider);
                final enabledCount = currentSettings.terminalHighlightRules
                    .where((rule) => rule.enabled)
                    .length;
                return Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Column(
                      children: [
                        AppleSwitchListTile(
                          key: const ValueKey('terminal-highlight-enabled'),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('终端关键字高亮'),
                          subtitle: const LText(
                            '对日志级别、IP 地址及自定义正则关键字自动着色',
                          ),
                          value: currentSettings.terminalHighlightEnabled,
                          onChanged: (value) => ref
                              .read(settingsControllerProvider.notifier)
                              .updateTerminalHighlightEnabled(value),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          key: const ValueKey('terminal-highlight-rules'),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('高亮规则管理'),
                          subtitle: LText(
                            '已启用 $enabledCount / ${currentSettings.terminalHighlightRules.length} 条规则',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _openHighlightRules,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            _groupLabel('主机列表'),
            Builder(
              builder: (context) {
                final currentSettings = ref.watch(settingsControllerProvider);
                return Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Column(
                      children: [
                        AppleSwitchListTile(
                          key: const ValueKey('host-tap-connects'),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('点击主机直接连接'),
                          subtitle: const LText(
                            '长按主机查看详情、复制 IP；关闭后点击主机先显示详情',
                          ),
                          value: currentSettings.hostTapConnects,
                          onChanged: (value) => ref
                              .read(settingsControllerProvider.notifier)
                              .updateHostTapConnects(value),
                        ),
                        const Divider(height: 1),
                        AppleSwitchListTile(
                          key: const ValueKey('host-probe-enabled'),
                          contentPadding: EdgeInsets.zero,
                          title: const LText('主机在线与延迟探测'),
                          subtitle: const LText(
                            '使用轻量 TCP 握手检测主机在线状态与延迟；默认关闭以节省电量与流量',
                          ),
                          value: currentSettings.hostProbeEnabled,
                          onChanged: (value) => ref
                              .read(settingsControllerProvider.notifier)
                              .updateHostProbeEnabled(value),
                        ),
                        if (currentSettings.hostProbeEnabled) ...[
                          const Divider(height: 1),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const LText(
                                  '单次探测超时',
                                  style: TextStyle(fontSize: 16),
                                ),
                                const SizedBox(height: 10),
                                AppleSegmentedControl<int>(
                                  key: const ValueKey('host-probe-timeout'),
                                  segments: const [
                                    (1000, '1 秒'),
                                    (2500, '2.5 秒'),
                                    (5000, '5 秒'),
                                  ],
                                  value: const {1000, 2500, 5000}.contains(
                                    currentSettings.hostProbeTimeoutMs,
                                  )
                                      ? currentSettings.hostProbeTimeoutMs
                                      : 2500,
                                  onChanged: (value) => ref
                                      .read(settingsControllerProvider.notifier)
                                      .updateHostProbeTimeoutMs(value),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ]),
        _SettingsSection.island => _page('灵动岛', [
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(
                  children: [
                    AppleSwitchListTile(
                      key: const ValueKey('live-activity-enabled'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('灵动岛显示连接'),
                      subtitle: const LText(
                        '切到后台时在灵动岛和锁屏显示已连接的服务器、连接时长',
                      ),
                      value: ref
                          .watch(settingsControllerProvider)
                          .liveActivityEnabled,
                      onChanged: (value) => ref
                          .read(settingsControllerProvider.notifier)
                          .updateLiveActivityEnabled(value),
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('live-activity-command'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('灵动岛显示最近命令'),
                      subtitle: const LText(
                        '展开灵动岛或在锁屏上显示最后执行的命令；命令里有密码等敏感内容时建议关闭',
                      ),
                      value: ref
                          .watch(settingsControllerProvider)
                          .liveActivityShowCommand,
                      onChanged: ref
                              .watch(settingsControllerProvider)
                              .liveActivityEnabled
                          ? (value) => ref
                              .read(settingsControllerProvider.notifier)
                              .updateLiveActivityShowCommand(value)
                          : null,
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('live-activity-catty'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('Catty 后台提醒'),
                      subtitle: const LText(
                        '切到后台后，Catty 回答完成、出错或等你确认命令时提醒你：开启下面的定位时在灵动岛提醒，否则发系统通知',
                      ),
                      value: ref
                          .watch(settingsControllerProvider)
                          .aiBackgroundAlerts,
                      onChanged: _setBackgroundAlerts,
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('live-activity-catty-location'),
                      contentPadding: EdgeInsets.zero,
                      title: const LText('Catty 处理时用定位保持后台'),
                      subtitle: const LText(
                        'iOS 只允许用定位运行的 App 在后台更新灵动岛。开启后仅在 Catty 处理期间使用低精度定位，状态栏会显示定位图标；不记录、不上传位置',
                      ),
                      value: ref
                          .watch(settingsControllerProvider)
                          .aiBackgroundLocation,
                      onChanged: ref
                              .watch(settingsControllerProvider)
                              .aiBackgroundAlerts
                          ? _setBackgroundLocation
                          : null,
                    ),
                  ],
                ),
              ),
            ),
            _note('需要 iOS 16.2 以上；只在 App 切到后台时显示，点一下回到对应的终端'),
          ]),
        _SettingsSection.language => _page('语言', [
            _group([
              for (final code in const ['zh-CN', 'en'])
                ListTile(
                  key: ValueKey('language-$code'),
                  minTileHeight: 52,
                  title: Text(_languageLabel(code)),
                  trailing: language == code
                      ? Icon(
                          Icons.check,
                          color: Theme.of(context).colorScheme.primary,
                        )
                      : null,
                  onTap: () => _setAppearance(() => language = code),
                ),
            ]),
          ]),
        _SettingsSection.sync => _page('云同步', [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    AppleSegmentedControl<SyncProviderType>(
                      segments: const [
                        (SyncProviderType.webdav, 'WebDAV'),
                        (SyncProviderType.githubGist, 'GitHub'),
                        (SyncProviderType.s3, 'S3'),
                      ],
                      value: provider,
                      onChanged: (value) => setState(() {
                        provider = value;
                        _syncVersions = null;
                        _syncVersionsError = null;
                      }),
                    ),
                    const SizedBox(height: 14),
                    if (provider == SyncProviderType.webdav) ...[
                      TextField(
                        controller: endpoint,
                        keyboardType: TextInputType.url,
                        decoration: LInputDecoration(
                          labelText: 'WebDAV 地址',
                          hintText: 'https://dav.example.com/netcatty',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: username,
                        decoration: LInputDecoration(labelText: '用户名'),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: providerSecret,
                        obscureText: true,
                        decoration: LInputDecoration(labelText: '密码 / 应用密码'),
                      ),
                    ] else if (provider == SyncProviderType.s3) ...[
                      TextField(
                        controller: endpoint,
                        keyboardType: TextInputType.url,
                        decoration: LInputDecoration(
                          labelText: 'S3 Endpoint',
                          hintText: 'https://s3.example.com',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: s3Region,
                              decoration: LInputDecoration(
                                labelText: 'Region',
                                hintText: 'us-east-1',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: s3Bucket,
                              decoration: LInputDecoration(
                                labelText: 'Bucket',
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: s3AccessKeyId,
                        decoration: LInputDecoration(
                          labelText: 'Access Key ID',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: providerSecret,
                        obscureText: true,
                        onChanged: (_) => setState(() {}),
                        decoration: LInputDecoration(
                          labelText: 'Secret Access Key',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: s3SessionToken,
                        obscureText: true,
                        decoration: LInputDecoration(
                          labelText: 'Session Token（可选）',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: s3Prefix,
                        decoration: LInputDecoration(
                          labelText: '对象前缀（可选）',
                          hintText: 'netcatty/mobile',
                        ),
                      ),
                      AppleSwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const LText('使用路径式访问'),
                        subtitle: const LText(
                          '兼容 MinIO 等自建 S3，默认开启',
                        ),
                        value: s3ForcePathStyle,
                        onChanged: (value) =>
                            setState(() => s3ForcePathStyle = value),
                      ),
                      AppleSwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const LText('允许不安全连接'),
                        subtitle: const LText(
                          '仅用于 HTTP 或自签名 HTTPS，存在安全风险',
                        ),
                        value: s3AllowInsecure,
                        onChanged: (value) =>
                            setState(() => s3AllowInsecure = value),
                      ),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _testS3Connection,
                          icon: const Icon(Icons.wifi_tethering_outlined),
                          label: const LText('测试 S3 连接'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _syncVersionsCard(),
                    ] else ...[
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          child: Icon(
                            providerSecret.text.isEmpty
                                ? Icons.login
                                : Icons.check,
                          ),
                        ),
                        title: LText(
                          providerSecret.text.isEmpty
                              ? '尚未登录 GitHub'
                              : '已连接 GitHub',
                        ),
                        subtitle: LText(
                          _githubUser == null
                              ? '登录后自动查找或创建 Netcatty Gist'
                              : '@$_githubUser · 自动同步私有 Gist',
                        ),
                      ),
                      SizedBox(
                        width: double.infinity,
                        child: providerSecret.text.isEmpty
                            ? FilledButton.icon(
                                onPressed: _busy ? null : _connectGitHub,
                                icon: const Icon(Icons.login),
                                label: const LText('登录 GitHub'),
                              )
                            : OutlinedButton.icon(
                                onPressed: _busy ? null : _logoutGitHub,
                                icon: const Icon(Icons.logout),
                                label: const LText('退出 GitHub'),
                              ),
                      ),
                      const SizedBox(height: 10),
                      _syncVersionsCard(),
                      GitHubManualConfig(
                          resourceId: resourceId,
                          secret: providerSecret,
                          onSecretChanged: (_) => setState(() {})),
                    ],
                    const SizedBox(height: 10),
                    TextField(
                      controller: masterPassword,
                      obscureText: true,
                      decoration: LInputDecoration(
                        labelText: 'Netcatty 同步主密码',
                      ),
                    ),
                    const SizedBox(height: 6),
                    AppleSwitchListTile(
                      key: const ValueKey('cloud-auto-sync'),
                      contentPadding: EdgeInsets.zero,
                      secondary: autoSyncState.syncing
                          ? const SizedBox.square(
                              dimension: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                              ),
                            )
                          : const Icon(Icons.sync_outlined),
                      title: const LText('自动同步'),
                      subtitle: LText(_autoSyncStatus(autoSyncState)),
                      value: autoSyncEnabled,
                      onChanged: _busy || _savingAutoSync ? null : _setAutoSync,
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const ValueKey('cloud-sync-now'),
                        onPressed: _busy ? null : _sync,
                        icon: const Icon(Icons.sync_outlined),
                        label: const LText('立即同步'),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('cloud-force-pull'),
                            onPressed: _busy ? null : _confirmForcePull,
                            style: OutlinedButton.styleFrom(
                              foregroundColor:
                                  Theme.of(context).colorScheme.error,
                              side: BorderSide(
                                color: Theme.of(context)
                                    .colorScheme
                                    .error
                                    .withValues(alpha: 0.45),
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                            ),
                            icon: const Icon(
                              Icons.cloud_download_outlined,
                              size: 18,
                            ),
                            label: const LText('强制拉取'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('cloud-force-push'),
                            onPressed: _busy ? null : _confirmForcePush,
                            style: OutlinedButton.styleFrom(
                              foregroundColor:
                                  Theme.of(context).colorScheme.error,
                              side: BorderSide(
                                color: Theme.of(context)
                                    .colorScheme
                                    .error
                                    .withValues(alpha: 0.45),
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                            ),
                            icon: const Icon(
                              Icons.cloud_upload_outlined,
                              size: 18,
                            ),
                            label: const LText('强制推送'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    LText(
                      '强制拉取/推送将跳过合并直接覆盖，请谨慎使用',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (_busy)
                      const Padding(
                        padding: EdgeInsets.only(top: 12),
                        child: LinearProgressIndicator(),
                      ),
                  ],
                ),
              ),
            ),
            _note('兼容桌面端 netcatty-vault.json 加密格式'),
          ]),
        _SettingsSection.agent => _page('执行权限', [
            _group([
              for (final mode in AiApprovalMode.values)
                ListTile(
                  key: ValueKey('approval-${mode.id}'),
                  minTileHeight: 60,
                  leading: Icon(
                    mode.icon,
                    color: mode.color(Theme.of(context).colorScheme),
                  ),
                  title: LText(mode.label),
                  subtitle: LText(mode.description),
                  trailing:
                      ref.watch(settingsControllerProvider).aiApprovalMode ==
                              mode.id
                          ? Icon(
                              Icons.check,
                              color: Theme.of(context).colorScheme.primary,
                            )
                          : null,
                  onTap: () => _setApprovalMode(mode),
                ),
            ]),
            _note(
                'Catty 的命令在单独的 SSH 通道里运行，不会影响你正在用的终端。删除文件、格式化磁盘、重启机器、清空防火墙等高危命令在任何模式下都会先问你。聊天窗口输入框左侧也可以随时切换。'),
          ]),
        _SettingsSection.security => _page('安全与隐私', [
            const Card(
              child: Column(
                children: [
                  ListTile(
                    leading: Icon(Icons.security),
                    title: LText('系统安全存储'),
                    subtitle: LText('Android Keystore / iOS Keychain'),
                  ),
                  Divider(height: 1),
                  ListTile(
                    leading: Icon(Icons.fingerprint),
                    title: LText('服务器身份验证'),
                    subtitle: LText('每次首次连接显示 SHA-256 主机指纹'),
                  ),
                ],
              ),
            ),
          ]),
      };

  Widget _page(String title, List<Widget> children) => Scaffold(
        appBar: AppBar(title: LText(title)),
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            4,
            16,
            MediaQuery.paddingOf(context).bottom + 20,
          ),
          children: children,
        ),
      );

  Widget _groupLabel(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 22, 18, 8),
        child: LText(
          text,
          style: TextStyle(
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
        child: LText(
          text,
          style: TextStyle(
            fontSize: 12.5,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );

  /// One inset-grouped panel; rows are separated by dividers that start at
  /// the text, as in iOS settings.
  Widget _group(List<Widget> rows) => Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var index = 0; index < rows.length; index++) ...[
              if (index > 0) const Divider(indent: 56, height: 1),
              rows[index],
            ],
          ],
        ),
      );

  Widget _navRow({
    Key? key,
    required IconData icon,
    required String title,
    String? subtitle,
    String? value,
    _SettingsSection? section,
    VoidCallback? onTap,
  }) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return ListTile(
      key: key,
      minTileHeight: 52,
      leading: Icon(icon, size: 22),
      title: LText(title),
      subtitle: subtitle == null ? null : LText(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (value != null)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: LText(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: muted, fontSize: 15),
              ),
            ),
          if (section != null) ...[
            const SizedBox(width: 2),
            Icon(Icons.chevron_right, size: 20, color: muted),
          ],
        ],
      ),
      onTap: section == null ? onTap : () => _openSection(section),
    );
  }

  /// Language names are shown in their own language.
  String _languageLabel(String code) => switch (code) {
        'en' => 'English',
        _ => '简体中文',
      };

  Future<void> _setBackgroundAlerts(bool value) async {
    final current = await ref.read(vaultRepositoryProvider).loadSettings();
    await ref
        .read(settingsControllerProvider.notifier)
        .update(current.copyWith(aiBackgroundAlerts: value));
    if (value) {
      unawaited(ref
          .read(liveActivityControllerProvider)
          .requestNotificationPermission());
    }
  }

  Future<void> _setBackgroundLocation(bool value) async {
    final current = await ref.read(vaultRepositoryProvider).loadSettings();
    await ref
        .read(settingsControllerProvider.notifier)
        .update(current.copyWith(aiBackgroundLocation: value));
    if (!value) return;
    final status = await ref
        .read(liveActivityControllerProvider)
        .requestLocationPermission();
    if (!mounted || status == 'authorized' || status == 'unsupported') return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: LText('没有定位权限：请在系统设置 → Netcatty → 位置里选择「使用 App 期间」'),
      ),
    );
  }

  Future<void> _setApprovalMode(AiApprovalMode mode) async {
    if (mode == AiApprovalMode.auto) {
      final confirmed = await showAppleDialog<bool>(
            context: context,
            builder: (context) => AppleAlertDialog(
              icon: const Icon(Icons.bolt),
              title: const LText('切换到完全自动？'),
              content: const LText(
                  'Catty 会自己执行修改系统的命令（安装、重启服务、修改配置等），只有删除、格式化、重启机器等高危命令才会先问你。建议只在你清楚任务内容时使用。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const LText('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const LText('切换'),
                ),
              ],
            ),
          ) ??
          false;
      if (!confirmed || !mounted) return;
    }
    final current = await ref.read(vaultRepositoryProvider).loadSettings();
    await ref
        .read(settingsControllerProvider.notifier)
        .update(current.copyWith(aiApprovalMode: mode.id));
  }

  Brightness _effectiveBrightness(BuildContext context) => switch (themeMode) {
        'light' => Brightness.light,
        'dark' => Brightness.dark,
        _ => MediaQuery.platformBrightnessOf(context),
      };

  Widget _appearanceLivePreviewCard() {
    final brightness = _effectiveBrightness(context);
    final previewScheme = prismThemeFromMaterial(
      NetcattyTheme.build(brightness, uiThemeId),
    ).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppearanceLivePreview(
          colorScheme: previewScheme,
          floatingNavigationBar: floatingNavigationBar,
          tabAnimation: tabAnimation,
          liquidGlassEnabled: liquidGlassMode != 'none',
        ),
        _note('点击底部胶囊可预览切换动画'),
      ],
    );
  }

  List<Widget> _appearanceNavigationCards() {
    final brightness = _effectiveBrightness(context);
    final previewScheme = prismThemeFromMaterial(
      NetcattyTheme.build(brightness, uiThemeId),
    ).colorScheme;
    final glassActive = liquidGlassMode != 'none';
    return [
      _groupLabel('底栏样式'),
      _appearanceChoiceCard<bool>(
        key: const ValueKey('settings-navigation-bar-style'),
        selected: floatingNavigationBar,
        choices: [
          (
            value: true,
            label: '悬浮',
            key: const ValueKey('settings-nav-floating'),
            screen: AppearanceMiniScreen(
              colorScheme: previewScheme,
              floatingBar: true,
              liquidGlass: glassActive,
            ),
          ),
          (
            value: false,
            label: '固定',
            key: const ValueKey('settings-nav-docked'),
            screen: AppearanceMiniScreen(
              colorScheme: previewScheme,
              floatingBar: false,
            ),
          ),
        ],
        onChanged: (value) =>
            _setAppearance(() => floatingNavigationBar = value),
      ),
      _groupLabel('选项卡动画'),
      _appearanceChoiceCard<String>(
        key: const ValueKey('settings-tab-animation'),
        selected: tabAnimation,
        choices: [
          (
            value: 'fade',
            label: '淡入',
            key: const ValueKey('settings-tab-fade'),
            screen: AppearanceMiniScreen(
              colorScheme: previewScheme,
              floatingBar: floatingNavigationBar,
              liquidGlass: glassActive,
              selected: 1,
              previous: 0,
              progress: 0.55,
              tabAnimation: 'fade',
            ),
          ),
          (
            value: 'slide',
            label: '滑动',
            key: const ValueKey('settings-tab-slide'),
            screen: AppearanceMiniScreen(
              colorScheme: previewScheme,
              floatingBar: floatingNavigationBar,
              liquidGlass: glassActive,
              selected: 1,
              previous: 0,
              progress: 0.55,
              tabAnimation: 'slide',
            ),
          ),
        ],
        onChanged: (value) => _setAppearance(() => tabAnimation = value),
      ),
      _groupLabel('液态玻璃'),
      _appearanceChoiceCard<String>(
        key: const ValueKey('settings-liquid-glass'),
        selected: liquidGlassMode,
        choices: [
          (
            value: 'none',
            label: '无',
            key: const ValueKey('settings-glass-none'),
            screen: AppearanceMiniScreen(
              colorScheme: previewScheme,
              floatingBar: true,
              liquidGlass: false,
              selected: 1,
            ),
          ),
          (
            value: 'standard',
            label: '标准',
            key: const ValueKey('settings-glass-standard'),
            screen: AppearanceMiniScreen(
              colorScheme: previewScheme,
              floatingBar: true,
              liquidGlass: true,
              selected: 1,
            ),
          ),
          (
            value: 'ultra',
            label: '极致',
            key: const ValueKey('settings-glass-ultra'),
            screen: AppearanceMiniScreen(
              colorScheme: previewScheme,
              floatingBar: true,
              liquidGlass: true,
              selected: 1,
            ),
          ),
        ],
        onChanged: (value) => _setAppearance(() => liquidGlassMode = value),
      ),
      if (!floatingNavigationBar) _note('固定底栏保持不透明，液态玻璃仍会作用于按钮、菜单、弹窗与开关'),
    ];
  }

  Widget _appearanceChoiceCard<T>({
    Key? key,
    required T selected,
    required List<({T value, String label, Key key, Widget screen})> choices,
    required ValueChanged<T> onChanged,
  }) {
    final primary = Theme.of(context).colorScheme.primary;
    return Card(
      key: key,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var index = 0; index < choices.length; index++) ...[
            if (index > 0) const Divider(indent: 68, height: 1),
            ListTile(
              key: choices[index].key,
              minTileHeight: 54,
              leading: ExcludeSemantics(
                child: AppearanceOptionThumb(screen: choices[index].screen),
              ),
              title: LText(choices[index].label),
              trailing: choices[index].value == selected
                  ? Icon(Icons.check, size: 20, color: primary)
                  : null,
              onTap: () => onChanged(choices[index].value),
            ),
          ],
        ],
      ),
    );
  }

  /// Appearance changes apply immediately, like iOS settings.
  void _setAppearance(VoidCallback change) {
    setState(change);
    _autoSaveAppearance();
  }

  void _autoSaveAppearance() => unawaited(_saveAppearance(silent: true));

  Widget _syncVersionsCard() {
    final colors = Theme.of(context).colorScheme;
    final versions = _syncVersions;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _syncVersionMetric(
                  icon: Icons.smartphone_outlined,
                  label: '本地版本',
                  version: versions?.localVersion,
                  pending: versions?.hasLocalChanges == true,
                ),
              ),
              Container(
                width: 1,
                height: 42,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                color: colors.outlineVariant,
              ),
              Expanded(
                child: _syncVersionMetric(
                  icon: Icons.cloud_outlined,
                  label: '云端版本',
                  version: versions?.cloudVersion,
                ),
              ),
              IconButton(
                tooltip: localized('刷新同步版本'),
                onPressed: _busy ||
                        _checkingSyncVersions ||
                        providerSecret.text.isEmpty
                    ? null
                    : () => _refreshSyncVersions(saveConfiguration: true),
                icon: _checkingSyncVersions
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LText(
            _syncVersionStatus(),
            style: TextStyle(
              color: _syncVersionsError == null
                  ? colors.onSurfaceVariant
                  : colors.error,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _syncVersionMetric({
    required IconData icon,
    required String label,
    required int? version,
    bool pending = false,
  }) =>
      Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(label, style: const TextStyle(fontSize: 12)),
                Row(
                  children: [
                    Text(
                      version == null ? '—' : 'v$version',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (pending) ...[
                      const SizedBox(width: 5),
                      const LText('待同步', style: TextStyle(fontSize: 11)),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      );

  String _syncVersionStatus() {
    if (providerSecret.text.isEmpty) {
      return provider == SyncProviderType.s3
          ? '填写 S3 凭据后查看同步版本'
          : '登录 GitHub 后查看同步版本';
    }
    if (_checkingSyncVersions) return '正在读取本地与云端版本…';
    if (_syncVersionsError != null) {
      return '版本信息读取失败：$_syncVersionsError';
    }
    final versions = _syncVersions;
    if (versions == null) return '点按刷新以确认当前同步版本';
    final base = versions.baseVersion;
    if (base == null) {
      if (versions.cloudVersion > 0 && versions.hasLocalChanges) {
        return '本地与云端尚无共同版本，请立即同步';
      }
      if (versions.cloudVersion > 0) return '云端已有版本，建议立即同步';
      if (versions.hasLocalChanges) return '本地数据等待同步';
      return '尚未建立同步版本';
    }
    final cloudChanged = versions.cloudVersion != base;
    if (cloudChanged && versions.hasLocalChanges) {
      return '本地和云端均有更新，请立即同步';
    }
    if (versions.hasLocalChanges) return '本地有待同步的更改';
    if (versions.cloudVersion > base) return '云端有新版本，建议立即同步';
    if (versions.cloudVersion < base) {
      return '云端版本与上次同步记录不一致，请立即同步';
    }
    return '本地与云端版本一致';
  }

  Widget _updateCheckTile() {
    final updateCheck = _updateCheck;
    if (updateCheck == null) {
      return ListTile(
        key: const ValueKey('settings-manual-update-check'),
        leading: const Icon(Icons.system_update_alt),
        title: const LText('检查更新'),
        subtitle: const LText('点按检查 GitHub 最新 Release'),
        trailing: const Icon(Icons.refresh),
        onTap: _retryUpdateCheck,
      );
    }
    return FutureBuilder<UpdateCheckResult>(
      future: updateCheck,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const ListTile(
            leading: SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            title: LText('正在检查更新'),
            subtitle: LText('正在查询 GitHub 最新 Release'),
          );
        }
        if (snapshot.hasError) {
          return ListTile(
            leading: Icon(
              Icons.error_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            title: const LText('检查更新失败'),
            subtitle: LText('${snapshot.error}\n点按重试'),
            isThreeLine: true,
            trailing: const Icon(Icons.refresh),
            onTap: _retryUpdateCheck,
          );
        }

        final result = snapshot.requireData;
        final title = result.updateAvailable
            ? '发现新版本 ${result.latestVersion}'
            : result.isLatest
                ? '已是最新版本'
                : '当前为开发版本';
        final subtitle = result.updateAvailable
            ? '当前版本 ${result.currentVersion} · 点按前往下载'
            : result.isLatest
                ? '当前版本 ${result.currentVersion} · 点按查看最新 Release'
                : '当前 ${result.currentVersion} · ${result.isPrerelease ? '最新 Beta 版' : '最新正式版'} ${result.latestVersion}';
        final icon = result.updateAvailable
            ? Icons.system_update_alt
            : result.isLatest
                ? Icons.check_circle_outline
                : Icons.science_outlined;
        return ListTile(
          leading: Icon(
            icon,
            color: result.updateAvailable
                ? Theme.of(context).colorScheme.primary
                : null,
          ),
          title: LText(title),
          subtitle: LText(subtitle),
          trailing: const Icon(Icons.open_in_new),
          onTap: () => _openLatestRelease(result.releaseUri),
        );
      },
    );
  }

  Future<UpdateCheckResult> _checkForUpdates({
    required bool forceRefresh,
    bool? includePrerelease,
  }) =>
      ref.read(appUpdateSessionProvider).check(
            loadVersion: () => ref.read(currentAppVersionProvider.future),
            service: ref.read(updateCheckServiceProvider),
            includePrerelease: includePrerelease ??
                ref.read(settingsControllerProvider).includeBetaUpdates,
            forceRefresh: forceRefresh,
          );

  void _retryUpdateCheck({bool? includePrerelease}) {
    setState(() {
      _updateCheck = _checkForUpdates(
        forceRefresh: true,
        includePrerelease: includePrerelease,
      );
    });
  }

  Future<void> _openLatestRelease(Uri uri) async {
    try {
      final opened = await ref.read(updateReleaseLauncherProvider)(uri);
      if (!opened) _message('无法打开 GitHub Release 页面');
    } on Object {
      _message('无法打开 GitHub Release 页面');
    }
  }

  Future<void> _saveSync() async {
    final connection = SyncConnection(
      type: provider,
      endpoint: endpoint.text.trim(),
      // GitHub 用户名仅用于展示，不参与 API 认证。
      username: provider == SyncProviderType.githubGist
          ? _githubUser
          : provider == SyncProviderType.webdav
              ? username.text.trim()
              : null,
      secret: providerSecret.text,
      resourceId: provider == SyncProviderType.githubGist
          ? resourceId.text.trim()
          : null,
      region: provider == SyncProviderType.s3 ? s3Region.text.trim() : null,
      bucket: provider == SyncProviderType.s3 ? s3Bucket.text.trim() : null,
      accessKeyId:
          provider == SyncProviderType.s3 ? s3AccessKeyId.text.trim() : null,
      sessionToken:
          provider == SyncProviderType.s3 ? s3SessionToken.text.trim() : null,
      prefix: provider == SyncProviderType.s3 ? s3Prefix.text.trim() : null,
      forcePathStyle: s3ForcePathStyle,
      allowInsecure: s3AllowInsecure,
    );
    final repository = ref.read(vaultRepositoryProvider);
    await repository.saveSyncConnection(connection);
    await repository.saveMasterPassword(masterPassword.text);
  }

  String _autoSyncStatus(AutoSyncState syncState) {
    if (!syncState.enabled) {
      return '已关闭；开启后会在数据变更、启动和返回前台时自动同步';
    }
    if (syncState.syncing) return '正在同步本地与云端数据…';
    if (syncState.lastError != null) {
      if (NetcattyLocalizations.isEnglish) {
        return 'Last auto-sync failed and will retry: ${syncState.lastError}';
      }
      return '上次自动同步失败，将自动重试：${syncState.lastError}';
    }
    final syncedAt = syncState.lastSyncedAt;
    if (syncedAt != null) {
      final local = syncedAt.toLocal();
      final hour = local.hour.toString().padLeft(2, '0');
      final minute = local.minute.toString().padLeft(2, '0');
      if (NetcattyLocalizations.isEnglish) {
        return 'Last synced at $hour:$minute · syncs about 10 seconds after changes';
      }
      return '最近同步 $hour:$minute · 数据变更后约 10 秒自动同步';
    }
    return '数据变更后自动同步，并在启动、返回前台及每 5 分钟检查云端';
  }

  Future<void> _setAutoSync(bool enabled) async {
    setState(() => _savingAutoSync = true);
    try {
      if (enabled) await _saveSync();
      final repository = ref.read(vaultRepositoryProvider);
      final current = await repository.loadSettings();
      await ref.read(settingsControllerProvider.notifier).update(
            current.copyWith(autoSyncEnabled: enabled),
          );
      if (mounted) setState(() => autoSyncEnabled = enabled);
      _message(enabled ? '自动同步已开启' : '自动同步已关闭');
    } on Object catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _savingAutoSync = false);
    }
  }

  Future<void> _refreshSyncVersions({
    bool saveConfiguration = false,
  }) async {
    if ((provider != SyncProviderType.githubGist &&
            provider != SyncProviderType.s3) ||
        providerSecret.text.isEmpty) {
      return;
    }
    if (mounted) {
      setState(() {
        _checkingSyncVersions = true;
        _syncVersionsError = null;
      });
    }
    try {
      if (saveConfiguration) await _saveSync();
      final repository = ref.read(vaultRepositoryProvider);
      final service = CloudSyncService(
        repository,
        client: ref.read(httpClientProvider),
      );
      final vault = await ref.read(vaultControllerProvider.notifier).ready();
      final versions = await service.inspectVersions(vault);
      final updatedConnection = await repository.loadSyncConnection();
      if (mounted) {
        setState(() {
          _syncVersions = versions;
          resourceId.text = updatedConnection?.resourceId ?? resourceId.text;
        });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _syncVersionsError = error);
    } finally {
      if (mounted) setState(() => _checkingSyncVersions = false);
    }
  }

  Future<void> _testS3Connection() async {
    setState(() => _busy = true);
    try {
      await _saveSync();
      final repository = ref.read(vaultRepositoryProvider);
      final connection = await repository.loadSyncConnection();
      if (connection == null) throw StateError('S3 配置未保存');
      final service = CloudSyncService(
        repository,
        client: ref.read(httpClientProvider),
      );
      await service.testS3Connection(connection);
      _message('S3 连接成功');
      await _refreshSyncVersions();
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectGitHub() async {
    setState(() => _busy = true);
    try {
      final auth = GitHubAuthService(client: ref.read(httpClientProvider));
      final authorization = await auth.start();
      if (!mounted) return;
      final token = await showAppleDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _GitHubDeviceFlowDialog(
          authorization: authorization,
          auth: auth,
        ),
      );
      if (token == null || !mounted) return;
      providerSecret.text = token;
      resourceId.clear();
      await _saveSync();
      try {
        final user = await auth.currentUser(token);
        _githubUser = user['login']?.toString();
      } on GitHubAuthNetworkException {
        _githubUser = null;
      }
      await _saveSync();
      if (mounted) setState(() {});
      await _refreshSyncVersions();
      _message('GitHub 登录成功，将自动查找 Netcatty Gist');
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logoutGitHub() async {
    providerSecret.clear();
    resourceId.clear();
    _githubUser = null;
    await _saveSync();
    if (mounted) {
      setState(() {
        _syncVersions = null;
        _syncVersionsError = null;
      });
    }
    _message('已退出 GitHub');
  }

  Future<void> _sync({bool confirmShrink = false}) async {
    setState(() => _busy = true);
    try {
      await _saveSync();
      final result = await ref
          .read(autoSyncControllerProvider.notifier)
          .synchronizeNow(confirmShrink: confirmShrink);
      _syncVersions = result.versions;
      final updatedConnection =
          await ref.read(vaultRepositoryProvider).loadSyncConnection();
      resourceId.text = updatedConnection?.resourceId ?? resourceId.text;
      if (mounted) setState(() {});
      _message(result.message);
    } on SyncShrinkException catch (error) {
      if (!mounted) return;
      final confirmed = await showAppleDialog<bool>(
        context: context,
        builder: (context) => AppleAlertDialog(
          title: const LText('确认大量删除'),
          destructive: true,
          content: Text('$error\n\n仅当你确认这些删除是本人操作时才继续。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LText('确认删除并同步')),
          ],
        ),
      );
      if (confirmed == true && mounted) await _sync(confirmShrink: true);
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmForcePull() async {
    final confirmed = await showAppleDialog<bool>(
      context: context,
      builder: (context) => AppleAlertDialog(
        icon: const Icon(Icons.cloud_download_outlined),
        title: const LText('确认强制拉取？'),
        destructive: true,
        content: const LText(
          '将忽略本地所有未同步的修改，直接从云端拉取完整备份并覆盖本地保险库数据。此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const LText('强制拉取'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _forcePull();
  }

  Future<void> _forcePull() => _runExclusiveSync(
        () => ref.read(autoSyncControllerProvider.notifier).forcePullNow(),
      );

  Future<void> _confirmForcePush() async {
    final confirmed = await showAppleDialog<bool>(
      context: context,
      builder: (context) => AppleAlertDialog(
        icon: const Icon(Icons.cloud_upload_outlined),
        title: const LText('确认强制推送？'),
        destructive: true,
        content: const LText(
          '将跳过合并与冲突检查，直接用当前本地保险库覆盖云端备份，云端独有的更改将被清除。此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const LText('强制推送'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _forcePush();
  }

  Future<void> _forcePush() => _runExclusiveSync(
        () => ref.read(autoSyncControllerProvider.notifier).forcePushNow(),
      );

  Future<void> _runExclusiveSync(
    Future<CloudSyncResult> Function() operation,
  ) async {
    setState(() => _busy = true);
    try {
      await _saveSync();
      final result = await operation();
      _syncVersions = result.versions;
      _syncVersionsError = null;
      final updatedConnection =
          await ref.read(vaultRepositoryProvider).loadSyncConnection();
      resourceId.text = updatedConnection?.resourceId ?? resourceId.text;
      if (mounted) setState(() {});
      _message(result.message);
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAiProviders() async {
    try {
      final repository = ref.read(vaultRepositoryProvider);
      await repository.aiWorkspace.migrateLegacyProvider(
          await repository.loadSettings(),
          await repository.readAiApiKey() ?? '');
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => AiProvidersPage(workspace: repository.aiWorkspace)));
    } catch (error) {
      if (mounted) _message('$error');
    }
  }

  Widget _backgroundPreview() {
    if (customBackgroundPath.isEmpty) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: AspectRatio(
        aspectRatio: 16 / 7,
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Opacity(
            opacity: customBackgroundOpacity,
            child: Image.file(
              File(customBackgroundPath),
              key: ValueKey('custom-background-preview-$customBackgroundPath'),
              fit: BoxFit.cover,
              alignment: resolveCustomBackgroundAlignment(
                customBackgroundAlignment,
              ),
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => const Center(
                child: LText('背景图片无法读取，请重新选择'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickBackgroundImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: false,
        withReadStream: true,
      );
      if (result == null || result.files.isEmpty) return;
      final selected = result.files.single;
      final stored = await _backgroundImageService.persist(
        sourcePath: selected.path,
        bytes: selected.bytes,
        stream: selected.readStream,
        extension: selected.extension,
      );
      if (customBackgroundPath.isNotEmpty &&
          customBackgroundPath != _persistedBackgroundPath) {
        await _backgroundImageService.remove(customBackgroundPath);
      }
      if (!mounted) {
        await _backgroundImageService.remove(stored);
        return;
      }
      setState(() {
        customBackgroundPath = stored;
        customBackgroundEnabled = true;
      });
      _autoSaveAppearance();
    } catch (error) {
      _message('选择背景图片失败：$error');
    }
  }

  Future<void> _removeBackgroundImage() async {
    final staged = customBackgroundPath;
    if (staged.isNotEmpty && staged != _persistedBackgroundPath) {
      await _backgroundImageService.remove(staged);
    }
    if (!mounted) return;
    setState(() {
      customBackgroundPath = '';
      customBackgroundEnabled = false;
    });
    _autoSaveAppearance();
  }

  String _backgroundAlignmentLabel(String value) => switch (value) {
        'topLeft' => '左上',
        'topCenter' => '顶部居中',
        'topRight' => '右上',
        'centerLeft' => '左侧居中',
        'centerRight' => '右侧居中',
        'bottomLeft' => '左下',
        'bottomCenter' => '底部居中',
        'bottomRight' => '右下',
        _ => '居中',
      };

  Future<void> _saveAppearance({bool silent = false}) async {
    final current = ref.read(settingsControllerProvider);
    await ref.read(settingsControllerProvider.notifier).update(
          current.copyWith(
            themeMode: themeMode,
            uiThemeId: uiThemeId,
            terminalFontSize: terminalFontSize,
            sftpSyntaxHighlight: sftpSyntaxHighlight,
            terminalSecureKeyboard: terminalSecureKeyboard,
            customBackgroundEnabled: customBackgroundEnabled,
            customBackgroundPath: customBackgroundPath,
            customBackgroundOpacity: customBackgroundOpacity,
            customBackgroundAlignment: customBackgroundAlignment,
            customBackgroundScope: customBackgroundScope,
            floatingNavigationBar: floatingNavigationBar,
            tabAnimation: tabAnimation,
            liquidGlassMode: liquidGlassMode,
            language: language,
          ),
        );
    final previousBackgroundPath = _persistedBackgroundPath;
    _persistedBackgroundPath = customBackgroundPath;
    if (previousBackgroundPath.isNotEmpty &&
        previousBackgroundPath != customBackgroundPath) {
      await _backgroundImageService.remove(previousBackgroundPath);
    }
    if (!silent) _message('外观设置已保存');
  }

  Future<void> _confirmClearAutocompleteHistory() async {
    final confirmed = await showAppleDialog<bool>(
      context: context,
      builder: (context) => AppleAlertDialog(
        icon: const Icon(Icons.delete_outline),
        title: const LText('清空命令补全历史？'),
        destructive: true,
        content: const LText(
          '将永久删除本地记录的命令历史与补全建议，此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const LText('全部清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(commandHistoryStoreProvider).clearAll();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: LText('已清空命令补全历史')),
    );
  }

  Future<void> _setTerminalSecureKeyboard(bool value) async {
    final previous = terminalSecureKeyboard;
    setState(() {
      terminalSecureKeyboard = value;
      _savingTerminalSecureKeyboard = true;
    });
    try {
      await ref
          .read(settingsControllerProvider.notifier)
          .updateTerminalSecureKeyboard(value);
    } catch (error) {
      if (!mounted) return;
      setState(() => terminalSecureKeyboard = previous);
      _message('安全键盘设置保存失败：$error');
    } finally {
      if (mounted) {
        setState(() => _savingTerminalSecureKeyboard = false);
      }
    }
  }

  Future<void> _selectTheme(Brightness brightness) async {
    final selected = await showAppleBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => _ThemePicker(
        brightness: brightness,
        selectedId: uiThemeId,
      ),
    );
    if (selected != null && mounted) _setAppearance(() => uiThemeId = selected);
  }

  Future<void> _import() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (result == null) return;
    try {
      final file = result.files.single;
      final bytes = file.bytes ?? await File(file.path!).readAsBytes();
      final vault = VaultData.fromJson(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
      await ref.read(vaultControllerProvider.notifier).replace(vault);
      _message('已导入 ${vault.hosts.length} 台主机');
    } catch (error) {
      _message('导入失败：$error');
    }
  }

  Future<void> _export() async {
    try {
      final vault = await ref.read(vaultControllerProvider.notifier).ready();
      final result = await VaultExportService().export(vault);
      if (result == VaultExportResult.saved) _message('导出完成');
    } catch (error) {
      _message('导出失败：$error');
    }
  }

  void _message(String value) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: LText(value)));
    }
  }
}

enum _SettingsSection {
  appearance,
  terminal,
  island,
  language,
  sync,
  agent,
  security,
}

class _SettingsRouteObserver extends NavigatorObserver {
  _SettingsRouteObserver({required this.onRoutePopped});

  final ValueChanged<_SettingsPageRoute<void>> onRoutePopped;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is _SettingsPageRoute<void>) {
      onRoutePopped(route);
    }
    super.didPop(route, previousRoute);
  }
}

class _SettingsPage<T> extends Page<T> {
  const _SettingsPage({
    required super.key,
    required this.child,
  });

  final Widget child;

  @override
  Route<T> createRoute(BuildContext context) =>
      _SettingsPageRoute<T>(page: this);
}

class _SettingsPageRoute<T> extends PageRoute<T> {
  _SettingsPageRoute({required _SettingsPage<T> page}) : super(settings: page);

  _SettingsPage<T> get _page => settings as _SettingsPage<T>;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  bool get opaque => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 260);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);

  void finishPopImmediately() {
    final routeController = controller;
    if (routeController != null &&
        routeController.status == AnimationStatus.reverse &&
        !isActive) {
      routeController.value = 0.0;
    }
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) =>
      Semantics(
        scopesRoute: true,
        explicitChildNodes: true,
        child: _page.child,
      );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final theme = Theme.of(context);
    final scaffoldBackground = theme.scaffoldBackgroundColor;
    final opaqueBackground = scaffoldBackground.a >= 1.0;
    final isApplePlatform = theme.platform == TargetPlatform.iOS ||
        theme.platform == TargetPlatform.macOS;

    if (!opaqueBackground) {
      final secondaryOpacity = secondaryAnimation.drive(
        Tween<double>(begin: 1.0, end: 0.0).chain(
          CurveTween(curve: const Interval(0.0, 0.48, curve: Curves.easeOut)),
        ),
      );
      final primaryOpacity = animation.drive(
        CurveTween(curve: const Interval(0.52, 1.0, curve: Curves.easeOut)),
      );
      final primaryPosition = animation.drive(
        Tween<Offset>(begin: const Offset(0.08, 0), end: Offset.zero).chain(
          _DirectionalCurveTween(
            animation: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeOutCubic.flipped,
          ),
        ),
      );
      return FadeTransition(
        opacity: secondaryOpacity,
        child: FadeTransition(
          opacity: primaryOpacity,
          child: SlideTransition(
            position: primaryPosition,
            child: child,
          ),
        ),
      );
    }

    if (isApplePlatform) {
      return CupertinoRouteTransitionMixin.buildPageTransitions<T>(
        this,
        context,
        animation,
        secondaryAnimation,
        child,
      );
    }

    final secondaryPosition = secondaryAnimation.drive(
      Tween<Offset>(begin: Offset.zero, end: const Offset(-0.22, 0)).chain(
        _DirectionalCurveTween(
          animation: secondaryAnimation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeOutCubic.flipped,
        ),
      ),
    );
    final primaryPosition = animation.drive(
      Tween<Offset>(begin: const Offset(1.0, 0), end: Offset.zero).chain(
        _DirectionalCurveTween(
          animation: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeOutCubic.flipped,
        ),
      ),
    );
    return SlideTransition(
      position: secondaryPosition,
      transformHitTests: false,
      child: SlideTransition(
        position: primaryPosition,
        child: ColoredBox(
          color: scaffoldBackground,
          child: child,
        ),
      ),
    );
  }
}

class _DirectionalCurveTween extends Animatable<double> {
  const _DirectionalCurveTween({
    required this.animation,
    required this.curve,
    required this.reverseCurve,
  });

  final Animation<double> animation;
  final Curve curve;
  final Curve reverseCurve;

  @override
  double transform(double t) {
    if (t == 0.0 || t == 1.0) return t;
    final active =
        animation.status == AnimationStatus.reverse ? reverseCurve : curve;
    return active.transform(t);
  }
}
