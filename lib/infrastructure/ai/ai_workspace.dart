import 'dart:async';
import 'dart:convert';

import '../../domain/models/settings.dart';
import 'ai_agent_step.dart';
import 'ai_provider_presets.dart';
import 'ai_service.dart';

/// Mobile-only configuration. Never serialized into the desktop vault.
class AiProviderProfile {
  const AiProviderProfile({
    required this.id,
    required this.name,
    required this.endpoint,
    required this.models,
    this.apiKey = '',
    this.jsonMode = false,
    this.reasoning = true,
    this.apiFormat = 'openai',
    this.favoriteModels = const [],
  });

  final String id, name, endpoint, apiKey;
  final List<String> models;
  final bool jsonMode, reasoning;

  /// `'openai'` or `'anthropic'`.
  final String apiFormat;
  final List<String> favoriteModels;

  AppSettings apply(AppSettings base) => base.copyWith(
        aiEndpoint: endpoint,
        aiModels: models,
        aiModel: models.first,
      );

  AiProviderProfile copyWith({
    String? id,
    String? name,
    String? endpoint,
    String? apiKey,
    List<String>? models,
    bool? jsonMode,
    bool? reasoning,
    String? apiFormat,
    List<String>? favoriteModels,
  }) =>
      AiProviderProfile(
        id: id ?? this.id,
        name: name ?? this.name,
        endpoint: endpoint ?? this.endpoint,
        apiKey: apiKey ?? this.apiKey,
        models: models ?? this.models,
        jsonMode: jsonMode ?? this.jsonMode,
        reasoning: reasoning ?? this.reasoning,
        apiFormat: apiFormat ?? this.apiFormat,
        favoriteModels: favoriteModels ?? this.favoriteModels,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'endpoint': endpoint,
        'apiKey': apiKey,
        'models': models,
        'jsonMode': jsonMode,
        'reasoning': reasoning,
        'apiFormat': normalizeAiApiFormat(apiFormat, endpoint: endpoint),
        if (favoriteModels.isNotEmpty) 'favoriteModels': favoriteModels,
      };

  factory AiProviderProfile.fromJson(Map<String, dynamic> value) {
    final endpoint = value['endpoint'] as String;
    final migrateLegacyDefault = isOfficialOpenAiEndpoint(endpoint);
    final models = (value['models'] as List? ?? [])
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .map((s) => migrateLegacyDefault && s == legacyDefaultAiModel
            ? defaultAiModel
            : s)
        .toSet()
        .toList();
    final favorites = (value['favoriteModels'] as List? ?? const [])
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    return AiProviderProfile(
      id: value['id'] as String,
      name: value['name'] as String,
      endpoint: endpoint,
      apiKey: value['apiKey'] as String? ?? '',
      models: models.isEmpty ? [defaultAiModel] : models,
      jsonMode: value['jsonMode'] == true,
      reasoning: value['reasoning'] != false,
      apiFormat: normalizeAiApiFormat(
        value['apiFormat']?.toString(),
        endpoint: endpoint,
      ),
      favoriteModels: favorites,
    );
  }
}

/// Derives a concise single-line title for a chat thread.
String deriveAiThreadTitle(List<AiChatMessage> messages,
    {String fallback = '新对话'}) {
  final firstUser = messages
      .where((m) => m.role == AiChatRole.user && m.content.trim().isNotEmpty)
      .firstOrNull;
  if (firstUser == null) return fallback;
  final stripped = firstUser.content
      .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
      .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (stripped.isEmpty) return fallback;
  if (stripped.length <= 28) return stripped;
  return '${stripped.substring(0, 28)}…';
}

/// A named conversation thread scoped to a host (or synced from desktop).
class AiChatThread {
  const AiChatThread({
    required this.id,
    required this.hostId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.summary = '',
    this.messages = const [],
    this.syncedToVault = false,
  });

  final String id;
  final String hostId;
  final String title;
  final int createdAt;
  final int updatedAt;
  final String summary;
  final List<AiChatMessage> messages;
  final bool syncedToVault;

  AiConversation toConversation() =>
      AiConversation(messages: messages, summary: summary);

