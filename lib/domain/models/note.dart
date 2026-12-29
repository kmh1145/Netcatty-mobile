import 'vault.dart';

/// Lossless view over Netcatty's desktop `VaultNote` JSON model.
///
/// Unknown desktop/plugin fields remain in [data] and survive every save/sync.
class VaultNote {
  VaultNote(Map<String, dynamic> value)
      : data = Map<String, dynamic>.from(value);

  factory VaultNote.create({
    required String id,
    required String title,
    String content = '',
    String? group,
    List<String> tags = const [],
    bool isPinned = false,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return VaultNote({
      'id': id,
      'title': title,
      'content': content,
      if (group != null && group.trim().isNotEmpty) 'group': group.trim(),
      if (tags.isNotEmpty) 'tags': tags,
      'createdAt': now,
      'updatedAt': now,
      if (isPinned) 'isPinned': true,
    });
  }

  final Map<String, dynamic> data;

  String get id => data['id']?.toString() ?? '';
  String get title => data['title']?.toString() ?? '';
  String get content => data['content']?.toString() ?? '';
  String? get group {
    final value = data['group']?.toString().trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  List<String> get tags => (data['tags'] as List? ?? const [])
      .map((value) => value.toString())
      .where((value) => value.isNotEmpty)
      .toList(growable: false);
  List<String> get linkedHostIds => (data['linkedHostIds'] as List? ?? const [])
      .map((value) => value.toString())
      .where((value) => value.isNotEmpty)
      .toList(growable: false);
  int get createdAt => (data['createdAt'] as num?)?.toInt() ?? 0;
  int get updatedAt => (data['updatedAt'] as num?)?.toInt() ?? createdAt;
  int? get order => (data['order'] as num?)?.toInt();
  bool get isPinned => data['isPinned'] == true;
  bool get isConflictCopy => title.endsWith('(conflict copy)');

  VaultNote copyWith({
    String? title,
    String? content,
    String? group,
    bool clearGroup = false,
    List<String>? tags,
    bool? isPinned,
    int? updatedAt,
  }) {
    final next = Map<String, dynamic>.from(data);
    if (title != null) next['title'] = title;
    if (content != null) next['content'] = content;
    if (clearGroup) {
      next.remove('group');
    } else if (group != null) {
      final trimmed = group.trim();
      if (trimmed.isEmpty) {
        next.remove('group');
      } else {
        next['group'] = trimmed;
      }
    }
    if (tags != null) {
      if (tags.isEmpty) {
        next.remove('tags');
      } else {
        next['tags'] = tags;
      }
    }
    if (isPinned != null) next['isPinned'] = isPinned;
    if (updatedAt != null) next['updatedAt'] = updatedAt;
    return VaultNote(next);
  }

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(data);
}

List<VaultNote> vaultNotesOf(VaultData vault) {
  final raw = vault.extras['notes'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((item) => VaultNote(Map<String, dynamic>.from(item)))
      .toList(growable: false);
}

List<String> vaultNoteGroupsOf(VaultData vault) {
  final raw = vault.extras['noteGroups'];
  if (raw is! List) return const [];
  return raw
      .map((item) => item.toString().trim())
      .where((item) => item.isNotEmpty)
      .toSet()
      .toList(growable: false);
}

VaultData withVaultNotes(
  VaultData vault,
  List<VaultNote> notes, {
  List<String>? noteGroups,
}) {
  final extras = Map<String, dynamic>.from(vault.extras);
  extras['notes'] = notes.map((note) => note.toJson()).toList(growable: false);
  if (noteGroups != null) {
    extras['noteGroups'] = noteGroups;
  }
  return vault.copyWith(extras: extras);
}
