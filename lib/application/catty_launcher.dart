import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../domain/models/host.dart';
import '../domain/models/note.dart';
import '../infrastructure/ai/ai_vault_sessions.dart';
import '../infrastructure/ai/ai_workspace.dart';
import '../infrastructure/ssh/ssh_service.dart';
import '../infrastructure/ssh/terminal_picture_in_picture_service.dart';
import '../infrastructure/storage/vault_repository.dart';
import '../presentation/widgets/ai_chat_sheet.dart';
import '../presentation/widgets/ai_panel.dart';
import '../presentation/widgets/ai_providers_page.dart';
import '../presentation/widgets/apple_controls.dart';
import 'catty_session_controller.dart';
import 'live_activity_controller.dart';
import 'session_controller.dart';
import 'settings_controller.dart';
import 'vault_controller.dart';

/// Opens the persistent, session-scoped Catty Agent bottom sheet for [session].
///
/// Closing or minimizing the sheet never cancels an active task or drops
/// pending approvals — the run keeps living inside [cattySessionRegistryProvider].
Future<void> launchCattyForSession(
  BuildContext context,
  WidgetRef ref,
  ActiveTerminalSession session, {
  CattyAttachment? attachment,
  String? prefillPrompt,
}) async {
  final repository = ref.read(vaultRepositoryProvider);
  final settings = await repository.loadSettings();
  final apiKey = await repository.readAiApiKey() ?? '';
  final workspace = repository.aiWorkspace;
  if (!context.mounted || !await confirmAiRisk(context, workspace)) return;
  await workspace.migrateLegacyProvider(settings, apiKey);
  var profiles = await workspace.profiles();
  if (profiles.isEmpty) {
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AiProvidersPage(workspace: workspace),
      ),
    );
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
  final threads = remember
      ? await workspace.threads(session.host.id)
      : const <AiChatThread>[];
  final savedThreadId =
      remember ? await workspace.activeThreadId(session.host.id) : null;
  final initialThread =
      threads.where((t) => t.id == savedThreadId).firstOrNull ??
          threads.firstOrNull;
  final legacyHistory = remember && initialThread == null
      ? await workspace.conversation(session.host.id)
      : const AiConversation();

  if (!context.mounted) return;
  if (settings.aiBackgroundAlerts) {
    unawaited(
      ref.read(liveActivityControllerProvider).requestNotificationPermission(),
    );
  }

  final registry = ref.read(cattySessionRegistryProvider);
  final controller = registry.ensureController(
    session: session,
    workspace: workspace,
    terminalContext: () => terminalAiContextText(session.terminal),
    onVaultSessionSync: (thread) => ref
        .read(vaultControllerProvider.notifier)
        .upsertAiSession(threadToVaultAiSessionJson(thread)),
  );
  controller.hydrate(
    settings: settings,
    apiKey: apiKey,
    profiles: profiles,
    activeProfileId: activeProfile,
    preferredModel: preferredModel,
    rememberHistory: remember,
    initialThread: initialThread,
    initialMessages: legacyHistory.messages,
    initialSummary: legacyHistory.summary,
  );
  if (attachment != null) {
    controller.setAttachment(attachment);
  }

  final snippets = ref.read(vaultControllerProvider).data?.snippets ??
      const <CommandSnippet>[];

  controller.setSheetOpen(true);
  try {
    await showAppleBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showGrabHandle: false,
      backgroundColor: Colors.transparent,
      enableDrag: false,
      builder: (sheetContext) => ResizableAiPanel(
        builder: (onResize) => AiChatSheet(
          onResize: onResize,
          handleKeyboardInsets: false,
          host: session.host,
          settings: settings,
          apiKey: apiKey,
          service: controller.service,
          runController: controller,
          snippets: snippets,
          initialPrompt: prefillPrompt,
          initialMessages: controller.messages,
          initialSummary: controller.summary,
          workspace: workspace,
          profiles: profiles,
          initialProfileId: activeProfile,
          initialProfileModel: preferredModel,
          rememberHistory: remember,
          syncedThreadsProvider: () =>
              vaultAiSessionsOf(ref.read(vaultControllerProvider).data),
          onSyncThreadToVault: (thread) async {
            controller.threadSyncedToVault = true;
            final synced = thread.copyWith(syncedToVault: true);
            await ref
                .read(vaultControllerProvider.notifier)
                .upsertAiSession(threadToVaultAiSessionJson(synced));
            controller.persistCurrentThread();
          },
          onDeleteVaultThread: (id) =>
              ref.read(vaultControllerProvider.notifier).deleteAiSession(id),
          onSaveSnippet: (command, label) async {
            final snippet = CommandSnippet({
              'id': const Uuid().v4(),
              'label': label,
              'command': command,
            });
            await ref
                .read(vaultControllerProvider.notifier)
                .upsertSnippet(snippet);
          },
          onSaveNote: (title, content) async {
            final note = VaultNote.create(
              id: const Uuid().v4(),
              title: title,
              content: content,
              tags: const ['catty'],
            );
            await ref.read(vaultControllerProvider.notifier).upsertNote(note);
          },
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
            await ref
                .read(settingsControllerProvider.notifier)
                .update(current.copyWith(aiModel: model));
          },
          onReasoningEffortChanged: (effort) async {
            final current = await repository.loadSettings();
            await ref
                .read(settingsControllerProvider.notifier)
                .update(current.copyWith(aiReasoningEffort: effort));
          },
          commandRunner: controller.commandRunner,
          onBackgroundAlert: controller.onBackgroundAlert,
          onApprovalModeChanged: (mode) async {
            final current = await repository.loadSettings();
            await ref
                .read(settingsControllerProvider.notifier)
                .update(current.copyWith(aiApprovalMode: mode));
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
  } finally {
    controller.setSheetOpen(false);
  }
}
