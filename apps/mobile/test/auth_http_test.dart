import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/passel_api.dart';
import 'package:passel/auth/auth_api.dart';
import 'package:passel/auth/credentials.dart';

import 'support/fake_auth.dart';

/// Credentials that hand out `Bearer a1`, then `Bearer a2` when renewed, or nothing.
final class SequenceCredentials implements Credentials {
  SequenceCredentials({this.renewTo = 'Bearer a2'});

  final String? renewTo;
  final List<String> renewed = [];

  @override
  Future<String> authorization() async => 'Bearer a1';

  @override
  Future<String?> renew(String rejected) async {
    renewed.add(rejected);
    return renewTo;
  }
}

void main() {
  final base = Uri.parse('https://passel.link');

  group('the auth endpoints', () {
    test(
      'sign-in sends the ID token and nonce, and reads the tokens fixture',
      () async {
        late http.Request seen;
        final api = HttpAuthApi(
          client: MockClient((request) async {
            seen = request;
            return http.Response(fixture('auth/tokens.json'), 200);
          }),
          baseUri: base,
        );

        final tokens = await api.signInWithGoogle(
          idToken: 'EXAMPLE.google-id-token.NOT-REAL',
          nonce: 'example-nonce-0123456789',
        );

        expect(seen.method, 'POST');
        expect(seen.url.toString(), 'https://passel.link/api/auth/google');
        expect(seen.headers['Authorization'], isNull);
        expect(jsonDecode(seen.body), jsonDecode(fixture('auth/google.json')));
        expect(tokens.accessToken, 'EXAMPLE.passel-access-token.NOT-REAL');
        expect(tokens.expiresIn, const Duration(seconds: 900));
        expect(tokens.user.name, 'Test User');
      },
    );

    test('a refresh whose TLS handshake failed is a network failure', () async {
      final api = HttpAuthApi(
        client: MockClient((_) async => throw const HandshakeException()),
        baseUri: base,
      );

      await expectLater(
        api.refresh('EXAMPLE-refresh-token-NOT-REAL'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', isNull)),
      );
    });

    test('refresh sends the refresh token, as the fixture has it', () async {
      late http.Request seen;
      final api = HttpAuthApi(
        client: MockClient((request) async {
          seen = request;
          return http.Response(fixture('auth/tokens.json'), 200);
        }),
        baseUri: base,
      );

      await api.refresh(
        '00000000000000000000000000000000.EXAMPLE-refresh-token-NOT-REAL-000000000000',
      );

      expect(seen.url.path, '/api/auth/refresh');
      expect(jsonDecode(seen.body), jsonDecode(fixture('auth/refresh.json')));
    });

    test('the full problem is recognised by its type', () async {
      final api = HttpAuthApi(
        client: MockClient(
          (_) async => http.Response(fixture('problems/full.json'), 403),
        ),
        baseUri: base,
      );

      await expectLater(
        api.signInWithGoogle(idToken: 't', nonce: 'n'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isFull, 'isFull', isTrue)
              .having(
                (e) => e.message,
                'message',
                startsWith('Passel has room'),
              ),
        ),
      );
    });

    test('a refused refresh is a 401, with or without a body', () async {
      for (final body in [fixture('problems/unauthorized.json'), '']) {
        final api = HttpAuthApi(
          client: MockClient((_) async => http.Response(body, 401)),
          baseUri: base,
        );

        await expectLater(
          api.refresh('r'),
          throwsA(
            isA<ApiException>().having((e) => e.isUnauthorized, '401', isTrue),
          ),
        );
      }
    });

    test('tokens that break the contract are refused', () async {
      final api = HttpAuthApi(
        client: MockClient(
          (_) async => http.Response('{"accessToken":"a"}', 200),
        ),
        baseUri: base,
      );

      await expectLater(api.refresh('r'), throwsA(isA<ApiException>()));
    });

    test('sign-out posts the refresh token and takes the 204', () async {
      late http.Request seen;
      final api = HttpAuthApi(
        client: MockClient((request) async {
          seen = request;
          return http.Response('', 204);
        }),
        baseUri: base,
      );

      await api.signOut('r1');

      expect(seen.url.path, '/api/auth/sign-out');
      expect(jsonDecode(seen.body), {'refreshToken': 'r1'});
    });
  });

  group('the API client after a 401', () {
    test('retries once with the renewed token', () async {
      final sent = <String?>[];
      final credentials = SequenceCredentials();
      final api = HttpPasselApi(
        client: MockClient((request) async {
          sent.add(request.headers['Authorization']);
          return request.headers['Authorization'] == 'Bearer a2'
              ? http.Response('{"items":[],"nextCursor":null}', 200)
              : http.Response('', 401);
        }),
        baseUri: base,
        credentials: credentials,
      );

      await api.listItems();

      expect(sent, ['Bearer a1', 'Bearer a2']);
      expect(credentials.renewed, ['Bearer a1']);
    });

    test('a second 401 is the caller\'s: never a third try', () async {
      var requests = 0;
      final api = HttpPasselApi(
        client: MockClient((_) async {
          requests++;
          return http.Response('', 401);
        }),
        baseUri: base,
        credentials: SequenceCredentials(),
      );

      await expectLater(
        api.listItems(),
        throwsA(
          isA<ApiException>().having((e) => e.isUnauthorized, '401', isTrue),
        ),
      );
      expect(requests, 2);
    });

    test('with nothing to renew, the 401 is the caller\'s at once', () async {
      var requests = 0;
      final api = HttpPasselApi(
        client: MockClient((_) async {
          requests++;
          return http.Response('', 401);
        }),
        baseUri: base,
        credentials: SequenceCredentials(renewTo: null),
      );

      await expectLater(api.listItems(), throwsA(isA<ApiException>()));
      expect(requests, 1);
    });

    test('the event stream opens again with the renewed token', () async {
      final sent = <String?>[];
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      final api = HttpPasselApi(
        client: MockClient.streaming((request, _) async {
          sent.add(request.headers['Authorization']);
          return request.headers['Authorization'] == 'Bearer a2'
              ? http.StreamedResponse(body.stream, 200)
              : http.StreamedResponse(Stream.value(utf8.encode('')), 401);
        }),
        baseUri: base,
        credentials: SequenceCredentials(),
      );

      final stream = await api.openEvents();
      final subscription = stream.listen(null);
      await subscription.cancel();

      expect(sent, ['Bearer a1', 'Bearer a2']);
    });

    test('a refresh that failed on the network is a network failure', () async {
      final api = HttpPasselApi(
        client: MockClient((_) async => http.Response('', 200)),
        baseUri: base,
        credentials: _FailingCredentials(),
      );

      await expectLater(
        api.listItems(),
        throwsA(
          isA<ApiException>().having((e) => e.isTransient, 'transient', isTrue),
        ),
      );
    });
  });
}

final class _FailingCredentials implements Credentials {
  @override
  Future<String> authorization() async =>
      throw const ApiException.network('offline');

  @override
  Future<String?> renew(String rejected) async => null;
}
