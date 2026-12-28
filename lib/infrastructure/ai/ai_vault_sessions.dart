import '../../domain/models/vault.dart';
import 'ai_service.dart';
import 'ai_workspace.dart';

/// Reads desktop/cloud `aiSessions` from [VaultData.extras] as mobile threads.
List<AiChatThread> vaultAiSessionsOf(VaultData? vault) {
  final raw = vault?.extras['aiSessions'];
  if (raw is! List) return const [];
  final threads = <AiChatThread>[];
  for (final item in raw.whereType<Map>()) {
    final id = item['id']?.toString() ?? '';
    if (id.isEmpty) continue;
    final rawMsgs = (item['messages'] as List? ?? const []).whereType<Map>();
    final messages = <AiChatMessage>[];
    for (final msg in rawMsgs) {
      final role = msg['role']?.toString();
      if (role != 'user' && role != 'assistant') continue;
      final content = _messageContent(msg);
      if (content.trim().isEmpty) continue;
      messages.add(AiChatMessage(
        role: role == 'assistant' ? AiChatRole.assistant : AiChatRole.user,
        content: content,
        command: msg['command']?.toString(),
      ));
    }
    final updatedAt = (item['updatedAt'] as num?)?.toInt() ?? 0;
    final createdAt = (item['createdAt'] as num?)?.toInt() ?? updatedAt;
    final rawTitle = item['title']?.toString().trim() ?? '';
    final hostId =
        item['hostId']?.toString() ?? (item['scopeId']?.toString() ?? '');
    threads.add(AiChatThread(
      id: id,
      hostId: hostId,
      title: rawTitle.isNotEmpty ? rawTitle : deriveAiThreadTitle(messages),
      createdAt: createdAt,
      updatedAt: updatedAt,
      summary: item['summary']?.toString() ?? '',
      messages: messages,
      syncedToVault: true,
    ));
  }
  threads.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return threads;
}

String _messageContent(Map<dynamic, dynamic> msg) {
  final content = msg['content'];
  if (content is String) return content;
  if (content is List) {
    return content
        .whereType<Map>()
        .map((part) => part['text']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .join('\n');
  }
  return content?.toString() ?? '';
}

/// Converts a mobile [AiChatThread] into the desktop-compatible `aiSessions`
/// JSON shape so cloud sync merges messages cleanly by ID.
Map<String, dynamic> threadToVaultAiSessionJson(AiChatThread thread) {
  final messages = <Map<String, dynamic>>[];
  for (var i = 0; i < thread.messages.length; i++) {
    final msg = thread.messages[i];
    messages.add({
      'id': '${thread.id}-m$i',
      'role': msg.role.name,
      'content': msg.content,
      if (msg.command?.isNotEmpty == true) 'command': msg.command,
      if (msg.steps.isNotEmpty)
        'steps': msg.steps.map((s) => s.toJson()).toList(),
    });
  }
  return {
    'id': thread.id,
    'title': thread.title,
    if (thread.hostId.isNotEmpty) 'hostId': thread.hostId,
    'createdAt': thread.createdAt,
    'updatedAt': thread.updatedAt,
    if (thread.summary.isNotEmpty) 'summary': thread.summary,
    'messages': messages,
  };
}
