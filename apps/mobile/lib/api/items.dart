/// The items of the API contract (docs/api/README.md, "Items").
library;

/// A note, a link or a file. Clients compare ids for equality only, and never sort by them or by
/// [createdAt].
sealed class Item {
  const Item({required this.id, required this.createdAt});

  /// The item's opaque id.
  final String id;

  /// When it was sent, in UTC. For display only.
  final DateTime createdAt;

  /// Reads one item from its JSON, or returns null for a kind this version doesn't know or a value
  /// that doesn't match the contract. Unknown properties are ignored.
  static Item? tryParse(Object? json) {
    if (json is! Map<String, Object?>) return null;

    final id = json['id'];
    final createdAt = json['createdAt'];

    if (id is! String || id.isEmpty || createdAt is! String) return null;

    final when = DateTime.tryParse(createdAt)?.toUtc();

    if (when == null) return null;

    switch (json['kind']) {
      case 'note':
        final text = json['text'];

        return text is String
            ? NoteItem(id: id, createdAt: when, text: text)
            : null;

      case 'link':
        final url = json['url'];
        final title = json['title'];

        if (url is! String || (title != null && title is! String)) return null;

        return LinkItem(
          id: id,
          createdAt: when,
          url: url,
          title: title as String?,
        );

      case 'file':
        final name = json['name'];
        final size = json['size'];
        final mediaType = json['mediaType'];

        return name is String &&
                name.isNotEmpty &&
                size is int &&
                size >= 0 &&
                mediaType is String
            ? FileItem(
                id: id,
                createdAt: when,
                name: name,
                size: size,
                mediaType: mediaType,
              )
            : null;

      default:
        return null;
    }
  }
}

/// A note: text exactly as it was sent.
final class NoteItem extends Item {
  const NoteItem({
    required super.id,
    required super.createdAt,
    required this.text,
  });

  final String text;

  @override
  bool operator ==(Object other) =>
      other is NoteItem &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.text == text;

  @override
  int get hashCode => Object.hash(id, createdAt, text);

  @override
  String toString() => 'NoteItem($id, $text)';
}

/// A link, with an optional title.
final class LinkItem extends Item {
  const LinkItem({
    required super.id,
    required super.createdAt,
    required this.url,
    this.title,
  });

  final String url;
  final String? title;

  @override
  bool operator ==(Object other) =>
      other is LinkItem &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.url == url &&
      other.title == title;

  @override
  int get hashCode => Object.hash(id, createdAt, url, title);

  @override
  String toString() => 'LinkItem($id, $url)';
}

/// A file: its name, size and type. Its bytes are fetched apart (`GET /api/items/{id}/file`).
final class FileItem extends Item {
  const FileItem({
    required super.id,
    required super.createdAt,
    required this.name,
    required this.size,
    required this.mediaType,
  });

  /// The name as it was sent. This phone's file system may be stricter (`savedFileName`).
  final String name;

  /// How many bytes the file has. It may be 0.
  final int size;

  /// The type the API told from the first bytes. For an icon only: it isn't exact, and Office
  /// documents are `application/zip`.
  final String mediaType;

  /// Whether to ask the API for a picture of it. There may be none, as for a HEIC photo: which
  /// formats have one is the API's to know.
  bool get isImage => mediaType.startsWith('image/');

  @override
  bool operator ==(Object other) =>
      other is FileItem &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.name == name &&
      other.size == size &&
      other.mediaType == mediaType;

  @override
  int get hashCode => Object.hash(id, createdAt, name, size, mediaType);

  // Without the name, which is never logged
  @override
  String toString() => 'FileItem($id)';
}

/// One page of the feed, newest first. [nextCursor] is null on the last page.
final class ItemPage {
  const ItemPage(this.items, this.nextCursor);

  /// Reads a page, skipping the items whose kind this version doesn't know.
  factory ItemPage.fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      throw const FormatException('An item page must be an object');
    }

    final items = json['items'];
    final cursor = json['nextCursor'];

    if (items is! List || (cursor != null && cursor is! String)) {
      throw const FormatException('An item page needs items and nextCursor');
    }

    return ItemPage([
      for (final i in items) ?Item.tryParse(i),
    ], cursor as String?);
  }

  final List<Item> items;
  final String? nextCursor;
}
