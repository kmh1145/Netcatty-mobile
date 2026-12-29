import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/host.dart';
import '../domain/models/note.dart';
import '../domain/models/vault.dart';
import '../infrastructure/storage/vault_repository.dart';

class VaultState {
  const VaultState({this.data, this.loading = false, this.error});
  final VaultData? data;
  final bool loading;
  final Object? error;
}

final vaultControllerProvider =
    StateNotifierProvider<VaultController, VaultState>((ref) {
  final controller = VaultController(ref.watch(vaultRepositoryProvider));
  unawaited(controller.load());
  return controller;
});

class VaultController extends StateNotifier<VaultState> {
  VaultController(this.repository)
      : super(
          VaultState(
            data: repository.loadVaultPreview(),
            loading: true,
          ),
        );
  final VaultRepository repository;
  Future<VaultData>? _activeLoad;

  /// Tail of the queue of vault mutations. Each mutation reads the vault only
  /// after the previous one has saved, so concurrent edits (an edit while the
  /// post-connect timestamp is still being written, a double-tapped save)
  /// can no longer overwrite each other with stale snapshots.
  Future<void> _mutations = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _mutations.then((_) => action());
    _mutations = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> load() async {
    state = VaultState(data: state.data, loading: true);
    final operation = repository.loadVault();
    _activeLoad = operation;
    try {
      final data = await operation;
      if (mounted) state = VaultState(data: data);
    } catch (error) {
      if (mounted) {
        state = VaultState(data: state.data, error: error);
      }
    } finally {
      if (identical(_activeLoad, operation)) _activeLoad = null;
    }
  }

  /// Waits for platform-backed secrets to be available before an operation
  /// that connects, edits, exports, or saves the vault.
  Future<VaultData> ready() async {
    final active = _activeLoad;
    if (active != null) return active;
    final data = state.data;
    if (!state.loading && state.error == null && data != null) return data;
    final loaded = await repository.loadVault();
    state = VaultState(data: loaded);
    return loaded;
  }

  bool get hasBackup => repository.hasVaultBackup;

  Future<void> restoreFromBackup() => _serialized(() async {
        final restored = await repository.restoreVaultFromBackup();
        if (mounted) state = VaultState(data: restored);
      });

  Future<void> replace(VaultData vault, {bool remote = false}) =>
      _serialized(() => _save(vault, remote: remote));

  Future<void> _save(VaultData vault, {bool remote = false}) async {
    await repository.saveVault(vault, remote: remote);
    state = VaultState(data: vault);
  }

  Future<void> upsertHost(HostProfile host) =>
      _serialized(() => _upsertHost(host));

  Future<void> _upsertHost(HostProfile host) async {
    final vault = await ready();
    final stamped = HostProfile({
      ...host.data,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    });
    final hosts = [...vault.hosts];
    final index = hosts.indexWhere((value) => value.id == stamped.id);
    final previousGroup = index == -1 ? null : _normalizedGroup(hosts[index]);
    if (index == -1) {
      hosts.add(stamped);
    } else {
      hosts[index] = stamped;
    }
    await _save(
      vault.copyWith(
        hosts: hosts,
        customGroups: _updatedGroups(
          vault.customGroups,
          hosts,
          previousGroup: previousGroup,
          currentGroup: _normalizedGroup(stamped),
        ),
      ),
    );
  }

  Future<void> deleteHost(String id) => _serialized(() => _deleteHost(id));

  Future<void> _deleteHost(String id) async {
    final vault = await ready();
    final removedHost = vault.hosts.cast<HostProfile?>().firstWhere(
          (value) => value?.id == id,
          orElse: () => null,
        );
    final hosts = vault.hosts.where((value) => value.id != id).toList();
    await _save(
      vault.copyWith(
        hosts: hosts,
        customGroups: _updatedGroups(
          vault.customGroups,
          hosts,
          previousGroup:
              removedHost == null ? null : _normalizedGroup(removedHost),
        ),
      ),
    );
  }

  String? _normalizedGroup(HostProfile host) {
    final value = host.group?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  List<String> _updatedGroups(
    List<String> current,
    List<HostProfile> hosts, {
    String? previousGroup,
    String? currentGroup,
  }) {
    final groups = current
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: true);
    if (currentGroup != null && !groups.contains(currentGroup)) {
      groups.add(currentGroup);
    }
    if (previousGroup != null &&
        previousGroup != currentGroup &&
        !hosts.any((host) => _normalizedGroup(host) == previousGroup)) {
      groups.removeWhere((group) => group == previousGroup);
    }
    return groups.toSet().toList(growable: false);
  }

