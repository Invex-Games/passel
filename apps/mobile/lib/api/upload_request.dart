import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api_exception.dart';
import 'uploads.dart';

/// Sends a request whose body is a file; [postFile] over a real connection, or a test's stand-in.
typedef PostFile = Future<http.Response> Function(
  Uri uri,
  Map<String, String> headers,
  UploadSource source, {
  void Function(int sent)? onProgress,
  Future<void>? abort,
});

/// How long an upload may stand still before it is given up: as long as the API waits for the next
/// byte (docs/api/README.md, "Uploading").
const uploadStallLimit = Duration(minutes: 2);

/// Posts the file in [source] to [uri], a part at a time, and answers with the API's response.
///
/// It writes the request to a socket itself, because `dart:io`'s `HttpClient` can't see a response
/// that arrives while it is still sending: it waits for the whole body to be written first, and
/// when the server closes the connection after refusing, it reports the broken connection and drops
/// the response. The API refuses most uploads that way, from the declared length alone (a full 1
/// GB, a full server, a rate limit), and "the connection broke" would hide why. This one stops
/// sending as soon as a response is there.
///
/// It is HTTP/1.1, one request on a connection of its own. A file whose length is known is sent
/// with a `Content-Length`, and never with a byte more or less; any other is sent chunked, and
/// given up past [maxFileSize].
///
/// [onProgress] hears how many bytes have been handed to the network. [abort] gives the request up.
/// Throws an [ApiException] with no status when no response arrived, a [FileTooLargeException] or a
/// [FileChangedException], or what [source] throws.
Future<http.Response> postFile(
  Uri uri,
  Map<String, String> headers,
  UploadSource source, {
  void Function(int sent)? onProgress,
  Future<void>? abort,
  Duration connectTimeout = const Duration(seconds: 30),
  Duration stallLimit = uploadStallLimit,
}) async {
  final answer = Completer<http.Response>();
  // Nothing waits on it until the file is open
  unawaited(answer.future.then((_) {}, onError: (Object _) {}));
  var ended = false;

  void fail(Object error, [StackTrace? stack]) {
    if (!answer.isCompleted) answer.completeError(error, stack);
  }

  unawaited(
    abort?.then((_) => fail(const ApiException.network('Given up'))) ??
        Future<void>.value(),
  );

  // Until there is a connection, only [abort] ends the request: what was being waited for is then
  // left behind, and [late] tidies it up when it comes after all
  Future<T> unlessGivenUp<T>(Future<T> work, void Function(T late) late) async {
    unawaited(
      work.then((result) {
        if (answer.isCompleted) late(result);
      }, onError: (Object _) {}),
    );
    final result = await Future.any([
      work,
      answer.future.then<T>((_) => throw StateError('Answered already')),
    ]);
    if (answer.isCompleted) await answer.future;
    return result;
  }

  final reader = await unlessGivenUp(source.open(), (late) => late.close());
  Socket? socket;
  Timer? stall;

  void moved() {
    stall?.cancel();
    if (ended) return;
    stall = Timer(
      stallLimit,
      () => fail(const ApiException.network('The upload stopped moving')),
    );
  }

  try {
    final length = reader.length;
    if (length != null && length > maxFileSize) {
      throw const FileTooLargeException();
    }

    // Read before connecting: an app that keeps its files elsewhere may take a while to fetch one,
    // which would count as a stalled upload
    final first = await unlessGivenUp(reader.read(), (_) {});

    final connected = await unlessGivenUp(
      _connect(uri, connectTimeout),
      (late) => late.destroy(),
    );
    socket = connected;

    final response = _ResponseReader();
    connected.listen(
      (data) {
        try {
          final whole = response.add(data);
          if (whole != null && !answer.isCompleted) answer.complete(whole);
        } on FormatException {
          fail(const ApiException.network('Passel sent something unreadable'));
        }
      },
      onError: (Object _) => fail(_broke),
      onDone: () => fail(_broke),
    );
    // The writing below hears about a broken connection too
    unawaited(connected.done.then((_) {}, onError: (Object _) {}));

    moved();
    unawaited(
      _write(
        connected,
        uri,
        headers,
        reader,
        first,
        stopped: () => ended || answer.isCompleted,
        onProgress: (sent) {
          moved();
          onProgress?.call(sent);
        },
      ).then(
        (_) {},
        onError: (Object e, StackTrace s) {
          if (e is! SocketException && e is! TlsException) return fail(e, s);
          // A refusal may have arrived just before the server closed the connection: whatever is
          // left to read is read first
          Timer(const Duration(seconds: 1), () => fail(_broke));
        },
      ),
    );

    return await answer.future;
  } finally {
    ended = true;
    stall?.cancel();
    socket?.destroy();
    await reader.close();
  }
}

const _broke = ApiException.network('The connection to Passel broke');

Future<Socket> _connect(Uri uri, Duration timeout) async {
  try {
    final socket = uri.isScheme('https')
        ? await SecureSocket.connect(uri.host, uri.port, timeout: timeout)
        : await Socket.connect(uri.host, uri.port, timeout: timeout);
    // The file goes in large parts, so there is nothing to gain from holding small ones back
    socket.setOption(SocketOption.tcpNoDelay, true);
    return socket;
  } on IOException {
    // Its own text may name the address, and nothing is gained by showing it
    throw const ApiException.network('Passel could not be reached');
  }
}

