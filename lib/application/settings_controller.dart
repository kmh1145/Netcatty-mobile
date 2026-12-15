import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/settings.dart';
import '../infrastructure/storage/vault_repository.dart';

final settingsControllerProvider =
    StateNotifierProvider<SettingsController, AppSettings>((ref) {
  final controller = SettingsController(ref.watch(vaultRepositoryProvider));
  unawaited(controller.load());
  return controller;
});

class SettingsController extends StateNotifier<AppSettings> {
  SettingsController(this.repository) : super(repository.loadSettingsPreview());
  final VaultRepository repository;

  Future<void> load() async => state = await repository.loadSettings();

  Future<void> update(AppSettings value) async {
    final previous = state;
    state = value;
    try {
      await repository.saveSettings(value);
    } catch (_) {
      state = previous;
      rethrow;
    }
  }

  Future<void> updateTerminalImeSuggestions(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(terminalImeSuggestions: enabled));
  }

  Future<void> updateHostTapConnects(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(hostTapConnects: enabled));
  }

  Future<void> updateLiveActivityEnabled(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(liveActivityEnabled: enabled));
  }

  Future<void> updateLiveActivityShowCommand(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(liveActivityShowCommand: enabled));
  }

  Future<void> updateTerminalTapToKeyboard(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(terminalTapToKeyboard: enabled));
  }

  Future<void> updateTerminalSecureKeyboard(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(terminalSecureKeyboard: enabled));
  }

  Future<void> updateTerminalSplitDirection(String direction) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(terminalSplitDirection: direction));
  }

  Future<void> updateTerminalAutocompleteEnabled(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(terminalAutocompleteEnabled: enabled));
  }

  Future<void> updateTerminalAutocompleteGhostText(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(
      persisted.copyWith(
        terminalAutocompleteGhostText: enabled,
        terminalAutocompletePopupMenu:
            enabled ? false : persisted.terminalAutocompletePopupMenu,
      ),
    );
  }

  Future<void> updateTerminalAutocompletePopupMenu(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(
      persisted.copyWith(
        terminalAutocompletePopupMenu: enabled,
        terminalAutocompleteGhostText:
            enabled ? false : persisted.terminalAutocompleteGhostText,
      ),
    );
  }

  Future<void> updateTerminalAutocompleteHistoryScope(String scope) async {
    final persisted = await repository.loadSettings();
    await update(
      persisted.copyWith(terminalAutocompleteHistoryScope: scope),
    );
  }

  Future<void> updateTerminalAutocompleteShowSnippets(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(terminalAutocompleteShowSnippets: enabled));
  }

  Future<void> updateAutoCheckUpdates(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(autoCheckUpdates: enabled));
  }

  Future<void> updateIncludeBetaUpdates(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(includeBetaUpdates: enabled));
  }

  Future<void> updateSkippedUpdateVersion(String version) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(skippedUpdateVersion: version.trim()));
  }

  Future<void> updateTerminalHighlightEnabled(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(terminalHighlightEnabled: enabled));
  }

  Future<void> updateTerminalHighlightRules(
    List<TerminalHighlightRule> rules,
  ) async {
    final persisted = await repository.loadSettings();
    await update(
      persisted.copyWith(
        terminalHighlightRules: List<TerminalHighlightRule>.unmodifiable(rules),
      ),
    );
  }

  Future<void> updateHostProbeEnabled(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(hostProbeEnabled: enabled));
  }

  Future<void> updateHostProbeTimeoutMs(int timeoutMs) async {
    final persisted = await repository.loadSettings();
    await update(
      persisted.copyWith(hostProbeTimeoutMs: timeoutMs.clamp(500, 10000)),
    );
  }

  Future<void> updateSftpPackedDownload(bool enabled) async {
    final persisted = await repository.loadSettings();
    await update(persisted.copyWith(sftpPackedDownload: enabled));
  }
}
