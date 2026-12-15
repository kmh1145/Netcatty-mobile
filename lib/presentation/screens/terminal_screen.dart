import 'dart:async';
import 'package:flutter/gestures.dart';

import 'package:flutter/material.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:xterm2/xterm.dart';

import '../../application/session_controller.dart';
import '../../application/home_navigation.dart';
import '../../application/live_activity_controller.dart';
import '../../application/settings_controller.dart';
import '../../application/terminal_autocomplete_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../domain/models/settings.dart';
import '../../infrastructure/ai/ai_agent.dart';
import '../../infrastructure/ai/ai_service.dart';
import '../../infrastructure/autocomplete/command_history_store.dart';
import '../../infrastructure/autocomplete/command_spec_loader.dart';
import '../widgets/ai_panel.dart';
import '../widgets/ai_providers_page.dart';
import '../widgets/apple_controls.dart';
import '../../infrastructure/ssh/pane_aware_selection.dart';
import '../../infrastructure/ssh/ssh_service.dart';
import '../../infrastructure/ssh/terminal_picture_in_picture_service.dart';
import '../../infrastructure/storage/vault_repository.dart';
import '../../infrastructure/terminal/terminal_search_and_highlight.dart';
import '../widgets/empty_state.dart';
import '../widgets/custom_background.dart';
import '../widgets/ai_chat_sheet.dart';
import '../widgets/host_system_icon.dart';
import '../widgets/port_forward_sheet.dart';
import '../widgets/server_monitor_sheet.dart';
import '../widgets/ssh_key_deploy_dialog.dart';
import '../theme.dart';
import '../widgets/terminal_autocomplete_popup.dart';
import '../widgets/terminal_ghost_text.dart';
import '../widgets/terminal_highlight_rules_page.dart';
import '../widgets/terminal_search_bar.dart';
import '../widgets/terminal_special_keys.dart';
import '../widgets/system_management/system_management_sheet.dart';

part 'terminal_screen_pane.dart';

final terminalFullscreenProvider = StateProvider<bool>((ref) => false);
final terminalPictureInPictureProvider = StateProvider<bool>((ref) => false);

class TerminalScreen extends ConsumerStatefulWidget {
  const TerminalScreen({super.key});

