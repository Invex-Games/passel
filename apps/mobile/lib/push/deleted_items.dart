import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// The items this phone was told are deleted, by id, so that a new item's push that comes after its
/// deletion shows nothing: FCM promises no order, and the API may still be trying the first one when
/// it sends the second. Both isolates read and write it, and it outlives the app's process.
///
/// Each method may throw.
abstract interface class DeletedItems {
  /// Remembers that the item [id] is deleted.
  Future<void> add(String id);

  Future<bool> contains(String id);

  /// Forgets [id] again.
  Future<void> remove(String id);

  /// Forgets every id.
  Future<void> clear();
}

/// [DeletedItems] as empty files, each named by its item's id, in a directory of the app's own.
///
/// A file for each, because the main isolate and the background one (lib/push/background.dart) may
/// both add at once: creating a file loses nothing, where a list kept as one value would be read,
/// changed and written back, and the later write would drop the earlier one's id. Both isolates run in
/// one process, so each sees the other's files as soon as they are made, and they stay when the
/// process ends.
///
/// It is bounded two ways, by the files' own times:
///
/// - **[keepFor]:** FCM keeps a message for a phone it can't reach for up to four weeks, so after that
///   no push for the item can still come. Two days more leave room for the phone's clock. An addition
///   drops the older ones, looking for them once in [expireEvery].
/// - **[limit]:** FCM keeps at most 100 messages for a phone, so few deletions can come between a
///   new item's push that is still on its way and that item's own. One more than [limit] drops the
///   oldest, down to [trimTo], so that a long run of deletions doesn't sort the files each time.
final class FileDeletedItems implements DeletedItems {
  FileDeletedItems({
    Future<Directory> Function()? parent,
    DateTime Function()? now,
  }) : _parent = parent ?? getApplicationSupportDirectory,
       _now = now ?? DateTime.now;

  static const limit = 500;
  static const trimTo = 400;
  static const keepFor = Duration(days: 30);
  static const expireEvery = Duration(days: 1);

  /// The directory's name, which `android/app/src/main/res/xml/` leaves out of backups and of
  /// device-to-device transfer: the ids are what one installation was told.
  static const directoryName = 'deleted-items';

  final Future<Directory> Function() _parent;
  final DateTime Function() _now;

  // One addition at a time, so that a run of deletions doesn't list the directory many times at once
  Future<void> _adding = Future.value();
  DateTime? _expiredAt; // when the ids past [keepFor] were last looked for

  Future<Directory> _directory() async =>
      Directory('${(await _parent()).path}/$directoryName');

  /// Null for an id that isn't one of the API's, which are 1 to 32 letters and digits
  /// (docs/api/README.md). The id names a file and a push brings it, so nothing else is let near a
  /// path.
  Future<File?> _file(String id) async =>
      _isId.hasMatch(id) ? File('${(await _directory()).path}/$id') : null;

  static final _isId = RegExp(r'^[0-9A-Za-z]{1,32}$');

  @override
  Future<void> add(String id) {
    final added = _adding.then((_) => _add(id));
    _adding = added.catchError((Object _) {});
    return added;
  }

  Future<void> _add(String id) async {
    final file = await _file(id);
    if (file == null) return;

    // One that is there already keeps its time: a push for the item was sent before the first word
    // of its deletion
    await file.create(recursive: true);

    try {
      await _trim(file.parent, keep: id);
    } on FileSystemException {
      // The id is remembered all the same, and the next one trims again
    }
  }

  @override
  Future<bool> contains(String id) async =>
      await (await _file(id))?.exists() ?? false;

  @override
  Future<void> remove(String id) async {
    final file = await _file(id);
    if (file != null) await _delete(file);
  }

  @override
  Future<void> clear() async {
    final directory = await _directory();
    if (!await directory.exists()) return;
    await for (final entry in directory.list()) {
      await _delete(entry);
    }
  }

  /// Drops the ids past [keepFor], at the first addition and then once in [expireEvery], and the oldest
  /// ones past [limit]. Never [keep], the one just added.
  Future<void> _trim(Directory directory, {required String keep}) async {
    final now = _now();
    final expiredAt = _expiredAt;
    final expiryDue =
        expiredAt == null || now.difference(expiredAt) >= expireEvery;

    final entries = await directory.list().toList();
    if (!expiryDue && entries.length <= limit) return;

    final byAge = <({FileSystemEntity entry, DateTime added})>[
      for (final entry in entries)
        if (entry.uri.pathSegments.last != keep)
          (entry: entry, added: (await entry.stat()).modified),
    ]..sort((a, b) => a.added.compareTo(b.added));

    final expiry = now.subtract(keepFor);
    final tooMany = entries.length > limit ? entries.length - trimTo : 0;

    for (final (index, (:entry, :added)) in byAge.indexed) {
      if (index < tooMany || added.isBefore(expiry)) await _delete(entry);
    }
    _expiredAt = now;
  }

  static Future<void> _delete(FileSystemEntity entry) async {
    try {
      await entry.delete();
    } on FileSystemException {
      // The other isolate deleted it first, or it can't be: then it goes with the next trim
    }
  }
}

/// A list in memory: for tests.
final class MemoryDeletedItems implements DeletedItems {
  final ids = <String>{};

  @override
  Future<void> add(String id) async => ids.add(id);

  @override
  Future<bool> contains(String id) async => ids.contains(id);

  @override
  Future<void> remove(String id) async => ids.remove(id);

  @override
  Future<void> clear() async => ids.clear();
}
