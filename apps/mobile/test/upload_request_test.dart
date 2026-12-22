import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/upload_request.dart';
import 'package:passel/api/uploads.dart';

import 'support/fake_files.dart';

/// The upload as it goes over a real connection, to servers on this machine: `dart:io`'s own, which
/// checks that what is sent is HTTP, and bare sockets, which answer when and how they like.
void main() {
  final created = utf8.encode('{"id":"u1","size":5,"mediaType":"text/plain"}');

  /// A server that reads each request whole and answers 201.
  Future<(Uri, List<(HttpRequest, List<int>)>)> httpServer() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <(HttpRequest, List<int>)>[];
    server.listen((request) async {
      final body = BytesBuilder(copy: false);
      try {
        await request.forEach(body.add);
      } on HttpException {
        // Given up on the way: there is nothing to answer
        return;
      }
      seen.add((request, body.takeBytes()));
      request.response
        ..statusCode = 201
        ..add(created);
      await request.response.close();
    });
    return (Uri.parse('http://127.0.0.1:${server.port}/api/uploads'), seen);
  }

  /// A server that hands each connection to [talk].
  Future<Uri> socketServer(void Function(Socket socket) talk) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final open = <Socket>[];
    addTearDown(() async {
      for (final socket in open) {
        socket.destroy();
      }
      await server.close();
    });
    server.listen((socket) {
      open.add(socket);
      socket.done.ignore();
      talk(socket);
    });
    return Uri.parse('http://127.0.0.1:${server.port}/api/uploads');
  }

  Matcher network([String? message]) => isA<ApiException>()
      .having((e) => e.status, 'status', isNull)
      .having((e) => e.message, 'message', message ?? anything);

  /// A file of [count] parts of 64 KB.
  FakeSource large(int count, {bool known = true}) => FakeSource(
    Iterable.generate(count, (_) => List.filled(64 * 1024, 7)),
    length: known ? count * 64 * 1024 : null,
  );

  group('what is sent', () {
    test('a file of a known length goes with a Content-Length', () async {
      final (uri, seen) = await httpServer();
      final source = FakeSource([
        [1, 2],
        [3, 4, 5],
      ], length: 5);
      final sent = <int>[];

      final response = await postFile(
        uri,
        {'Accept': 'application/json', 'Authorization': 'Bearer access-1'},
        source,
        onProgress: sent.add,
      );

      expect(response.statusCode, 201);
      expect(response.bodyBytes, created);

      final (request, body) = seen.single;
      expect(request.method, 'POST');
      expect(request.uri.path, '/api/uploads');
      expect(request.contentLength, 5);
      expect(request.headers.value('host'), '127.0.0.1:${uri.port}');
      expect(request.headers.value('authorization'), 'Bearer access-1');
      expect(request.headers.value('content-type'), 'application/octet-stream');
      expect(body, [1, 2, 3, 4, 5]);
      expect(sent, [2, 5]);
      expect(source.closed, 1);
    });

    test('a file of an unknown length goes in chunks', () async {
      final (uri, seen) = await httpServer();

      await postFile(
        uri,
        const {},
        FakeSource([
          List.filled(300, 1),
          const [],
          [2, 3],
        ]),
      );

      final (request, body) = seen.single;
      expect(request.contentLength, -1);
      expect(request.headers.value('transfer-encoding'), 'chunked');
      expect(body, [...List.filled(300, 1), 2, 3]);
    });

    test('an empty file goes either way', () async {
      final (uri, seen) = await httpServer();

      await postFile(uri, const {}, FakeSource(const [], length: 0));
      await postFile(uri, const {}, FakeSource(const []));

      expect(seen.map((s) => s.$2), [isEmpty, isEmpty]);
      expect(seen.first.$1.contentLength, 0);
    });

    test('a few MB arrive as they are, in either way', () async {
      final (uri, seen) = await httpServer();

      await postFile(uri, const {}, large(80));
      await postFile(uri, const {}, large(80, known: false));

      expect(seen.map((s) => s.$2.length), [80 * 65536, 80 * 65536]);
    });
  });

  group('a refusal while the file is still going', () {
    test('is read, and the rest of the file is not sent', () async {
      // As the API and its proxy do from the length alone: the answer, and no more reading
      final uri = await socketServer((socket) {
        final reading = StreamIterator(socket);
        reading.moveNext().then((_) async {
          socket.write(
            'HTTP/1.1 507 Insufficient Storage\r\n'
            'Content-Type: application/problem+json\r\n'
            'Content-Length: 15\r\n'
            'Connection: close\r\n'
            '\r\n'
            '{"title":"Full"',
          );
          await socket.close();
        });
      });
      final source = large(1600);

      final response = await postFile(uri, const {}, source);

      expect(response.statusCode, 507);
      expect(response.body, '{"title":"Full"');
      expect(response.headers['content-type'], 'application/problem+json');
      expect(source.read, lessThan(1600 * 65536));
      expect(source.closed, 1);
    });
  });

  group('what is read back', () {
    /// Answers with [parts], one after another, once the request has started.
    Future<http.Response> answered(List<String> parts, {bool close = true}) =>
        socketServer((socket) {
          var answered = false;
          socket.listen((_) async {
            if (answered) return;
            answered = true;
            for (final part in parts) {
              socket.write(part);
              await socket.flush();
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            if (close) await socket.close();
          });
        }).then((uri) => postFile(uri, const {}, FakeSource.of([1])));

    test('a response in many pieces, after a 100 Continue', () async {
      final response = await answered([
        'HTTP/1.1 100 Continue\r\n\r\nHTT',
        'P/1.1 201 Created\r\nContent-Le',
        'ngth: 4\r\n\r',
        '\nab',
        'cd',
      ], close: false);

      expect(response.statusCode, 201);
      expect(response.body, 'abcd');
    });

    test('a chunked response', () async {
      final response = await answered([
        'HTTP/1.1 409 Conflict\r\nTransfer-Encoding: chunked\r\n\r\n',
        '3\r\nabc\r\nA;x=y\r\n01234',
        '56789\r\n0\r\n\r\n',
      ], close: false);

      expect(response.statusCode, 409);
      expect(response.body, 'abc0123456789');
    });

    test('a response with no body', () async {
      final response = await answered([
        'HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n'
            'WWW-Authenticate: Bearer\r\n\r\n',
      ], close: false);

      expect(response.statusCode, 401);
      expect(response.body, isEmpty);
    });

    test('something else than HTTP is a failure without a status', () async {
      await expectLater(answered(['Hello\r\n\r\n']), throwsA(network()));
    });

    test('a response cut short is a broken connection', () async {
      await expectLater(
        answered(['HTTP/1.1 201 Created\r\nContent-Length: 9\r\n\r\nab']),
        throwsA(network('The connection to Passel broke')),
      );
    });

    test('a connection closed with no answer is a broken one', () async {
      await expectLater(
        answered([]),
        throwsA(network('The connection to Passel broke')),
      );
    });
  });

  group('a file that is not what it said', () {
    test('with fewer bytes is given up, not sent as whole', () async {
      final (uri, seen) = await httpServer();
      final source = FakeSource([
        [1, 2],
      ], length: 5);

      await expectLater(
        postFile(uri, const {}, source),
        throwsA(isA<FileChangedException>()),
      );
      expect(seen, isEmpty);
      expect(source.closed, 1);
    });

    test('with more bytes never sends more than it said', () async {
      final received = BytesBuilder();
      final ended = Completer<void>();
      final uri = await socketServer(
        (socket) => socket.listen(
          received.add,
          onError: (Object _) {},
          onDone: ended.complete,
        ),
      );

      await expectLater(
        postFile(
          uri,
          const {},
          FakeSource([
            [1, 2],
            [3, 4, 5, 6],
          ], length: 5),
        ),
        throwsA(isA<FileChangedException>()),
      );
      await ended.future;

      final sent = received.takeBytes();
      expect(latin1.decode(sent), endsWith('\r\n\r\n\u0001\u0002'));
    });
  });

  group('over 100 MB', () {
    test('of a known length, nothing is sent', () async {
      var connections = 0;
      final uri = await socketServer((_) => connections++);
      final source = FakeSource(const [], length: maxFileSize + 1);

      await expectLater(
        postFile(uri, const {}, source),
        throwsA(isA<FileTooLargeException>()),
      );
      expect(connections, 0);
      expect(source.closed, 1);
    });

    test('of an unknown length, it is given up on the way', () async {
      final (uri, seen) = await httpServer();
      final part = List.filled(1024 * 1024, 0);
      final source = FakeSource(Iterable.generate(101, (_) => part));

      await expectLater(
        postFile(uri, const {}, source),
        throwsA(isA<FileTooLargeException>()),
      );
      expect(seen, isEmpty);
    });
  });

  group('giving up', () {
    test('while it is being sent closes the connection and the file', () async {
      final ended = Completer<void>();
      final uri = await socketServer(
        (socket) => socket.listen(
          (_) {},
          onError: (Object _) {},
          onDone: ended.complete,
        ),
      );
      final source = FakeSource([
        [1, 2],
      ], length: 5)..stuck = Completer();
      final abort = Completer<void>();
      final started = Completer<void>();

      final upload = postFile(
        uri,
        const {},
        source,
        onProgress: (_) => started.complete(),
        abort: abort.future,
      );
      await started.future;
      abort.complete();

      await expectLater(upload, throwsA(network('Given up')));
      await ended.future;
      expect(source.closed, 1);
    });

    test('while another app is still opening the file', () async {
      final source = FakeSource.of([1])..opening = Completer();
      final abort = Completer<void>();

      final upload = postFile(
        Uri.parse('http://127.0.0.1:9/api/uploads'),
        const {},
        source,
        abort: abort.future,
      );
      abort.complete();
      await expectLater(upload, throwsA(network('Given up')));

      // It opens after all, and isn't left open
      source.opening!.complete();
      await pumpEventQueue();
      expect(source.closed, 1);
    });
  });

  test('an upload that stands still is given up', () async {
    final uri = await socketServer((socket) => socket.listen((_) {}));
    final source = FakeSource([
      [1, 2],
    ], length: 5)..stuck = Completer();

    await expectLater(
      postFile(
        uri,
        const {},
        source,
        stallLimit: const Duration(milliseconds: 50),
      ),
      throwsA(network('The upload stopped moving')),
    );
    expect(source.closed, 1);
  });

  test('a server that is not there says so, without its address', () async {
    // A port nothing listens on any more
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close();
    final source = FakeSource.of([1]);

    await expectLater(
      postFile(Uri.parse('http://127.0.0.1:$port/x'), const {}, source),
      throwsA(network('Passel could not be reached')),
    );
    expect(source.closed, 1);
  });
}