  @override
  ConsumerState<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends ConsumerState<TerminalScreen> {
  String? _splitDirection;
  String? _primarySplitSessionId;
  String? _secondarySplitSessionId;
  int _focusedSplitPane = 0;
  StreamSubscription<bool>? _pictureInPictureSubscription;
  final _keyboard = _TerminalKeyboardBridge();
  final _autocomplete = _TerminalAutocompleteBridge();
  final _searchBridge = _TerminalSearchBridge();

  @override
  void initState() {
    super.initState();
    unawaited(CommandSpecLoader.instance.preload());
    _pictureInPictureSubscription =
        TerminalPictureInPictureService.stateChanges.listen((active) {
      if (!mounted) return;
      ref.read(terminalPictureInPictureProvider.notifier).state = active;
    });
  }

  @override
  void dispose() {
    _pictureInPictureSubscription?.cancel();
    _keyboard.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sessionControllerProvider);
    // Only the fields this page uses: changing the host sort order or the
    // Dynamic Island switch no longer rebuilds the terminals.
    final settings = ref.watch(
      settingsControllerProvider.select(
        (value) => (
          terminalFontSize: value.terminalFontSize,
          terminalSecureKeyboard: value.terminalSecureKeyboard,
          terminalTapToKeyboard: value.terminalTapToKeyboard,
          terminalImeSuggestions: value.terminalImeSuggestions,
          terminalQuickKeys: value.terminalQuickKeys,
          terminalCustomKeys: value.terminalCustomKeys,
          terminalSplitDirection: value.terminalSplitDirection,
          terminalAutocompleteEnabled: value.terminalAutocompleteEnabled,
          terminalAutocompleteGhostText: value.terminalAutocompleteGhostText,
          terminalAutocompletePopupMenu: value.terminalAutocompletePopupMenu,
          terminalAutocompleteHistoryScope:
              value.terminalAutocompleteHistoryScope,
          terminalAutocompleteShowSnippets:
              value.terminalAutocompleteShowSnippets,
          terminalHighlightEnabled: value.terminalHighlightEnabled,
          terminalHighlightRules: value.terminalHighlightRules,
          language: value.language,
          customBackground: hasCustomBackground(value),
        ),
      ),
    );
    final autocompleteSettings = AutocompleteSettingsData(
      enabled: settings.terminalAutocompleteEnabled,
      showGhostText: settings.terminalAutocompleteGhostText,
      showPopupMenu: settings.terminalAutocompletePopupMenu,
      historyScope: settings.terminalAutocompleteHistoryScope,
      showSnippets: settings.terminalAutocompleteShowSnippets,
      locale: settings.language,
    );
    final historyStore = ref.watch(commandHistoryStoreProvider);
    final snippets =
        ref.watch(vaultControllerProvider).data?.snippets ?? const [];
    final selectedPending = state.selectedPending;
    final visibleSession = selectedPending == null ? state.active : null;
    final fullscreen = ref.watch(terminalFullscreenProvider);
    final pictureInPicture = ref.watch(terminalPictureInPictureProvider);
    final customBackground = settings.customBackground;
    if ((fullscreen || pictureInPicture) && visibleSession == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (ref.read(terminalFullscreenProvider)) {
          ref.read(terminalFullscreenProvider.notifier).state = false;
        }
        if (ref.read(terminalPictureInPictureProvider)) {
          ref.read(terminalPictureInPictureProvider.notifier).state = false;
          unawaited(TerminalPictureInPictureService.stop());
        }
      });
    }
    final tabHosts = [
      ...state.sessions.map((value) => value.host),
      ...state.pendingConnections.map((value) => value.host),
    ];
    return SafeArea(
      child: Stack(
        children: [
          Positioned.fill(
            child: Column(
              children: [
                if (!fullscreen && !pictureInPicture)
                  SizedBox(
                    key: const ValueKey('terminal-tab-strip'),
                    height: 52,
                    child: Row(
                      children: [
                        const SizedBox(width: 12),
                        Icon(
                          Icons.terminal,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: state.tabCount == 0
                              ? const LText('终端')
                              : ReorderableListView.builder(
                                  scrollDirection: Axis.horizontal,
                                  buildDefaultDragHandles: false,
                                  itemCount: state.tabCount,
                                  proxyDecorator: (child, index, animation) {
                                    final disableAnimations =
                                        MediaQuery.disableAnimationsOf(context);
                                    if (disableAnimations) {
                                      return Material(
                                        type: MaterialType.transparency,
                                        color: Colors.transparent,
                                        shadowColor: Colors.transparent,
                                        elevation: 0,
                                        child: child,
                                      );
                                    }
                                    return AnimatedBuilder(
                                      animation: animation,
                                      builder: (context, child) {
                                        final t = Curves.easeOutCubic
                                            .transform(animation.value);
                                        return Transform.scale(
                                          scale: 1.0 + 0.04 * t,
                                          child: Material(
                                            type: MaterialType.transparency,
                                            color: Colors.transparent,
                                            shadowColor: Colors.transparent,
                                            elevation: 0,
                                            child: child,
                                          ),
                                        );
                                      },
                                      child: child,
                                    );
                                  },
                                  onReorderItem: ref
                                      .read(
                                        sessionControllerProvider.notifier,
                                      )
                                      .reorderSessionTab,
                                  itemBuilder: (_, index) {
                                    final host = tabHosts[index];
                                    final occurrence = tabHosts
                                        .take(index + 1)
                                        .where((value) => value.id == host.id)
                                        .length;
                                    final duplicateCount = tabHosts
                                        .where((value) => value.id == host.id)
                                        .length;
                                    if (index >= state.sessions.length) {
                                      final pending = state.pendingConnections[
                                          index - state.sessions.length];
                                      final failed = pending.phase ==
                                          PendingConnectionPhase.failed;
                                      return Padding(
                                        key: ValueKey(
                                          'pending-terminal-tab-${pending.id}',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 7,
                                          horizontal: 2,
                                        ),
                                        child: InputChip(
                                          selected: state.activePendingId ==
                                              pending.id,
                                          showCheckmark: false,
                                          avatar: failed
                                              ? const Icon(
                                                  Icons.error_outline,
                                                  size: 17,
                                                  color: Colors.redAccent,
                                                )
                                              : const SizedBox.square(
                                                  dimension: 14,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                  ),
                                                ),
                                          label: LText(
                                            duplicateCount > 1
                                                ? '${host.label} #$occurrence'
                                                : host.label,
                                          ),
                                          onPressed: () => ref
                                              .read(
                                                sessionControllerProvider
                                                    .notifier,
                                              )
                                              .activate(index),
                                          onDeleted: failed
                                              ? () => ref
                                                  .read(
                                                    sessionControllerProvider
                                                        .notifier,
                                                  )
                                                  .dismissPending(pending.id)
                                              : null,
                                        ),
                                      );
                                    }
                                    final session = state.sessions[index];
                                    return ReorderableDelayedDragStartListener(
                                      key: ValueKey(
                                        'terminal-tab-${session.id}',
                                      ),
                                      index: index,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 7,
                                          horizontal: 2,
                                        ),
                                        child: InputChip(
                                          selected: state.activeIndex == index,
                                          showCheckmark: false,
                                          avatar: Icon(
                                            session.connected
                                                ? Icons.circle
                                                : Icons.error_outline,
                                            size: session.connected ? 10 : 16,
                                            color: session.connected
                                                ? Colors.greenAccent
                                                : Colors.orangeAccent,
                                          ),
                                          label: LText(
                                            duplicateCount > 1
                                                ? '${session.host.label} #$occurrence'
                                                : session.host.label,
                                          ),
                                          onPressed: () {
                                            ref
                                                .read(
                                                  sessionControllerProvider
                                                      .notifier,
                                                )
                                                .activate(index);
                                            if (_splitDirection != null) {
                                              setState(() {
                                                if (_focusedSplitPane == 0) {
                                                  _primarySplitSessionId =
                                                      session.id;
                                                } else {
                                                  _secondarySplitSessionId =
                                                      session.id;
                                                }
                                              });
                                            }
                                          },
                                          onDeleted: () =>
                                              _confirmClose(index, session),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                        if (visibleSession != null) ...[
                          ApplePress(
                            child: IconButton(
                              key: const ValueKey('terminal-search-button'),
                              tooltip: localized('搜索缓冲区'),
                              onPressed: _searchBridge.toggle,
                              icon: const Icon(Icons.search),
                            ),
                          ),
                          ApplePress(
                            child: IconButton(
                              key: const ValueKey(
                                'terminal-performance-monitor',
                              ),
                              tooltip: localized('性能监控'),
                              onPressed: visibleSession.isSsh
                                  ? () =>
                                      _openPerformanceMonitor(visibleSession)
                                  : null,
                              icon: const Icon(Icons.monitor_heart_outlined),
                            ),
                          ),
                          ApplePopupMenuButton<String>(
                            key: const ValueKey('terminal-session-menu'),
                            tooltip: localized('更多'),
                            icon: const Icon(Icons.more_vert),
                            onSelected: (value) {
                              if (value == 'search') {
                                _searchBridge.open();
                              } else if (value == 'highlight-rules') {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) =>
                                        const TerminalHighlightRulesPage(),
                                  ),
                                );
                              } else if (value == 'deploy-key') {
                                showDeployPublicKeyDialog(
                                  context: context,
                                  ref: ref,
                                  initialHost: visibleSession.host,
                                  activeSession: visibleSession,
                                );
                              }
                            },
                            itemBuilder: (_) => [
                              const AppleMenuEntry(
                                value: 'search',
                                label: '搜索缓冲区',
                                icon: Icons.search,
                              ),
                              const AppleMenuEntry(
                                value: 'highlight-rules',
                                label: '关键字高亮',
                                icon: Icons.highlight_outlined,
                              ),
                              if (visibleSession.isSsh)
                                const AppleMenuEntry(
                                  value: 'deploy-key',
                                  label: '部署公钥',
                                  icon: Icons.vpn_key_outlined,
                                  startsSection: true,
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                if (pictureInPicture && visibleSession != null)
                  _TerminalPictureInPictureHeader(session: visibleSession),
                Expanded(
                  child: selectedPending != null
                      ? _ConnectionStatusPane(
                          pending: selectedPending,
                          onReturn: state.sessions.isEmpty
                              ? null
                              : () => ref
                                  .read(sessionControllerProvider.notifier)
                                  .activate(state.activeIndex),
                          onClose: selectedPending.phase ==
                                  PendingConnectionPhase.failed
                              ? () => ref
                                  .read(sessionControllerProvider.notifier)
                                  .dismissPending(selectedPending.id)
                              : null,
                          onCancel: selectedPending.phase ==
                                  PendingConnectionPhase.connecting
                              ? () => ref
                                  .read(sessionControllerProvider.notifier)
                                  .cancelPendingConnection(selectedPending.id)
                              : null,
                        )
                      : state.sessions.isEmpty
                          ? const EmptyState(
                              icon: Icons.terminal_outlined,
                              title: '没有活动会话',
                              subtitle: '从“保险库”选择主机开始连接。',
                            )
                          : Builder(
                              builder: (context) {
                                if (pictureInPicture ||
                                    _splitDirection == null) {
                                  return _TerminalPane(
                                    key: ValueKey(state.active!.id),
                                    session: state.active!,
                                    fontSize: settings.terminalFontSize,
                                    secureKeyboard:
                                        settings.terminalSecureKeyboard,
                                    tapToKeyboard:
                                        settings.terminalTapToKeyboard,
                                    imeSuggestions:
                                        settings.terminalImeSuggestions,
                                    keyboard:
                                        pictureInPicture ? null : _keyboard,
                                    autocompleteBridge:
                                        pictureInPicture ? null : _autocomplete,
                                    searchBridge:
                                        pictureInPicture ? null : _searchBridge,
                                    autocompleteSettings: autocompleteSettings,
                                    historyStore: historyStore,
                                    snippets: snippets,
                                    highlightEnabled:
                                        settings.terminalHighlightEnabled,
                                    highlightRules:
                                        settings.terminalHighlightRules,
                                    pictureInPicture: pictureInPicture,
                                    transparentBackground:
                                        customBackground && !pictureInPicture,
                                  );
                                }
                                final fallback = state.active!;
                                final primarySession = _resolveSplitSession(
                                  state.sessions,
                                  _primarySplitSessionId,
                                  fallback,
                                );
                                final secondaryPending = _findPending(
                                  state.pendingConnections,
                                  _secondarySplitSessionId,
                                );
                                if (secondaryPending == null &&
                                    _secondarySplitSessionId != null &&
                                    _secondarySplitSessionId !=
                                        primarySession.id &&
                                    !state.sessions.any(
                                      (s) => s.id == _secondarySplitSessionId,
                                    ) &&
                                    state.sessions.length == 1) {
                                  WidgetsBinding.instance
                                      .addPostFrameCallback((_) {
                                    if (mounted) _exitSplit();
                                  });
                                }
                                final secondarySession = _resolveSplitSession(
                                  state.sessions,
                                  _secondarySplitSessionId,
                                  fallback,
                                );
                                final isLeftRight =
                                    _splitDirection == 'leftRight';
                                final sharedSession = secondaryPending ==
                                        null &&
                                    primarySession.id == secondarySession.id;
                                final children = [
                                  Expanded(
                                    child: _buildSplitPane(
                                      paneIndex: 0,
                                      paneSession: primarySession,
                                      sessions: state.sessions,
                                      settings: settings,
                                      autocompleteSettings:
                                          autocompleteSettings,
                                      historyStore: historyStore,
                                      snippets: snippets,
                                      customBackground: customBackground,
                                      autoResize: true,
                                      avoidFullscreenPerfButton:
                                          fullscreen && !isLeftRight,
                                    ),
                                  ),
                                  isLeftRight
                                      ? const VerticalDivider(
                                          width: 1,
                                          thickness: 1,
                                        )
                                      : const Divider(
                                          height: 1,
                                          thickness: 1,
                                        ),
                                  Expanded(
                                    child: secondaryPending != null
                                        ? _ConnectionStatusPane(
                                            pending: secondaryPending,
                                            compact: true,
                                            onClose: secondaryPending.phase ==
                                                    PendingConnectionPhase
                                                        .failed
                                                ? () {
                                                    ref
                                                        .read(
                                                          sessionControllerProvider
                                                              .notifier,
                                                        )
                                                        .dismissPending(
                                                          secondaryPending.id,
                                                        );
                                                    if (state.sessions.length <
                                                        2) {
                                                      _exitSplit();
                                                    }
                                                  }
                                                : null,
                                            onCancel: secondaryPending.phase ==
                                                    PendingConnectionPhase
                                                        .connecting
                                                ? () {
                                                    ref
                                                        .read(
                                                          sessionControllerProvider
                                                              .notifier,
                                                        )
                                                        .cancelPendingConnection(
                                                          secondaryPending.id,
                                                        );
                                                    if (state.sessions.length <
                                                        2) {
                                                      _exitSplit();
                                                    }
                                                  }
                                                : null,
                                          )
                                        : _buildSplitPane(
                                            paneIndex: 1,
                                            paneSession: secondarySession,
                                            sessions: state.sessions,
                                            settings: settings,
                                            autocompleteSettings:
                                                autocompleteSettings,
                                            historyStore: historyStore,
                                            snippets: snippets,
                                            customBackground: customBackground,
                                            autoResize: !sharedSession,
                                            avoidFullscreenPerfButton:
                                                fullscreen && isLeftRight,
                                          ),
                                  ),
                                ];
                                return isLeftRight
                                    ? Row(children: children)
                                    : Column(children: children);
                              },
                            ),
                ),
                if (visibleSession != null && !pictureInPicture)
                  TerminalSpecialKeys(
                    keyboardOpen: _keyboard.open,
                    onShowKeyboard: _keyboard.show,
                    order: settings.terminalQuickKeys,
                    customKeys: settings.terminalCustomKeys,
                    inputController: visibleSession.input,
                    onSend: (text, {enter = false}) {
                      if (!enter &&
                          visibleSession.input.modifiers.isEmpty &&
                          _autocomplete.tryHandleQuickKey(text)) {
                        return;
                      }
                      ref
                          .read(sessionControllerProvider.notifier)
                          .send(text, enter: enter);
                    },
                    onAi: () => _openAi(visibleSession),
                    onPortForward: visibleSession.isSsh
                        ? () => showAppleBottomSheet<void>(
                              context: context,
                              isScrollControlled: true,
                              builder: (_) =>
                                  PortForwardSheet(session: visibleSession),
                            )
                        : null,
                    onSystemManagement: visibleSession.isSsh
                        ? () => showAppleBottomSheet<void>(
                              context: context,
                              useSafeArea: true,
                              isScrollControlled: true,
                              showGrabHandle: false,
                              backgroundColor: Colors.transparent,
                              builder: (_) => SystemManagementSheet(
                                session: visibleSession,
                                snippets: snippets,
                                onOpenTerminal: (label, command) =>
                                    _openManagedTerminal(
                                  visibleSession,
                                  label,
                                  command,
                                ),
                                onOpenSftp: (filePath) {
                                  ref
                                      .read(sftpNavigationRequestProvider
                                          .notifier)
                                      .state = SftpNavigationRequest(
                                    sessionId: visibleSession.id,
                                    filePath: filePath,
                                  );
                                  ref.read(homeTabProvider.notifier).state = 2;
                                },
                              ),
                            )
                        : null,
                    pictureInPicture: pictureInPicture,
                    onPictureInPicture: () =>
                        _togglePictureInPicture(visibleSession),
                    fullscreen: fullscreen,
                    onFullscreen: () => ref
                        .read(terminalFullscreenProvider.notifier)
                        .state = !fullscreen,
                    split: _splitDirection != null && state.sessions.isNotEmpty,
                    splitDirection:
                        _splitDirection ?? settings.terminalSplitDirection,
                    onSplit: state.sessions.isNotEmpty
                        ? () =>
                            _toggleSplit(state, settings.terminalSplitDirection)
                        : null,
                    onSelectSplitDirection: state.sessions.isNotEmpty
                        ? (direction) => direction == null
                            ? _exitSplit()
                            : _enterOrSwitchSplit(state, direction)
                        : null,
                    transparentBackground: customBackground,
                  ),
              ],
            ),
          ),
          if (fullscreen && !pictureInPicture && visibleSession != null)
            Positioned(
              top: 4,
              right: 4,
              child: Material(
                key: const ValueKey('terminal-floating-performance'),
                color: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withValues(alpha: .82),
                elevation: 2,
                shape: const CircleBorder(),
                child: IconButton(
                  key: const ValueKey('terminal-performance-monitor'),
                  tooltip: localized('性能监控'),
                  onPressed: visibleSession.isSsh
                      ? () => _openPerformanceMonitor(visibleSession)
                      : null,
                  icon: const Icon(Icons.monitor_heart_outlined),
                ),
              ),
            ),
        ],
      ),
    );
  }

  PendingTerminalConnection? _findPending(
    List<PendingTerminalConnection> pendingConnections,
    String? id,
  ) {
    if (id == null) return null;
    for (final pending in pendingConnections) {
      if (pending.id == id) return pending;
    }
    return null;
  }

  ActiveTerminalSession _resolveSplitSession(
    List<ActiveTerminalSession> sessions,
    String? preferredId,
    ActiveTerminalSession fallback,
  ) {
    if (preferredId != null) {
      for (final session in sessions) {
        if (session.id == preferredId) return session;
      }
    }
    return fallback;
  }

  String _sessionLabel(
    List<ActiveTerminalSession> sessions,
    int index,
  ) {
    final hostId = sessions[index].host.id;
    final duplicateCount =
        sessions.where((value) => value.host.id == hostId).length;
    if (duplicateCount <= 1) return sessions[index].host.label;
    final occurrence = sessions
        .take(index + 1)
        .where((value) => value.host.id == hostId)
        .length;
    return '${sessions[index].host.label} #$occurrence';
  }

  void _enterOrSwitchSplit(SessionState state, String direction) {
    if (state.sessions.isEmpty) return;
    if (_splitDirection != null) {
      setState(() => _splitDirection = direction);
      return;
    }
    final active = state.active!;
    final activeIndex = state.activeIndex.clamp(0, state.sessions.length - 1);
    final String secondaryId;
    if (state.sessions.length > 1) {
      secondaryId =
          state.sessions[(activeIndex + 1) % state.sessions.length].id;
    } else {
      secondaryId =
          ref.read(sessionControllerProvider.notifier).openSplitSession(active);
    }
    setState(() {
      _primarySplitSessionId = active.id;
      _secondarySplitSessionId = secondaryId;
      _focusedSplitPane = 0;
      _splitDirection = direction;
    });
  }

  void _toggleSplit(SessionState state, String preferredDirection) {
    if (_splitDirection != null) {
      _exitSplit();
    } else {
      _enterOrSwitchSplit(state, preferredDirection);
    }
  }

  void _exitSplit() {
    if (_splitDirection == null) return;
    final pendingId = _secondarySplitSessionId;
    if (pendingId != null) {
      final pending = _findPending(
        ref.read(sessionControllerProvider).pendingConnections,
        pendingId,
      );
      if (pending != null &&
          pending.phase == PendingConnectionPhase.connecting) {
        ref
            .read(sessionControllerProvider.notifier)
            .cancelPendingConnection(pendingId);
      }
    }
    setState(() {
      _splitDirection = null;
      _primarySplitSessionId = null;
      _secondarySplitSessionId = null;
      _focusedSplitPane = 0;
    });
  }

  void _focusSplitPane(
    int paneIndex,
    ActiveTerminalSession session,
    List<ActiveTerminalSession> sessions,
  ) {
    if (_focusedSplitPane != paneIndex && mounted) {
      setState(() => _focusedSplitPane = paneIndex);
    }
    final index = sessions.indexWhere((value) => value.id == session.id);
    if (index >= 0 &&
        ref.read(sessionControllerProvider).activeIndex != index) {
      ref.read(sessionControllerProvider.notifier).activate(index);
    }
  }

  void _selectSplitPaneSession(
    int paneIndex,
    ActiveTerminalSession session,
    List<ActiveTerminalSession> sessions,
  ) {
    setState(() {
      if (paneIndex == 0) {
        _primarySplitSessionId = session.id;
      } else {
        _secondarySplitSessionId = session.id;
      }
      _focusedSplitPane = paneIndex;
    });
    final index = sessions.indexWhere((value) => value.id == session.id);
    if (index >= 0) {
      ref.read(sessionControllerProvider.notifier).activate(index);
    }
  }

  Widget _buildSplitPane({
    required int paneIndex,
    required ActiveTerminalSession paneSession,
    required List<ActiveTerminalSession> sessions,
    required ({
      double terminalFontSize,
      bool terminalSecureKeyboard,
      bool terminalTapToKeyboard,
      bool terminalImeSuggestions,
      List<String> terminalQuickKeys,
      List<TerminalCustomKey> terminalCustomKeys,
      String terminalSplitDirection,
      bool terminalAutocompleteEnabled,
      bool terminalAutocompleteGhostText,
      bool terminalAutocompletePopupMenu,
      String terminalAutocompleteHistoryScope,
      bool terminalAutocompleteShowSnippets,
      bool terminalHighlightEnabled,
      List<TerminalHighlightRule> terminalHighlightRules,
      String language,
      bool customBackground,
    }) settings,
    required AutocompleteSettingsData autocompleteSettings,
    required CommandHistoryStore historyStore,
    required List<CommandSnippet> snippets,
    required bool customBackground,
    required bool autoResize,
    required bool avoidFullscreenPerfButton,
  }) {
    final focused = _focusedSplitPane == paneIndex;
    final labels = {
      for (var i = 0; i < sessions.length; i++)
        sessions[i].id: _sessionLabel(sessions, i),
    };
    return Stack(
      fit: StackFit.expand,
      children: [
        _TerminalPane(
          key: ValueKey('split-pane-$paneIndex-${paneSession.id}'),
          session: paneSession,
          fontSize: settings.terminalFontSize,
          secureKeyboard: settings.terminalSecureKeyboard,
          tapToKeyboard: settings.terminalTapToKeyboard,
          imeSuggestions: settings.terminalImeSuggestions,
          autoResize: autoResize,
          keyboard: focused ? _keyboard : null,
          autocompleteBridge: focused ? _autocomplete : null,
          searchBridge: focused ? _searchBridge : null,
          autocompleteSettings: autocompleteSettings,
          historyStore: historyStore,
          snippets: snippets,
          highlightEnabled: settings.terminalHighlightEnabled,
          highlightRules: settings.terminalHighlightRules,
          pictureInPicture: false,
          transparentBackground: customBackground,
          onActivate: () => _focusSplitPane(paneIndex, paneSession, sessions),
          hasTopRightOverlay: true,
        ),
        Positioned(
          top: 8,
          right: avoidFullscreenPerfButton ? 56 : 8,
          child: _SplitPaneServerPill(
            paneIndex: paneIndex,
            currentSession: paneSession,
            sessions: sessions,
            sessionLabels: labels,
            focused: focused,
            onSelected: (selected) =>
                _selectSplitPaneSession(paneIndex, selected, sessions),
          ),
        ),
      ],
    );
  }

  Future<void> _togglePictureInPicture(
    ActiveTerminalSession session,
  ) async {
    if (ref.read(terminalPictureInPictureProvider)) {
      await TerminalPictureInPictureService.stop();
      return;
    }
    final supported = await TerminalPictureInPictureService.isSupported();
    if (!supported) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: LText('当前设备或系统版本不支持终端画中画')),
      );
      return;
    }
    ref.read(terminalPictureInPictureProvider.notifier).state = true;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final scheme = Theme.of(context).colorScheme;
    final entered = await TerminalPictureInPictureService.enter(
      title: session.host.label,
      text: terminalPictureInPictureText(session.terminal),
      connected: session.connected,
      backgroundColor: scheme.surface.toARGB32(),
      foregroundColor: scheme.onSurface.toARGB32(),
      accentColor: scheme.primary.toARGB32(),
    );
    if (entered || !mounted) return;
    ref.read(terminalPictureInPictureProvider.notifier).state = false;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: LText('画中画初始化失败，请稍后重试')),
    );
  }

  void _openPerformanceMonitor(ActiveTerminalSession session) {
    showAppleBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => ServerMonitorSheet(session: session),
    );
  }

  Future<void> _confirmClose(
    int index,
    ActiveTerminalSession session,
  ) async {
    final close = await showAppleDialog<bool>(
          context: context,
          builder: (context) => AppleAlertDialog(
            icon: const Icon(Icons.warning_amber_outlined),
            title: const LText('关闭 SSH 标签页？'),
            destructive: true,
            content: LText(
              '将断开 ${session.host.label} '
              '(${session.host.username}@${session.host.hostname}) 的当前会话。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LText('断开并关闭'),
              ),
            ],
          ),
        ) ??
        false;
    if (!close || !mounted) return;
    await ref.read(sessionControllerProvider.notifier).close(index);
  }

  Future<void> _openManagedTerminal(
    ActiveTerminalSession parent,
    String label,
    String command,
  ) async {
    try {
      await ref.read(sessionControllerProvider.notifier).openManagedTerminal(
            parent,
            label: label,
            command: command,
          );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: LText('无法打开 $label：$error')),
      );
    }
  }

  bool _openingAi = false;

  Future<void> _openAi(ActiveTerminalSession session) async {
    if (_openingAi) return;
    _openingAi = true;
    // Chat needs its own idle/connect timeouts; the shared sync HTTP client
    // intentionally imposes a shorter header timeout.
    final service = AiService();
    try {
      final repository = ref.read(vaultRepositoryProvider);
      final settings = await repository.loadSettings();
      final apiKey = await repository.readAiApiKey() ?? '';
      final workspace = repository.aiWorkspace;
      if (!mounted || !await confirmAiRisk(context, workspace)) return;
      await workspace.migrateLegacyProvider(settings, apiKey);
      var profiles = await workspace.profiles();
      if (profiles.isEmpty) {
        if (!mounted) return;
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => AiProvidersPage(workspace: workspace)));
        profiles = await workspace.profiles();
        if (profiles.isEmpty) return;
      }
      final savedProfile = await workspace.activeProfile();
      final activeProfile = profiles.any((p) => p.id == savedProfile)
          ? savedProfile
          : profiles.first.id;
      final preferredModel = activeProfile == null
          ? null
          : await workspace.preferredModel(activeProfile);
      final remember = await workspace.remembersHistory(session.host.id);
      final history = await workspace.conversation(session.host.id);
      if (!mounted) return;
      // iOS only lets the Dynamic Island change while the app is leaving the
      // foreground, so later Catty alerts are notifications; ask while the
      // user is here (iOS asks only once).
      if (settings.aiBackgroundAlerts) {
        unawaited(ref
            .read(liveActivityControllerProvider)
            .requestNotificationPermission());
      }
      await showAppleBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showGrabHandle: false,
        backgroundColor: Colors.transparent,
        enableDrag: false,
        builder: (context) => ResizableAiPanel(
          builder: (onResize) => AiChatSheet(
            onResize: onResize,
            handleKeyboardInsets: false,
            host: session.host,
            settings: settings,
            apiKey: apiKey,
            service: service,
            initialMessages: remember ? history.messages : const [],
            initialSummary: remember ? history.summary : '',
            workspace: workspace,
            profiles: profiles,
            initialProfileId: activeProfile,
            initialProfileModel: preferredModel,
            rememberHistory: remember,
            onMessagesChanged: (_) {},
            onTerminalContextChanged: (enabled) async {
              final current = await repository.loadSettings();
              await ref
                  .read(settingsControllerProvider.notifier)
                  .update(current.copyWith(aiIncludeTerminalContext: enabled));
            },
            terminalContext: () => terminalAiContextText(session.terminal),
            onModelChanged: (model) async {
              final current = await repository.loadSettings();
              await ref.read(settingsControllerProvider.notifier).update(
                    current.copyWith(aiModel: model),
                  );
            },
            onReasoningEffortChanged: (effort) async {
              final current = await repository.loadSettings();
              await ref.read(settingsControllerProvider.notifier).update(
                    current.copyWith(aiReasoningEffort: effort),
                  );
            },
            // Catty's own commands use a separate exec channel on this
            // session's SSH connection; Telnet has none (suggestions only).
            commandRunner: session.sshClient == null
                ? null
                : SshAgentCommandRunner(() => session.sshClient),
            onBackgroundAlert: (kind, title, body) {
              if (!mounted) return;
              ref.read(liveActivityControllerProvider).cattyStatus(CattyAlert(
                    kind: kind,
                    title: title,
                    body: body,
                    sessionId: session.id,
                  ));
            },
            onApprovalModeChanged: (mode) async {
              final current = await repository.loadSettings();
              await ref.read(settingsControllerProvider.notifier).update(
                    current.copyWith(aiApprovalMode: mode),
                  );
            },
            onCommand: (command, execute) async {
              ref.read(sessionControllerProvider.notifier).sendToSession(
                    session.id,
                    command,
                    enter: execute,
                  );
            },
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: LText('$error')));
      }
    } finally {
      service.close();
      _openingAi = false;
    }
  }
}
