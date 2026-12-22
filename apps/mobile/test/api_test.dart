import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/api/passel_api.dart';
import 'package:passel/auth/credentials.dart';

void main() {
  group('items', () {
    test('reads notes and links, whatever the order of their properties', () {
      final note = Item.tryParse({
        'text': 'Pick up milk',
        'createdAt': '2026-12-17T10:15:30.123Z',
        'id': 'x7Kp2mQ9vR4tL8wN3bZ6cHf',
        'kind': 'note',
        'later': true,
      });
      final link = Item.tryParse({
        'kind': 'link',
        'id': 'Gm3x',
        'createdAt': '2026-12-17T10:14:02.481Z',
        'url': 'https://example.com/article?id=42',
        'title': null,
      });

      expect(
        note,
        isA<NoteItem>().having((n) => n.text, 'text', 'Pick up milk'),
      );
      expect(note!.createdAt, DateTime.utc(2026, 12, 17, 10, 15, 30, 123));
      expect(link, isA<LinkItem>().having((l) => l.title, 'title', isNull));
    });

    test('skips unknown kinds and values that break the contract', () {
      expect(
        Item.tryParse({
          'kind': 'file',
          'id': 'a',
          'createdAt': '2026-12-17T10:15:30.123Z',
        }),
        isNull,
      );
      expect(
        Item.tryParse({
          'kind': 'note',
          'id': 'a',
          'createdAt': '2026-12-17T10:15:30.123Z',
        }),
        isNull,
      );
      expect(
        Item.tryParse({
          'kind': 'note',
          'id': 'a',
          'createdAt': 'yesterday',
          'text': 'x',
        }),
        isNull,
      );
      expect(Item.tryParse('note'), isNull);
    });

    test('a page skips unknown kinds and keeps the order', () {
      final page = ItemPage.fromJson({
        'items': [
          {
            'kind': 'note',
            'id': 'b',
            'createdAt': '2026-12-17T10:15:30.123Z',
            'text': 'B',
          },
          {'kind': 'file', 'id': 'f', 'createdAt': '2026-12-17T10:15:30.123Z'},
          {
            'kind': 'note',
            'id': 'a',
            'createdAt': '2026-12-17T10:15:30.123Z',
            'text': 'A',
          },
        ],
        'nextCursor': null,
      });

      expect(page.items.map((i) => i.id), ['b', 'a']);
      expect(page.nextCursor, isNull);
    });
  });

  group('errors', () {
    test('show detail, then a validation message, then the title', () {
      expect(
        ApiException.fromResponse(
          400,
          '{"title":"Bad","detail":"The detail"}',
        ).message,
        'The detail',
      );
      expect(
        ApiException.fromResponse(
          400,
          '{"title":"One or more validation errors occurred.","errors":{"text":["The text must not be empty."]}}',
        ).message,
        'The text must not be empty.',
      );
      expect(
        ApiException.fromResponse(404, '{"title":"Not Found"}').message,
        'Not Found',
      );
    });

    test('a 401 may have an empty body', () {
      final e = ApiException.fromResponse(401, '');

      expect(e.isUnauthorized, isTrue);
      expect(e.isTransient, isFalse);
      expect(e.message, isNotEmpty);
    });

    test('server faults and lost responses are transient', () {
      expect(ApiException.fromResponse(503, '').isTransient, isTrue);
      expect(const ApiException.network('offline').isTransient, isTrue);
      expect(ApiException.fromResponse(400, '').isTransient, isFalse);
    });
  });

  group('over HTTP', () {
    final base = Uri.parse('http://10.0.2.2:5080');

    test('lists items with the Dev scheme and the cursor', () async {
      late http.Request seen;
      final api = HttpPasselApi(
        client: MockClient((request) async {
          seen = request;
          return http.Response('{"items":[],"nextCursor":"n2"}', 200);
        }),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      final page = await api.listItems(cursor: 'n1');

      expect(seen.url.toString(), 'http://10.0.2.2:5080/api/items?cursor=n1');
      expect(seen.headers['Authorization'], 'Dev dev');
      expect(page.nextCursor, 'n2');
    });

    test('sends a note as JSON and reads the stored item', () async {
      late http.Request seen;
      final api = HttpPasselApi(
        client: MockClient((request) async {
          seen = request;
          return http.Response(
            '{"kind":"note","id":"n1","createdAt":"2026-12-17T10:15:30.123Z","text":"café"}',
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      final item = await api.send(const OutgoingNote('café'));

      expect(seen.method, 'POST');
      expect(seen.headers['Content-Type'], startsWith('application/json'));
      expect(jsonDecode(seen.body), {'kind': 'note', 'text': 'café'});
      expect((item as NoteItem).text, 'café');
    });

    test('deletes an item, and a 404 is done too', () async {
      final seen = <http.Request>[];
      var status = 204;
      final api = HttpPasselApi(
        client: MockClient((request) async {
          seen.add(request);
          return http.Response('', status);
        }),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      await api.deleteItem('Vc5hB2nK8sJ4dF7gR3tY9wQe');
      expect(seen.single.method, 'DELETE');
      expect(
        seen.single.url,
        base.resolve('/api/items/Vc5hB2nK8sJ4dF7gR3tY9wQe'),
      );
      expect(seen.single.headers['Authorization'], 'Dev dev');

      status = 404;
      await api.deleteItem('Vc5hB2nK8sJ4dF7gR3tY9wQe');

      status = 503;
      await expectLater(
        api.deleteItem('Vc5hB2nK8sJ4dF7gR3tY9wQe'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 503)),
      );
    });

    test('turns an error response into an ApiException', () async {
      final api = HttpPasselApi(
        client: MockClient((_) async => http.Response('', 401)),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      await expectLater(
        api.listItems(),
        throwsA(
          isA<ApiException>().having(
            (e) => e.isUnauthorized,
            'isUnauthorized',
            isTrue,
          ),
        ),
      );
    });

    test(
      'opens the event stream with Last-Event-ID, and aborts it when cancelled',
      () async {
        late http.BaseRequest seen;
        final body = StreamController<List<int>>();
        final api = HttpPasselApi(
          client: MockClient.streaming((request, _) async {
            seen = request;
            return http.StreamedResponse(body.stream, 200);
          }),
          baseUri: base,
          credentials: const DevCredentials('dev'),
        );

        final stream = await api.openEvents(lastEventId: 'e7');
        final received = <String>[];
        final subscription = stream.listen((b) => received.add(utf8.decode(b)));

        body.add(utf8.encode('event: ping\n'));
        await pumpEventQueue();

        expect(seen.headers['Last-Event-ID'], 'e7');
        expect(seen.headers['Authorization'], 'Dev dev');
        expect(received, ['event: ping\n']);
        expect((seen as http.Abortable).abortTrigger, isNotNull);

        var aborted = false;
        unawaited(
          (seen as http.Abortable).abortTrigger!.then((_) => aborted = true),
        );
        await subscription.cancel();
        await pumpEventQueue();

        expect(aborted, isTrue);
      },
    );

    test(
      'aborts a list or a send that does not answer in time, body included',
      () async {
        var aborted = 0;
        final api = HttpPasselApi(
          client: MockClient.streaming((request, _) async {
            // Headers arrive, then the body stalls until the request is aborted
            final body = StreamController<List<int>>();
            unawaited(
              (request as http.Abortable).abortTrigger!.then((_) {
                aborted++;
                body.addError(http.RequestAbortedException(request.url));
                return body.close();
              }),
            );
            return http.StreamedResponse(body.stream, 200);
          }),
          baseUri: base,
          credentials: const DevCredentials('dev'),
          requestTimeout: const Duration(milliseconds: 20),
        );

        await expectLater(
          api.listItems(),
          throwsA(isA<ApiException>().having((e) => e.status, 'status', null)),
        );
        await expectLater(
          api.send(const OutgoingNote('Hi')),
          throwsA(isA<ApiException>().having((e) => e.status, 'status', null)),
        );
        expect(aborted, 2);
      },
    );

    test('aborts the event stream when it does not answer in time', () async {
      var aborted = false;
      final api = HttpPasselApi(
        client: MockClient.streaming((request, _) async {
          await (request as http.Abortable).abortTrigger;
          aborted = true;
          throw http.RequestAbortedException(request.url);
        }),
        baseUri: base,
        credentials: const DevCredentials('dev'),
        openTimeout: const Duration(milliseconds: 20),
      );

      await expectLater(
        api.openEvents(),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', null)),
      );
      expect(aborted, isTrue);
    });

    test('a refused stream throws with its status', () async {
      final api = HttpPasselApi(
        client: MockClient.streaming(
          (_, _) async =>
              http.StreamedResponse(Stream.value(utf8.encode('')), 401),
        ),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      await expectLater(
        api.openEvents(),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 401)),
      );
    });
  });
}
