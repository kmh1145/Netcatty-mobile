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
  bool _loaded = false;
  Future<void> _mutations = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _mutations.then((_) => action());
    _mutations = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> load() => _serialized(() async {
        final loaded = await repository.loadSettings();
        _loaded = true;
        if (mounted) state = loaded;
      });

  Future<void> _persist(AppSettings next) async {
    final previous = state;
    state = next;
    try {
      await repository.saveSettings(next);
      _loaded = true;
    } catch (_) {
      state = previous;
      rethrow;
    }
  }

  Future<void> _mutate(AppSettings Function(AppSettings current) transform) =>
      _serialized(() async {
        if (!_loaded) {
          final loaded = await repository.loadSettings();
          _loaded = true;
          if (mounted) state = loaded;
        }
        await _persist(transform(state));
      });

  Future<void> update(AppSettings value) => _serialized(() => _persist(value));

  Future<void> updateTerminalImeSuggestions(bool enabled) =>
      _mutate((s) => s.copyWith(terminalImeSuggestions: enabled));

  Future<void> updateHostTapConnects(bool enabled) =>
      _mutate((s) => s.copyWith(hostTapConnects: enabled));

  Future<void> updateLiveActivityEnabled(bool enabled) =>
      _mutate((s) => s.copyWith(liveActivityEnabled: enabled));

  Future<void> updateLiveActivityShowCommand(bool enabled) =>
      _mutate((s) => s.copyWith(liveActivityShowCommand: enabled));

  Future<void> updateTerminalTapToKeyboard(bool enabled) =>
      _mutate((s) => s.copyWith(terminalTapToKeyboard: enabled));

  Future<void> updateTerminalSecureKeyboard(bool enabled) =>
      _mutate((s) => s.copyWith(terminalSecureKeyboard: enabled));

  Future<void> updateTerminalSplitDirection(String direction) =>
      _mutate((s) => s.copyWith(terminalSplitDirection: direction));

  Future<void> updateTerminalAutocompleteEnabled(bool enabled) =>
      _mutate((s) => s.copyWith(terminalAutocompleteEnabled: enabled));

  Future<void> updateTerminalAutocompleteGhostText(bool enabled) => _mutate(
        (s) => s.copyWith(
          terminalAutocompleteGhostText: enabled,
          terminalAutocompletePopupMenu:
              enabled ? false : s.terminalAutocompletePopupMenu,
        ),
      );

  Future<void> updateTerminalAutocompletePopupMenu(bool enabled) => _mutate(
        (s) => s.copyWith(
          terminalAutocompletePopupMenu: enabled,
          terminalAutocompleteGhostText:
              enabled ? false : s.terminalAutocompleteGhostText,
        ),
      );

  Future<void> updateTerminalAutocompleteHistoryScope(String scope) =>
      _mutate((s) => s.copyWith(terminalAutocompleteHistoryScope: scope));

  Future<void> updateTerminalAutocompleteShowSnippets(bool enabled) =>
      _mutate((s) => s.copyWith(terminalAutocompleteShowSnippets: enabled));

  Future<void> updateAutoCheckUpdates(bool enabled) =>
      _mutate((s) => s.copyWith(autoCheckUpdates: enabled));

  Future<void> updateIncludeBetaUpdates(bool enabled) =>
      _mutate((s) => s.copyWith(includeBetaUpdates: enabled));

  Future<void> updateSkippedUpdateVersion(String version) =>
      _mutate((s) => s.copyWith(skippedUpdateVersion: version.trim()));

  Future<void> updateTerminalHighlightEnabled(bool enabled) =>
      _mutate((s) => s.copyWith(terminalHighlightEnabled: enabled));

  Future<void> updateTerminalHighlightRules(
    List<TerminalHighlightRule> rules,
  ) =>
      _mutate(
        (s) => s.copyWith(
          terminalHighlightRules:
              List<TerminalHighlightRule>.unmodifiable(rules),
        ),
      );

  Future<void> updateHostProbeEnabled(bool enabled) =>
      _mutate((s) => s.copyWith(hostProbeEnabled: enabled));

  Future<void> updateHostProbeTimeoutMs(int timeoutMs) => _mutate(
      (s) => s.copyWith(hostProbeTimeoutMs: timeoutMs.clamp(500, 10000)));

  Future<void> updateSftpPackedDownload(bool enabled) =>
      _mutate((s) => s.copyWith(sftpPackedDownload: enabled));
}
