import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException;
import 'dart:typed_data';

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

  HttpPasselApi downloading(
    Future<http.StreamedResponse> Function(http.BaseRequest request) answer, {
    Duration stallLimit = const Duration(minutes: 1),
    Credentials credentials = const DevCredentials('dev'),
  }) => HttpPasselApi(
    client: MockClient.streaming((request, _) => answer(request)),
    baseUri: base,
    credentials: credentials,
    downloadStallLimit: stallLimit,
  );

  group('a thumbnail', () {
    http.StreamedResponse answer(
      int status, {
      List<List<int>> body = const [],
      Map<String, String> headers = const {},
    }) => http.StreamedResponse(
      Stream.fromIterable(body),
      status,
      headers: headers,
    );

    Matcher failsWith(int? status) =>
        throwsA(isA<ApiException>().having((e) => e.status, 'status', status));

    test('is the whole body, asked for with the access token', () async {
      late http.BaseRequest seen;
      final api = downloading((request) async {
        seen = request;
        return answer(
          200,
          body: [
            [1, 2],
            [3],
          ],
        );
      });

      expect(await api.thumbnail('f/1'), Uint8List.fromList([1, 2, 3]));
      expect(seen.method, 'GET');
      expect('${seen.url}', 'https://passel.link/api/items/f%2F1/thumbnail');
      expect(seen.headers['Authorization'], 'Dev dev');
      expect(seen.headers['Accept'], 'image/webp');
    });

    test('there is none of is a 404', () async {
      final api = downloading((_) async => answer(404));

      await expectLater(api.thumbnail('f1'), failsWith(404));
    });

    test('to ask for again later says when', () async {
      final api = downloading(
        (_) async => answer(429, headers: {'retry-after': '7'}),
      );

      await expectLater(
        api.thumbnail('f1'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.retryAfter,
            'retryAfter',
            const Duration(seconds: 7),
          ),
        ),
      );
    });

    test('is asked for once more with renewed credentials', () async {
      final seen = <String?>[];
      final api = downloading((request) async {
        seen.add(request.headers['Authorization']);
        return seen.length == 1
            ? answer(401)
            : answer(
                200,
                body: [
                  [1],
                ],
              );
      }, credentials: _Renewing());

      expect(await api.thumbnail('f1'), [1]);
      expect(seen, ['Bearer 1', 'Bearer 2']);
    });

    test('can be given up before the API answers', () async {
      late http.BaseRequest seen;
      final api = downloading((request) async {
        seen = request;
        await (request as http.Abortable).abortTrigger;
        throw http.RequestAbortedException(request.url);
      });

      final abort = Completer<void>();
      final given = expectLater(
        api.thumbnail('f1', abort: abort.future),
        failsWith(null),
      );
      await pumpEventQueue();
      expect(seen, isA<http.Abortable>());
      abort.complete();
      await given;
    });

    test('given up is not sent, renewed for or sent again', () async {
      // Given up while the credentials are on their way, while the 401 is, and while renewing
      for (final (step, expected) in [
        ('authorization', ['authorization']),
        ('send', ['authorization', 'send']),
        ('renew', ['authorization', 'send', 'renew']),
      ]) {
        final steps = <String>[];
        final abort = Completer<void>();
        void at(String now) {
          steps.add(now);
          if (now == step) abort.complete();
        }

        final api = downloading((_) async {
          at('send');
          return answer(401);
        }, credentials: _Renewing(at));

        await expectLater(
          api.thumbnail('f1', abort: abort.future),
          failsWith(null),
          reason: step,
        );
        expect(steps, expected, reason: step);
      }
    });

    test('that breaks off or stops arriving is a failure', () async {
      final broken = downloading(
        (_) async => http.StreamedResponse(
          Stream.multi((body) {
            body
              ..add([1])
              ..addError(http.ClientException('gone'));
          }),
          200,
        ),
      );
      await expectLater(broken.thumbnail('f1'), failsWith(null));

      final stuck = StreamController<List<int>>();
      addTearDown(stuck.close);
      final stalled = downloading(
        (_) async => http.StreamedResponse(stuck.stream, 200),
        stallLimit: const Duration(milliseconds: 10),
      );
      await expectLater(stalled.thumbnail('f1'), failsWith(null));
      expect(stuck.hasListener, isFalse);
    });

    test('that never ends is given up', () async {
      var isCancelled = false;
      final endless = StreamController<List<int>>(
        onCancel: () => isCancelled = true,
      );
      final api = downloading(
        (_) async => http.StreamedResponse(endless.stream, 200),
      );

      final given = expectLater(api.thumbnail('f1'), failsWith(null));
      endless
        ..add(Uint8List(HttpPasselApi.maxThumbnailSize))
        ..add([1]);
      await given;
      expect(isCancelled, isTrue);
    });
  });

  group('downloading', () {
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
  _Renewing([this._onCall]);

  /// Hears the name of each method as it is called.
  final void Function(String method)? _onCall;

  @override
  Future<String> authorization() async {
    _onCall?.call('authorization');
    return 'Bearer 1';
  }

  @override
  Future<String?> renew(String rejected) async {
    _onCall?.call('renew');
    return rejected == 'Bearer 1' ? 'Bearer 2' : null;
  }
}