  Future<void> upsertKey(SshKeyProfile key) => _serialized(() async {
        final vault = await ready();
        final keys = [...vault.keys];
        final index = keys.indexWhere((value) => value.id == key.id);
        if (index < 0) {
          keys.add(key);
        } else {
          keys[index] = key;
        }
        await _save(vault.copyWith(keys: keys));
      });

  Future<void> deleteKey(String id) => _serialized(() async {
        final vault = await ready();
        await _save(
          vault.copyWith(
            keys: vault.keys.where((value) => value.id != id).toList(),
          ),
        );
      });

  Future<void> saveKeyPassphrases(Map<String, String> passphrases) =>
      _serialized(() async {
        if (passphrases.isEmpty) return;
        final vault = await ready();
        await _save(
          vault.copyWith(
            keys: [
              for (final key in vault.keys)
                if (passphrases.containsKey(key.id))
                  SshKeyProfile({
                    ...key.data,
                    'passphrase': passphrases[key.id],
                    'savePassphrase': true,
                  })
                else
                  key,
            ],
          ),
        );
      });

  /// Persists an accepted SSH host key fingerprint as device-local metadata
  /// inside the serialized queue so concurrent edits are never overwritten
  /// and no cloud upload is scheduled.
  Future<void> recordKnownHost({
    required String hostname,
    required int port,
    required String algorithm,
    required String fingerprint,
  }) =>
      _serialized(() async {
        final vault = await ready();
        final entries = (vault.extras['knownHosts'] as List? ?? const [])
            .whereType<Map>()
            .map((value) => Map<String, dynamic>.from(value))
            .toList();
        final index = entries.indexWhere(
          (value) =>
              value['hostname'] == hostname &&
              ((value['port'] as num?)?.toInt() ?? 22) == port,
        );
        final record = {
          'hostname': hostname,
          'port': port,
          'keyType': algorithm,
          'fingerprint': fingerprint,
          'acceptedAt': DateTime.now().millisecondsSinceEpoch,
        };
        if (index < 0) {
          entries.add(record);
        } else {
          entries[index] = record;
        }
        await _save(
          vault.copyWith(extras: {...vault.extras, 'knownHosts': entries}),
          remote: true,
        );
      });

  Future<void> upsertSnippet(CommandSnippet snippet) => _serialized(() async {
        if (state.error != null && state.data == null) throw state.error!;
        final vault =
            state.data ?? repository.loadVaultPreview() ?? VaultData.empty();
        final snippets = [...vault.snippets];
        final index = snippets.indexWhere((value) => value.id == snippet.id);
        if (index < 0) {
          snippets.add(snippet);
        } else {
          snippets[index] = snippet;
        }
        await _replaceMetadata(vault.copyWith(snippets: snippets));
      });

  Future<void> deleteSnippet(String id) => _serialized(() async {
        if (state.error != null && state.data == null) throw state.error!;
        final vault =
            state.data ?? repository.loadVaultPreview() ?? VaultData.empty();
        await _replaceMetadata(
          vault.copyWith(
            snippets: vault.snippets
                .where((value) => value.id != id)
                .toList(growable: false),
          ),
        );
      });

