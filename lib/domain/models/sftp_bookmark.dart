class SftpBookmark {
  const SftpBookmark({
    required this.id,
    required this.name,
    required this.path,
    required this.createdAt,
  });

  factory SftpBookmark.fromJson(Map<String, dynamic> json) => SftpBookmark(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        path: json['path']?.toString() ?? '',
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      );

  final String id;
  final String name;
  final String path;
  final int createdAt;

  SftpBookmark copyWith({
    String? id,
    String? name,
    String? path,
    int? createdAt,
  }) =>
      SftpBookmark(
        id: id ?? this.id,
        name: name ?? this.name,
        path: path ?? this.path,
        createdAt: createdAt ?? this.createdAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'path': path,
        'createdAt': createdAt,
      };
}

class HostSftpBookmarks {
  const HostSftpBookmarks({
    this.bookmarks = const [],
    this.recentPaths = const [],
  });

  static const int maxRecentPaths = 8;

  factory HostSftpBookmarks.fromJson(Map<String, dynamic> json) =>
      HostSftpBookmarks(
        bookmarks: List<SftpBookmark>.unmodifiable(
          (json['bookmarks'] as List? ?? const [])
              .whereType<Map>()
              .map(
                (value) => SftpBookmark.fromJson(
                  Map<String, dynamic>.from(value),
                ),
              )
              .where((item) => item.id.isNotEmpty && item.path.isNotEmpty),
        ),
        recentPaths: List<String>.unmodifiable(
          (json['recentPaths'] as List? ?? const [])
              .map((value) => value.toString())
              .where((value) => value.isNotEmpty)
              .take(maxRecentPaths),
        ),
      );

  final List<SftpBookmark> bookmarks;
  final List<String> recentPaths;

  HostSftpBookmarks copyWith({
    List<SftpBookmark>? bookmarks,
    List<String>? recentPaths,
  }) =>
      HostSftpBookmarks(
        bookmarks: bookmarks == null
            ? this.bookmarks
            : List<SftpBookmark>.unmodifiable(bookmarks),
        recentPaths: recentPaths == null
            ? this.recentPaths
            : List<String>.unmodifiable(recentPaths.take(maxRecentPaths)),
      );

  Map<String, dynamic> toJson() => {
        'bookmarks': bookmarks.map((item) => item.toJson()).toList(),
        'recentPaths': recentPaths,
      };
}
