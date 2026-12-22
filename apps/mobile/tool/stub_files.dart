/// The stub API's rules for files that need no state (docs/api, "Files"): the
/// limits, the refusals of an upload, a file's name and its media type.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

const maxFileSize = 104857600;

/// The problems an upload is refused with, as in docs/api/fixtures/problems, by
/// the names --refuse-uploads takes.
const uploadRefusals =
    <String, ({int status, String type, String title, String detail})>{
      'file-too-large': (
        status: 413,
        type: 'https://passel.link/problems/file-too-large',
        title: 'The file is too large',
        detail: 'A file can be at most 100 MB.',
      ),
      'storage-full': (
        status: 409,
        type: 'https://passel.link/problems/storage-full',
        title: 'Your storage is full',
        detail:
            'Your files can add up to at most 1 GB. Delete some to make room '
            'for this one.',
      ),
      'server-storage-full': (
        status: 507,
        type: 'https://passel.link/problems/server-storage-full',
        title: "Passel can't take files right now",
        detail:
            "Passel's server is short of space. Links and notes still work. "
            'Try the file again later.',
      ),
      'too-many-requests': (
        status: 429,
        type: 'https://tools.ietf.org/html/rfc6585#section-4',
        title: 'Too Many Requests',
        detail:
            'At most 60 sends a minute. Try again after Retry-After seconds.',
      ),
    };

/// Whether [name] is a name the API takes: not a path, and nothing a header or a
/// screen would choke on.
bool isFileName(String name) =>
    name.length <= 255 &&
    name.trim().isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.codeUnits.any(
      (c) =>
          c < 0x20 ||
          (c >= 0x7f && c <= 0x9f) ||
          c == 0x2f /* / */ ||
          c == 0x5c,
    );

/// A short version of the API's sniffing, enough for the app to show an icon.
String sniffMediaType(Uint8List bytes) {
  bool has(List<int> magic, [int at = 0]) {
    if (bytes.length < at + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[at + i] != magic[i]) return false;
    }
    return true;
  }

  if (bytes.isEmpty) return 'application/octet-stream';
  if (has([0x89, ...'PNG\r\n'.codeUnits, 0x1a, 0x0a])) return 'image/png';
  if (has([0xff, 0xd8, 0xff])) return 'image/jpeg';
  if (has('GIF87a'.codeUnits) || has('GIF89a'.codeUnits)) return 'image/gif';
  if (has('%PDF-'.codeUnits)) return 'application/pdf';
  if (has([...'PK'.codeUnits, 3, 4])) return 'application/zip';
  if (has('ftyp'.codeUnits, 4)) return 'video/mp4';
  if (has('ID3'.codeUnits) &&
      bytes.length > 3 &&
      bytes[3] >= 2 &&
      bytes[3] <= 4) {
    return 'audio/mpeg';
  }
  return _isText(bytes) ? 'text/plain' : 'application/octet-stream';
}

bool _isText(Uint8List bytes) {
  const sample = 4096;
  final head = Uint8List.sublistView(bytes, 0, min(bytes.length, sample));
  if (head.contains(0)) return false;

  try {
    final decoder = utf8.decoder.startChunkedConversion(
      ChunkedConversionSink<String>.withCallback((_) {}),
    )..add(head);
    // Left open, the decoder lets a sample cut inside a character pass
    if (bytes.length <= sample) decoder.close();
    return true;
  } on FormatException {
    return false;
  }
}
