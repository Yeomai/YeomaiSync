import 'message.dart';

class FavoriteFolder {
  const FavoriteFolder({
    required this.id,
    required this.name,
    required this.parentId,
    required this.createdAt,
  });

  final String id;
  final String name;
  final String? parentId;
  final DateTime createdAt;

  factory FavoriteFolder.fromJson(Map<String, dynamic> json) {
    return FavoriteFolder(
      id: json['id'] as String,
      name: json['name'] as String,
      parentId: json['parentId'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
    );
  }
}

class FavoriteEntry {
  const FavoriteEntry({
    required this.message,
    required this.folderId,
    required this.createdAt,
  });

  final Message message;
  final String folderId;
  final DateTime createdAt;

  factory FavoriteEntry.fromJson(Map<String, dynamic> json) {
    return FavoriteEntry(
      message: Message.fromJson(json['message'] as Map<String, dynamic>),
      folderId: json['folderId'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
    );
  }
}

class FavoritesSnapshot {
  const FavoritesSnapshot({required this.folders, required this.items});

  final List<FavoriteFolder> folders;
  final List<FavoriteEntry> items;

  factory FavoritesSnapshot.fromJson(Map<String, dynamic> json) {
    return FavoritesSnapshot(
      folders: (json['folders'] as List<dynamic>)
          .map((item) => FavoriteFolder.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      items: (json['items'] as List<dynamic>)
          .map((item) => FavoriteEntry.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
    );
  }
}
