import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/api/passel_api.dart';
import 'package:passel/auth/credentials.dart';

import 'support/fake_auth.dart';
import 'support/fake_files.dart';

/// Files as the API's contract has them (docs/api/README.md, "Files"), from the shared fixtures.
void main() {
  final base = Uri.parse('https://passel.link');

  ApiException problem(int status, String name) =>
      ApiException.fromResponse(status, fixture('problems/$name.json'));

  group('a file item', () {
    test('reads the shared fixture', () {
      expect(
        Item.tryParse(jsonDecode(fixture('items/file.json'))),
        FileItem(
          id: 'Vc5hB2nK8sJ4dF7gR3tY9wQe',
          createdAt: DateTime.utc(2026, 12, 22, 8, 5, 44, 17),
          name: 'Café menu.pdf',
          size: 182044,
          mediaType: 'application/pdf',
        ),
      );
    });

    test('may be empty, and needs its name, size and type', () {
      Item? read(Map<String, Object?> changes) => Item.tryParse({
        ...jsonDecode(fixture('items/file.json')) as Map<String, Object?>,
        ...changes,
      });

      expect((read({'size': 0}) as FileItem).size, 0);
      expect(read({'size': -1}), isNull);
      expect(read({'size': '12'}), isNull);
      expect(read({'name': ''}), isNull);
      expect(read({'name': null}), isNull);
      expect(read({'mediaType': null}), isNull);
    });

    test('is never logged with its name', () {
      final item = Item.tryParse(jsonDecode(fixture('items/file.json')));

      expect('$item', isNot(contains('menu')));
      expect(
        '${const OutgoingFile(uploadId: 'u1', name: 'menu.pdf')}',
        isNot(contains('menu')),
      );
      expect('${localFile('menu.pdf')}', isNot(contains('menu')));
    });
  });

  test('sending an upload has the shared fixture\'s body', () {
    expect(
      const OutgoingFile(
        uploadId: 'Tz6mW3xE9pL5kN8uA2vC7jSr',
        name: 'Café menu.pdf',
      ).toJson(),
      jsonDecode(fixture('send/file.json')),
    );
  });

  group('the refusals', () {
    test('are told apart by their type', () {
      final tooLarge = problem(413, 'file-too-large');
      final full = problem(409, 'storage-full');
      final serverFull = problem(507, 'server-storage-full');

      List<bool> kinds(ApiException e) => [
        e.isFileTooLarge,
        e.isStorageFull,
        e.isServerStorageFull,
        e.isUploadGone,
      ];

      expect(kinds(tooLarge), [true, false, false, false]);
      expect(kinds(full), [false, true, false, false]);
      expect(kinds(serverFull), [false, false, true, false]);
      expect(kinds(ApiException.fromResponse(409, '{}')), everyElement(false));
    });

    test('a 400 for the upload is told from any other', () {
      ApiException invalid(String field) => ApiException.fromResponse(
        400,
        jsonEncode({
          'title': 'One or more validation errors occurred.',
          'errors': {
            field: ['No.'],
          },
        }),
      );

      expect(invalid('uploadId').isUploadGone, isTrue);
      expect(invalid('name').isUploadGone, isFalse);
      expect(ApiException.fromResponse(400, '').isUploadGone, isFalse);
    });
  });

  group('uploading', () {
    /// An API whose uploads answer [responses] in turn, and what each was sent.
    (HttpPasselApi, List<(Uri, Map<String, String>)>) uploading(
      List<http.Response> responses, {
      Credentials credentials = const DevCredentials('dev'),
      void Function(void Function(int sent)? onProgress)? during,
    }) {
      final seen = <(Uri, Map<String, String>)>[];
      return (
        HttpPasselApi(
          client: MockClient((_) async => throw StateError('Not this way')),
          baseUri: base,
          credentials: credentials,
          postFile: (uri, headers, source, {onProgress, abort}) async {
            seen.add((uri, headers));
            during?.call(onProgress);
            return responses.removeAt(0);
          },
        ),
        seen,
      );
    }

    final created = http.Response(fixture('uploads/upload.json'), 201);

    test('answers with the upload of the shared fixture', () async {
      final (api, seen) = uploading([created]);

      final upload = await api.upload(FakeSource.of([1]));

      expect(upload.id, 'Tz6mW3xE9pL5kN8uA2vC7jSr');
      expect(upload.size, 182044);
      expect(upload.mediaType, 'application/pdf');
      final (uri, headers) = seen.single;
      expect('$uri', 'https://passel.link/api/uploads');
      expect(headers, {
        'Accept': 'application/json',
        'Authorization': 'Dev dev',
      });
    });

    test(
      'goes again from the start with new credentials after a 401',
      () async {
        final progress = <int>[];
        final (api, seen) = uploading(
          [http.Response('', 401), created],
          credentials: _Renewing(),
          during: (onProgress) => onProgress?.call(1),
        );

        await api.upload(FakeSource.of([1]), onProgress: progress.add);

        expect(seen.map((s) => s.$2['Authorization']), [
          'Bearer 1',
          'Bearer 2',
        ]);
        expect(progress, [0, 1, 0, 1]);
      },
    );

    test('a second 401 is final', () async {
      final (api, seen) = uploading([
        http.Response('', 401),
        http.Response('', 401),
      ], credentials: _Renewing());

      await expectLater(
        api.upload(FakeSource.of([1])),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 401)),
      );
      expect(seen, hasLength(2));
    });

    test('a refusal is thrown as its problem', () async {
      final (api, _) = uploading([
        http.Response(fixture('problems/storage-full.json'), 409),
      ]);

      await expectLater(
        api.upload(FakeSource.of([1])),
        throwsA(
          isA<ApiException>().having((e) => e.isStorageFull, 'full', isTrue),
        ),
      );
    });
  });

  group('downloading', () {
    HttpPasselApi downloading(
      Future<http.StreamedResponse> Function(http.BaseRequest request) answer, {
      Duration stallLimit = const Duration(minutes: 1),
    }) => HttpPasselApi(
      client: MockClient.streaming((request, _) => answer(request)),
      baseUri: base,
      credentials: const DevCredentials('dev'),
      downloadStallLimit: stallLimit,
    );

    test('streams the bytes, and stops when it is cancelled', () async {
      late http.BaseRequest seen;
      final body = StreamController<List<int>>();
      final api = downloading((request) async {
        seen = request;
        return http.StreamedResponse(body.stream, 200);
      });

      final received = <int>[];
      final subscription = (await api.download('f1')).listen(received.addAll);
      body.add([1, 2, 3]);
      await pumpEventQueue();

      expect('${seen.url}', 'https://passel.link/api/items/f1/file');
      expect(seen.headers['Authorization'], 'Dev dev');
      expect(received, [1, 2, 3]);

      var aborted = false;
      unawaited(
        (seen as http.Abortable).abortTrigger!.then((_) => aborted = true),
      );
      await subscription.cancel();
      await pumpEventQueue();
      expect(aborted, isTrue);
    });

    test('a failed TLS handshake is an ApiException too', () async {
      final api = downloading((_) async => throw const HandshakeException());

      await expectLater(
        api.download('f1'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', isNull)),
      );
      // As on every other request, a refresh of the sign-in before an upload included
      await expectLater(
        api.send(const OutgoingFile(uploadId: 'u1', name: 'a')),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', isNull)),
      );
    });

    test('a file that is gone is a 404', () async {
      final api = downloading(
        (_) async => http.StreamedResponse(const Stream.empty(), 404),
      );

      await expectLater(
        api.download('f1'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 404)),
      );
    });

    test('one that stands still ends with an error', () async {
      final body = StreamController<List<int>>();
      final api = downloading(
        (_) async => http.StreamedResponse(body.stream, 200),
        stallLimit: const Duration(milliseconds: 20),
      );

      body.add([1]);
      await expectLater(
        await api.download('f1'),
        emitsInOrder([
          [1],
          emitsError(
            isA<ApiException>().having((e) => e.status, 'status', isNull),
          ),
          emitsDone,
        ]),
      );
    });

    test('a connection that breaks is an ApiException too', () async {
      final api = downloading(
        (request) async => http.StreamedResponse(
          Stream.error(http.ClientException('Connection closed', request.url)),
          200,
        ),
      );

      await expectLater(
        await api.download('f1'),
        emitsError(
          isA<ApiException>().having((e) => e.status, 'status', isNull),
        ),
      );
    });
  });
}

/// Credentials with one renewal in them.
final class _Renewing implements Credentials {
  @override
  Future<String> authorization() async => 'Bearer 1';

  @override
  Future<String?> renew(String rejected) async =>
      rejected == 'Bearer 1' ? 'Bearer 2' : null;
}