/// Writes the request, waiting for the network to take each part before reading the next.
Future<void> _write(
  Socket socket,
  Uri uri,
  Map<String, String> headers,
  FileReader reader,
  Uint8List? first, {
  required bool Function() stopped,
  required void Function(int sent) onProgress,
}) async {
  final length = reader.length;
  final chunked = length == null;

  socket.add(
    ascii.encode(
      [
        'POST ${uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path} HTTP/1.1',
        'Host: ${uri.authority}',
        for (final MapEntry(:key, :value) in headers.entries) '$key: $value',
        'Content-Type: application/octet-stream',
        if (chunked)
          'Transfer-Encoding: chunked'
        else
          'Content-Length: $length',
        'Connection: close',
        '\r\n',
      ].join('\r\n'),
    ),
  );

  var sent = 0;
  for (var part = first; part != null; part = await reader.read()) {
    if (stopped()) return;
    if (part.isEmpty) continue;

    sent += part.length;
    if (length != null && sent > length) throw const FileChangedException();
    if (sent > maxFileSize) throw const FileTooLargeException();

    if (chunked) {
      socket.add(ascii.encode('${part.length.toRadixString(16)}\r\n'));
    }
    socket.add(part);
    if (chunked) socket.add(const [13, 10]);

    await socket.flush();
    if (stopped()) return;
    onProgress(sent);
  }

  if (stopped()) return;
  if (length != null && sent < length) throw const FileChangedException();
  if (chunked) socket.add(ascii.encode('0\r\n\r\n'));
  await socket.flush();
}

/// Reads one HTTP/1.1 response from the parts it arrives in. The API's answers to an upload are
/// small, so it holds all of it and looks again at each part.
final class _ResponseReader {
  static const _most = 256 * 1024;

  final _received = BytesBuilder();

  /// The response, once [data] ends it, or null while there is more to come. Throws a
  /// [FormatException] when it isn't one.
  http.Response? add(List<int> data) {
    _received.add(data);
    if (_received.length > _most) throw const FormatException('Too long');

    var bytes = _received.toBytes();

    while (true) {
      final end = _find(bytes, const [13, 10, 13, 10], 0);
      if (end < 0) return null;

      final lines = latin1.decode(bytes.sublist(0, end)).split('\r\n');
      final status = _status(lines.first);
      final rest = bytes.sublist(end + 4);

      // "100 Continue" and its kind come before the answer itself
      if (status < 200) {
        bytes = rest;
        continue;
      }

      final headers = <String, String>{};
      for (final line in lines.skip(1)) {
        final colon = line.indexOf(':');
        if (colon <= 0) throw const FormatException('Not a header');
        final name = line.substring(0, colon).trim().toLowerCase();
        final value = line.substring(colon + 1).trim();
        headers.update(name, (v) => '$v, $value', ifAbsent: () => value);
      }

      final body = _body(headers, rest, empty: status == 204 || status == 304);
      return body == null
          ? null
          : http.Response.bytes(body, status, headers: headers);
    }
  }

  static int _status(String line) {
    final match = RegExp(r'^HTTP/1\.[01] (\d{3})(?: |$)').firstMatch(line);
    if (match == null) throw const FormatException('Not a response');
    return int.parse(match.group(1)!);
  }

  /// The whole body, or null while some of it is missing.
  static List<int>? _body(
    Map<String, String> headers,
    Uint8List bytes, {
    required bool empty,
  }) {
    if (empty) return const [];

    if (headers['transfer-encoding']?.toLowerCase().contains('chunked') ??
        false) {
      return _unchunked(bytes);
    }

    // The API always gives a length or chunks. With neither, the status and headers are the answer
    final length = int.tryParse(headers['content-length'] ?? '0');
    if (length == null || length < 0) {
      throw const FormatException('Not a length');
    }
    return bytes.length < length ? null : bytes.sublist(0, length);
  }

  static List<int>? _unchunked(Uint8List bytes) {
    final body = BytesBuilder();
    var at = 0;

    while (true) {
      final end = _find(bytes, const [13, 10], at);
      if (end < 0) return null;

      final size = int.tryParse(
        latin1.decode(bytes.sublist(at, end)).split(';').first.trim(),
        radix: 16,
      );
      if (size == null || size < 0) throw const FormatException('Not a chunk');
      if (size == 0) return body.takeBytes();

      final start = end + 2;
      if (bytes.length < start + size + 2) return null;
      body.add(bytes.sublist(start, start + size));
      at = start + size + 2;
    }
  }

  static int _find(Uint8List bytes, List<int> pattern, int from) {
    outer:
    for (var i = from; i <= bytes.length - pattern.length; i++) {
      for (var j = 0; j < pattern.length; j++) {
        if (bytes[i + j] != pattern[j]) continue outer;
      }
      return i;
    }
    return -1;
  }
}
