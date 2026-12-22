import 'dart:typed_data';

/// The API's largest file (docs/api/README.md, "The limits"): 100 MB, counted in binary.
const maxFileSize = 100 * 1024 * 1024;

/// A finished upload, waiting for a send to name it (`POST /api/uploads`). It waits an hour.
final class Upload {
  const Upload({required this.id, required this.size, required this.mediaType});

  /// Reads one from its JSON. Throws a [FormatException] when it isn't one.
  factory Upload.fromJson(Object? json) {
    if (json
        case {
          'id': final String id,
          'size': final int size,
          'mediaType': final String mediaType,
        }
        when id.isNotEmpty) {
      return Upload(id: id, size: size, mediaType: mediaType);
    }

    throw const FormatException('An upload needs id, size and mediaType');
  }

  /// Not the id the file's item will have.
  final String id;
  final int size;
  final String mediaType;
}

/// The bytes of a file to upload, which can be read again from the start: an upload the API refused
/// for its access token goes again with a new one.
abstract interface class UploadSource {
  /// Opens the file at its first byte.
  Future<FileReader> open();
}

/// An open file, read a part at a time so that it is never all in memory.
abstract interface class FileReader {
  /// How many bytes there are, when that is known for certain before reading them.
  int? get length;

  /// The next bytes, or null after the last.
  Future<Uint8List?> read();

  /// Closes the file. A [read] still waiting for its bytes ends.
  Future<void> close();
}

/// The file turned out, while it was sent, to be larger than [maxFileSize]: nothing before had
/// known its size.
final class FileTooLargeException implements Exception {
  const FileTooLargeException();
}

/// The file changed while it was sent: it has more or fewer bytes than it had at the start.
final class FileChangedException implements Exception {
  const FileChangedException();
}