  Future<void> upsertNote(VaultNote note) => _serialized(() async {
        if (state.error != null && state.data == null) throw state.error!;
        final vault =
            state.data ?? repository.loadVaultPreview() ?? VaultData.empty();
        final notes = [...vaultNotesOf(vault)];
        final index = notes.indexWhere((value) => value.id == note.id);
        final stamped = note.copyWith(
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        if (index < 0) {
          notes.add(stamped);
        } else {
          notes[index] = stamped;
        }
        final noteGroups = vaultNoteGroupsOf(vault).toList(growable: true);
        final group = stamped.group;
        if (group != null && !noteGroups.contains(group)) {
          noteGroups.add(group);
        }
        await _replaceMetadata(
          withVaultNotes(vault, notes, noteGroups: noteGroups),
        );
      });

  Future<void> togglePinNote(String id) => _serialized(() async {
        if (state.error != null && state.data == null) throw state.error!;
        final vault =
            state.data ?? repository.loadVaultPreview() ?? VaultData.empty();
        final notes = [
          for (final note in vaultNotesOf(vault))
            if (note.id == id)
              note.copyWith(
                isPinned: !note.isPinned,
                updatedAt: DateTime.now().millisecondsSinceEpoch,
              )
            else
              note,
        ];
        await _replaceMetadata(withVaultNotes(vault, notes));
      });

  Future<void> deleteNote(String id) => _serialized(() async {
        if (state.error != null && state.data == null) throw state.error!;
        final vault =
            state.data ?? repository.loadVaultPreview() ?? VaultData.empty();
        final remaining = vaultNotesOf(vault)
            .where((value) => value.id != id)
            .toList(growable: false);
        await _replaceMetadata(withVaultNotes(vault, remaining));
      });

  Future<void> upsertAiSession(Map<String, dynamic> sessionJson) =>
      _serialized(() async {
        if (state.error != null && state.data == null) throw state.error!;
        final vault =
            state.data ?? repository.loadVaultPreview() ?? VaultData.empty();
        final id = sessionJson['id']?.toString() ?? '';
        if (id.isEmpty) return;
        final existing = (vault.extras['aiSessions'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final idx = existing.indexWhere((e) => e['id']?.toString() == id);
        if (idx >= 0) {
          existing[idx] = Map<String, dynamic>.from(sessionJson);
        } else {
          existing.insert(0, Map<String, dynamic>.from(sessionJson));
        }
        await _replaceMetadata(
          vault.copyWith(extras: {...vault.extras, 'aiSessions': existing}),
        );
      });

  Future<void> deleteAiSession(String id) => _serialized(() async {
        if (state.error != null && state.data == null) throw state.error!;
        final vault =
            state.data ?? repository.loadVaultPreview() ?? VaultData.empty();
        final existing = (vault.extras['aiSessions'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((e) => e['id']?.toString() != id)
            .toList(growable: false);
        await _replaceMetadata(
          vault.copyWith(extras: {...vault.extras, 'aiSessions': existing}),
        );
      });

  Future<void> _replaceMetadata(VaultData vault) async {
    final previous = state;
    state = VaultState(data: vault, loading: previous.loading);
    try {
      await repository.saveVaultMetadata(vault);
    } on Object catch (error) {
      state = VaultState(
        data: previous.data,
        loading: previous.loading,
        error: error,
      );
      rethrow;
    }
  }

  /// Stores the OS details detected after a connection on the host as
  /// currently stored. Like [markConnected] this is device-local telemetry:
  /// it neither bumps `updatedAt` nor schedules a cloud upload (desktop
  /// Netcatty fixed the same "SSH connect dirties auto-sync" issue), and an
  /// unchanged result writes nothing.
  Future<void> recordSystemInfo(String hostId, Map<String, Object?> fields) =>
      _serialized(() async {
        final vault = await ready();
        final index = vault.hosts.indexWhere((host) => host.id == hostId);
        if (index < 0) return;
        final current = vault.hosts[index];
        final unchanged = fields.entries.every(
          (entry) =>
              jsonEncode(current.data[entry.key]) == jsonEncode(entry.value),
        );
        if (unchanged) return;
        final hosts = [...vault.hosts];
        hosts[index] = HostProfile({...current.data, ...fields});
        final next = vault.copyWith(hosts: hosts);
        await repository.saveVaultMetadata(next, remote: true);
        if (mounted) state = VaultState(data: next);
      });

  Future<void> markConnected(HostProfile host) =>
      _serialized(() => _markConnected(host.id));

  Future<void> _markConnected(String hostId) async {
    final vault = await ready();
    final now = DateTime.now().millisecondsSinceEpoch;
    // Stamp the host as currently stored, not the copy captured when the
    // connection started: the user may have edited it in the meantime, and
    // writing the old copy back silently reverted that edit (upstream #38).
    final hosts = vault.hosts
        .map(
          (value) =>
              value.id == hostId ? value.copyWith(lastConnectedAt: now) : value,
        )
        .toList(growable: false);
    final next = vault.copyWith(hosts: hosts);
    // Connection recency is device-local telemetry in desktop Netcatty. Do
    // not schedule a cloud write just because a terminal was opened.
    await repository.saveVaultMetadata(next, remote: true);
    if (mounted) state = VaultState(data: next);
  }
}