  AiChatThread copyWith({
    String? title,
    int? updatedAt,
    String? summary,
    List<AiChatMessage>? messages,
    bool? syncedToVault,
  }) =>
      AiChatThread(
        id: id,
        hostId: hostId,
        title: title ?? this.title,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        summary: summary ?? this.summary,
        messages: messages ?? this.messages,
        syncedToVault: syncedToVault ?? this.syncedToVault,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'hostId': hostId,
        'title': title,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'summary': summary,
        'syncedToVault': syncedToVault,
        'messages': messages
            .map((m) => {
                  'role': m.role.name,
                  'content': m.content,
                  'command': m.command,
                  if (m.steps.isNotEmpty)
                    'steps': m.steps.map((step) => step.toJson()).toList(),
                })
            .toList(),
      };

  factory AiChatThread.fromJson(Map<String, dynamic> json) {
    final fallbackTitle = '新对话';
    return AiChatThread(
      id: json['id']?.toString() ?? '',
      hostId: json['hostId']?.toString() ?? '',
      title: json['title']?.toString() ?? fallbackTitle,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      summary: json['summary']?.toString() ?? '',
      syncedToVault: json['syncedToVault'] == true,
      messages: (json['messages'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => AiChatMessage(
                role: m['role'] == 'assistant'
                    ? AiChatRole.assistant
                    : AiChatRole.user,
                content: m['content'] as String? ?? '',
                command: m['command'] as String?,
                steps: (m['steps'] as List? ?? const [])
                    .whereType<Map>()
                    .map((step) =>
                        AiAgentStep.fromJson(Map<String, dynamic>.from(step)))
                    .toList(growable: false),
              ))
          .toList(),
    );
  }
}

class AiConversation {
  const AiConversation({this.messages = const [], this.summary = ''});
  final List<AiChatMessage> messages;
  final String summary;
  Map<String, dynamic> toJson() => {
        'summary': summary,
        'messages': messages
            .map((m) => {
                  'role': m.role.name,
                  'content': m.content,
                  'command': m.command,
                  if (m.steps.isNotEmpty)
                    'steps': m.steps.map((step) => step.toJson()).toList(),
                })
            .toList()
      };
  factory AiConversation.fromJson(Map<String, dynamic> json) => AiConversation(
      summary: json['summary'] as String? ?? '',
      messages: (json['messages'] as List? ?? [])
          .whereType<Map>()
          .map((m) => AiChatMessage(
              role: m['role'] == 'assistant'
                  ? AiChatRole.assistant
                  : AiChatRole.user,
              content: m['content'] as String? ?? '',
              command: m['command'] as String?,
              steps: (m['steps'] as List? ?? const [])
                  .whereType<Map>()
                  .map((step) =>
                      AiAgentStep.fromJson(Map<String, dynamic>.from(step)))
                  .toList(growable: false)))
          .toList());
}

/// Stores secrets and chat history through the same secure store as vault keys.
/// Serial writes ensure an older callback cannot resurrect a deleted history.
class AiWorkspace {
  AiWorkspace({required this.read, required this.write});
  final Future<String?> Function(String) read;
  final Future<void> Function(String, String?) write;
  Future<void> _pending = Future.value();
  Future<void> _save(String key, String? value) {
    final next = _pending.then((_) => write(key, value));
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<List<AiProviderProfile>> profiles() async {
    await _pending;
    final value = await read('profiles');
    if (value == null) return [];
    return (jsonDecode(value) as List)
        .map((v) =>
            AiProviderProfile.fromJson(Map<String, dynamic>.from(v as Map)))
        .toList();
  }

  /// Import legacy mobile configuration once without changing the shared vault.
  /// The marker prevents a deleted imported provider from being resurrected.
  Future<void> migrateLegacyProvider(AppSettings settings, String apiKey) {
    final next = _pending.then((_) async {
      if (await read('legacyMigrated') == 'true') return;
      bool isKnownDefaultModel(String model) =>
          model == defaultAiModel || model == legacyDefaultAiModel;
      final configured = apiKey.trim().isNotEmpty ||
          settings.aiEndpoint != const AppSettings().aiEndpoint ||
          !isKnownDefaultModel(settings.aiModel) ||
          settings.aiModels.any((model) => !isKnownDefaultModel(model));
      if (configured) {
        final raw = await read('profiles');
        final entries = raw == null
            ? <AiProviderProfile>[]
            : (jsonDecode(raw) as List)
                .map((v) => AiProviderProfile.fromJson(
                    Map<String, dynamic>.from(v as Map)))
                .toList();
        var migrated = entries
            .where((p) =>
                p.id == 'legacy-mobile' ||
                (p.endpoint == settings.aiEndpoint &&
                    p.apiKey == apiKey &&
                    p.models.contains(settings.aiModel)))
            .firstOrNull;
        if (migrated == null) {
          migrated = AiProviderProfile(
              id: 'legacy-mobile',
              name: '原有配置',
              endpoint: settings.aiEndpoint,
              apiKey: apiKey,
              models: {settings.aiModel, ...settings.aiModels}.toList());
          entries.add(migrated);
          await write(
              'profiles', jsonEncode(entries.map((p) => p.toJson()).toList()));
        }
        if (await read('activeProfile') == null) {
          await write('activeProfile', migrated.id);
        }
        await write('model.${migrated.id}', settings.aiModel);
      }
      await write('legacyMigrated', 'true');
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<bool> riskAcknowledged() async {
    await _pending;
    return await read('riskAcknowledged') == 'true';
  }

  Future<void> acknowledgeRisk() => _save('riskAcknowledged', 'true');

  Future<void> saveProfiles(List<AiProviderProfile> profiles) =>
      _save('profiles', jsonEncode(profiles.map((p) => p.toJson()).toList()));
  Future<String?> activeProfile() async {
    await _pending;
    return read('activeProfile');
  }

  Future<void> setActiveProfile(String? id) => _save('activeProfile', id);
  Future<String?> preferredModel(String id) async {
    await _pending;
    return read('model.$id');
  }

  Future<void> setPreferredModel(String id, String model) =>
      _save('model.$id', model);

  Future<List<String>> favoriteModels(String scopeId) async {
    await _pending;
    final raw = await read('favorites.$scopeId');
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList(growable: false);
    } on FormatException {
      return const [];
    }
  }

  Future<List<String>> toggleFavoriteModel(String scopeId, String model) {
    final next = _pending.then((_) async {
      final raw = await read('favorites.$scopeId');
      final set = <String>{};
      if (raw != null) {
        try {
          set.addAll((jsonDecode(raw) as List).whereType<String>());
        } on FormatException {
          // Reset corrupt entry.
        }
      }
      if (!set.remove(model)) set.add(model);
      final list = set.toList()..sort();
      await write('favorites.$scopeId', jsonEncode(list));
      return List<String>.unmodifiable(list);
    });
    _pending = next.catchError((Object _) => const <String>[]);
    return next;
  }

  Future<AiConversation> conversation(String hostId) async {
    await _pending;
    final value = await read('history.$hostId');
    return value == null
        ? const AiConversation()
        : AiConversation.fromJson(jsonDecode(value) as Map<String, dynamic>);
  }

  Future<void> saveConversation(String hostId, AiConversation? conversation) {
    final next = _pending.then((_) async {
      // Also enforce the preference at write time: a late UI callback must
      // not resurrect history after the user turned persistence off.
      if (conversation != null && await read('remember.$hostId') == 'false') {
        return;
      }
      await write('history.$hostId',
          conversation == null ? null : jsonEncode(conversation.toJson()));
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<List<AiChatThread>> _readThreadsUnlocked(String hostId) async {
    final raw = await read('threads.$hostId');
    if (raw != null) {
      try {
        final decoded = (jsonDecode(raw) as List)
            .whereType<Map>()
            .map((v) => AiChatThread.fromJson(Map<String, dynamic>.from(v)))
            .where((t) => t.id.isNotEmpty)
            .toList();
        decoded.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        return decoded;
      } on FormatException {
        // Fall through to legacy check.
      }
    }
    final legacy = await read('history.$hostId');
    if (legacy != null) {
      try {
        final conv =
            AiConversation.fromJson(jsonDecode(legacy) as Map<String, dynamic>);
        if (conv.messages.isNotEmpty || conv.summary.isNotEmpty) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final migrated = AiChatThread(
            id: 'legacy-$hostId',
            hostId: hostId,
            title: deriveAiThreadTitle(conv.messages),
            createdAt: now,
            updatedAt: now,
            summary: conv.summary,
            messages: conv.messages,
          );
          await write('threads.$hostId', jsonEncode([migrated.toJson()]));
          await write('activeThread.$hostId', migrated.id);
          return [migrated];
        }
      } on FormatException {
        // Ignore corrupt legacy history.
      }
    }
    return [];
  }

  Future<List<AiChatThread>> threads(String hostId) async {
    await _pending;
    if (await read('remember.$hostId') == 'false') return const [];
    return _readThreadsUnlocked(hostId);
  }

  Future<String?> activeThreadId(String hostId) async {
    await _pending;
    return read('activeThread.$hostId');
  }

  Future<void> setActiveThreadId(String hostId, String? threadId) =>
      _save('activeThread.$hostId', threadId);

  Future<void> saveThread(String hostId, AiChatThread thread) {
    final next = _pending.then((_) async {
      if (await read('remember.$hostId') == 'false') return;
      final list = await _readThreadsUnlocked(hostId);
      final idx = list.indexWhere((t) => t.id == thread.id);
      if (idx >= 0) {
        list[idx] = thread;
      } else {
        list.insert(0, thread);
      }
      list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      // Keep the most recent 40 threads per host in secure storage.
      final capped = list.length > 40 ? list.sublist(0, 40) : list;
      await write('threads.$hostId',
          jsonEncode(capped.map((t) => t.toJson()).toList()));
      await write('activeThread.$hostId', thread.id);
      await write(
          'history.$hostId', jsonEncode(thread.toConversation().toJson()));
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<void> deleteThread(String hostId, String threadId) {
    final next = _pending.then((_) async {
      final list = await _readThreadsUnlocked(hostId);
      list.removeWhere((t) => t.id == threadId);
      await write(
          'threads.$hostId', jsonEncode(list.map((t) => t.toJson()).toList()));
      final active = await read('activeThread.$hostId');
      if (active == threadId) {
        final replacement = list.firstOrNull;
        await write('activeThread.$hostId', replacement?.id);
        await write(
          'history.$hostId',
          replacement == null
              ? null
              : jsonEncode(replacement.toConversation().toJson()),
        );
      }
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<void> renameThread(String hostId, String threadId, String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return Future.value();
    final next = _pending.then((_) async {
      final list = await _readThreadsUnlocked(hostId);
      final idx = list.indexWhere((t) => t.id == threadId);
      if (idx < 0) return;
      list[idx] = list[idx].copyWith(title: trimmed);
      await write(
          'threads.$hostId', jsonEncode(list.map((t) => t.toJson()).toList()));
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<bool> remembersHistory(String hostId) async {
    await _pending;
    return await read('remember.$hostId') != 'false';
  }

  Future<void> setRememberHistory(String hostId, bool value) async {
    await _save('remember.$hostId', '$value');
    if (!value) {
      await saveConversation(hostId, null);
      await _save('threads.$hostId', null);
      await _save('activeThread.$hostId', null);
    }
  }
}

/// Best-effort redaction, not a guarantee. The preview remains user-reviewable.
String redactAiText(String text,
    {Iterable<String> identities = const [], bool redactSecrets = true}) {
  var result = text;
  if (redactSecrets) {
    result = result.replaceAll(
        RegExp(
            r'-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----'),
        '[PRIVATE KEY REDACTED]');
    result = result.replaceAllMapped(
        RegExp(
            r'(authorization\s*:\s*bearer\s+|(?:api[_-]?key|token|password|secret)\s*[=:]\s*)[^\s,;]+',
            caseSensitive: false),
        (m) => '${m[1]}[REDACTED]');
    result = result.replaceAll(
        RegExp(r'\b(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9_]{16,})\b'),
        '[TOKEN REDACTED]');
  }
  final sorted = identities.where((s) => s.isNotEmpty).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final identity in sorted) {
    result = result.replaceAll(identity, '[HOST]');
  }
  return result;
}
