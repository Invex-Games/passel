import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/uploads.dart';
import 'file_names.dart';

/// The channel to `PhoneFiles.kt`.
const filesChannel = MethodChannel('link.passel.app/files');

/// A file on this phone that another app lends Passel: picked by the user, or shared. Its bytes
/// stay where they are, and are read from there as it is sent.
final class LocalFile {
  const LocalFile({
    required this.uri,
    required this.name,
    this.size,
    this.mediaType,
  });

  /// Reads one as `PhoneFiles.kt` describes it, or null when it isn't one.
  static LocalFile? tryParse(Object? value) {
    if (value case {'uri': final String uri} when uri.isNotEmpty) {
      return LocalFile(
        uri: uri,
        name: sendableFileName(
          value['name'] as String?,
          extension: value['extension'] as String?,
        ),
        size: switch (value['size']) {
          final int size when size >= 0 => size,
          _ => null,
        },
        mediaType: value['type'] as String?,
      );
    }

    return null;
  }

  /// Its `content://` address. Passel may read it for as long as the app stays open.
  final String uri;

  /// The name it will be sent under, already within the API's rules.
  final String name;

  /// Its size in bytes as the app that has it says, which may be wrong, or null when it doesn't
  /// say.
  final int? size;

  /// Its type as the app that has it says. For an icon only.
  final String? mediaType;

  /// Known to be too large to send.
  bool get isTooLarge => (size ?? 0) > maxFileSize;

  // Without the name and the address, which are never logged
  @override
  String toString() => 'LocalFile(${size ?? 'unknown size'})';
}

/// Something Android couldn't do with a file.
enum PhoneFileProblem {
  /// The file can't be read: it is gone, or the app that lent it takes it back.
  unreadable,

  /// The file can't be written.
  unwritable,

  /// The phone, or wherever the user chose to save, is full.
  noSpace,

  /// No app on the phone does this.
  noApp,

  /// Android's picker is open already.
  busy,
}

/// A [PhoneFileProblem], thrown. It says nothing of which file, so that nothing can log it.
final class PhoneFileException implements Exception {
  const PhoneFileException(this.problem);

  final PhoneFileProblem problem;

  @override
  String toString() => 'PhoneFileException(${problem.name})';
}

/// How opening a received file in another app went.
enum ViewResult {
  opened,

  /// There is no copy to open yet: [PhoneFiles.copyToOpen] makes one.
  missing,

  /// No app on the phone opens such a file.
  noApp,

  /// It is an Android app, which Passel may not install. Answered whether there is a copy or not.
  androidApp,
}

/// Where a received file's bytes go. Ends with [finish] or [discard].
abstract interface class FileWriter {
  Future<void> write(Uint8List bytes);

  /// The file is whole.
  Future<void> finish();

  /// The file won't be whole: none of it stays. Never throws.
  Future<void> discard();
}

/// What the app needs of Android's files. Every method but [FileWriter.discard] may throw a
/// [PhoneFileException].
abstract interface class PhoneFiles {
  /// Lets the user pick a file with Android's own picker, or answers null when they don't.
  Future<LocalFile?> pick();

  /// The bytes of [file], to upload.
  UploadSource source(LocalFile file);

  /// Lets the user choose where to save a file, starting from [name], or answers null when they
  /// don't. A file they already have there stays as it is until the new one is whole.
  Future<FileWriter?> save(String name);

  /// Makes the copy of the item [id] that [view] opens, named [name]. The copies of other items go.
  Future<FileWriter> copyToOpen(String id, String name);

  /// Opens the copy of the item [id] in another app, which may read it and nothing more.
  Future<ViewResult> view(String id, String name, String mediaType);

  /// Deletes the copy [copyToOpen] made of the item [id], and leaves any still being written.
  Future<void> forgetCopy(String id);

  /// Deletes every copy [copyToOpen] made.
  Future<void> forgetOpened();

  /// Keeps the screen from turning itself off, which would cut off a file on its way.
  Future<void> keepScreenOn(bool on);

  /// Leaves the app as its Home button does, without closing it.
  Future<void> moveToBack();
}

/// [PhoneFiles] over the platform channel.
final class PlatformPhoneFiles implements PhoneFiles {
  const PlatformPhoneFiles([this._channel = filesChannel]);

  final MethodChannel _channel;

  @override
  Future<LocalFile?> pick() async =>
      LocalFile.tryParse(await _call<Object>(_channel, 'pick'));

  @override
  UploadSource source(LocalFile file) => _PlatformSource(_channel, file.uri);

  @override
  Future<FileWriter?> save(String name) async {
    final handle = await _call<int>(_channel, 'save', {'name': name});
    return handle == null ? null : _PlatformWriter(_channel, handle);
  }

  @override
  Future<FileWriter> copyToOpen(String id, String name) async {
    final handle = await _call<int>(_channel, 'copyToOpen', {
      'id': id,
      'name': name,
    });
    return _PlatformWriter(_channel, handle!);
  }

  @override
  Future<ViewResult> view(String id, String name, String mediaType) async =>
      switch (await _call<String>(_channel, 'view', {
        'id': id,
        'name': name,
        'mediaType': mediaType,
      })) {
        'opened' => ViewResult.opened,
        'missing' => ViewResult.missing,
        'android-app' => ViewResult.androidApp,
        _ => ViewResult.noApp,
      };

  // Starting a copy deletes every finished one, this item's too, and one given up before its first
  // byte leaves nothing. forgetOpened would also take away the one another item is being copied to
  @override
  Future<void> forgetCopy(String id) async {
    try {
      await (await copyToOpen(id, 'deleted')).discard();
    } on PhoneFileException {
      // Nothing the user could do about it
    }
  }

  @override
  Future<void> forgetOpened() => _quietly('forgetOpened');

  @override
  Future<void> keepScreenOn(bool on) => _quietly('keepScreenOn', {'on': on});

  @override
  Future<void> moveToBack() => _quietly('moveToBack');

  Future<void> _quietly(String method, [Object? arguments]) async {
    try {
      await _call<Object>(_channel, method, arguments);
    } on PhoneFileException {
      // Nothing the user could do about it
    }
  }
}

final class _PlatformSource implements UploadSource {
  const _PlatformSource(this._channel, this._uri);

  final MethodChannel _channel;
  final String _uri;

  @override
  Future<FileReader> open() async {
    final opened = await _call<Map<Object?, Object?>>(_channel, 'open', {
      'uri': _uri,
    });
    return _PlatformReader(
      _channel,
      opened!['handle']! as int,
      opened['length'] as int?,
    );
  }
}

final class _PlatformReader implements FileReader {
  _PlatformReader(this._channel, this._handle, this.length);

  /// A few hundred round trips for the largest file, with little of it in memory at a time.
  static const _part = 256 * 1024;

  final MethodChannel _channel;
  final int _handle;

  @override
  final int? length;

  @override
  Future<Uint8List?> read() =>
      _call<Uint8List>(_channel, 'read', {'handle': _handle, 'most': _part});

  @override
  Future<void> close() async {
    try {
      await _call<Object>(_channel, 'close', {'handle': _handle});
    } on PhoneFileException {
      // It was only read, so nothing is lost
    }
  }
}

final class _PlatformWriter implements FileWriter {
  _PlatformWriter(this._channel, this._handle);

  final MethodChannel _channel;
  final int _handle;

  @override
  Future<void> write(Uint8List bytes) =>
      _call<Object>(_channel, 'write', {'handle': _handle, 'bytes': bytes});

  @override
  Future<void> finish() =>
      _call<Object>(_channel, 'finish', {'handle': _handle});

  @override
  Future<void> discard() async {
    try {
      await _call<Object>(_channel, 'discard', {'handle': _handle});
    } on PhoneFileException {
      // PhoneFiles.kt tries again at the app's next start
    }
  }
}

/// Calls `PhoneFiles.kt`, whose errors are codes with no text.
Future<T?> _call<T>(
  MethodChannel channel,
  String method, [
  Object? arguments,
]) async {
  try {
    return await channel.invokeMethod<T>(method, arguments);
  } on PlatformException catch (e) {
    throw PhoneFileException(switch (e.code) {
      'unreadable' => PhoneFileProblem.unreadable,
      'no-space' => PhoneFileProblem.noSpace,
      'no-app' => PhoneFileProblem.noApp,
      'busy' => PhoneFileProblem.busy,
      _ => PhoneFileProblem.unwritable,
    });
  } on MissingPluginException {
    // Not on Android, or in a test with no handler
    throw const PhoneFileException(PhoneFileProblem.noApp);
  }
}

/// Android's files; tests replace it.
final phoneFilesProvider = Provider<PhoneFiles>(
  (ref) => const PlatformPhoneFiles(),
);
