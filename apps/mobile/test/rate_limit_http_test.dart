import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/api/passel_api.dart';
import 'package:passel/api/retry_after.dart';
import 'package:passel/auth/auth_api.dart';
import 'package:passel/auth/credentials.dart';

import 'support/fake_auth.dart';

/// The API's 429s (docs/api/README.md, "Rate limits") as the HTTP clients read them: the shared
/// fixture's problem, with `Retry-After` in whole seconds.
void main() {
  final base = Uri.parse('https://passel.link');
  final problem = fixture('problems/too-many-requests.json');

  http.Response tooMany(String? retryAfter) => http.Response(
    problem,
    429,
    headers: {
      'content-type': 'application/problem+json',
      'retry-after': ?retryAfter,
    },
  );

  group('ApiException from a 429', () {
    test('keeps Retry-After, and says the wait rather than the header', () {
      final e = ApiException.fromResponse(
        429,
        problem,
        headers: {'retry-after': '17'},
      );

      expect(e.isRateLimited, isTrue);
      expect(e.isUnauthorized, isFalse);
      expect(e.isTransient, isFalse);
      expect(e.retryAfter, const Duration(seconds: 17));
      expect(e.message, 'Too many requests. Try again in 17 seconds.');
      expect(e.message, isNot(contains('Retry-After')));
    });

    test('a missing or unreadable Retry-After is a minute', () {
      expect(
        ApiException.fromResponse(429, problem).retryAfter,
        const Duration(minutes: 1),
      );
      expect(
        ApiException.fromResponse(
          429,
          problem,
          headers: {'retry-after': 'soon'},
        ).retryAfter,
        const Duration(minutes: 1),
      );
    });

    test('the wait is held between a second and ten minutes', () {
      expect(
        ApiException.fromResponse(
          429,
          problem,
          headers: {'retry-after': '0'},
        ).retryAfter,
        minRetryAfter,
      );
      expect(
        ApiException.fromResponse(
          429,
          problem,
          headers: {'retry-after': '999999999'},
        ).retryAfter,
        maxRetryAfter,
      );
      expect(
        ApiException.fromResponse(
          429,
          problem,
          headers: {'retry-after': 'Sat, 19 Dec 2026 11:00:00 GMT'},
          now: () => DateTime.utc(2026, 12, 19, 12),
        ).retryAfter,
        minRetryAfter,
      );
    });

    test('other failures have no wait', () {
      expect(
        ApiException.fromResponse(
          503,
          '',
          headers: {'retry-after': '5'},
        ).retryAfter,
        isNull,
      );
    });

    test('marked unsent, it keeps the wait', () {
      final e = ApiException.fromResponse(
        429,
        problem,
        headers: {'retry-after': '9'},
      ).asUnsent();

      expect(e.unsent, isTrue);
      expect(e.retryAfter, const Duration(seconds: 9));
    });

    test('the wait is said in seconds, then in whole minutes', () {
      expect(describeWait(const Duration(milliseconds: 200)), '1 second');
      expect(describeWait(const Duration(seconds: 1)), '1 second');
      expect(describeWait(const Duration(milliseconds: 1500)), '2 seconds');
      expect(describeWait(const Duration(seconds: 60)), '60 seconds');
      expect(describeWait(const Duration(seconds: 121)), '3 minutes');
    });
  });

  group('the API client', () {
    test('a send refused with 429 throws with the wait, sent once', () async {
      var requests = 0;
      final api = HttpPasselApi(
        client: MockClient((_) async {
          requests++;
          return tooMany('12');
        }),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      await expectLater(
        api.send(const OutgoingNote('hello')),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having((e) => e.unsent, 'unsent', isFalse)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 12),
              ),
        ),
      );
      expect(requests, 1);
    });

    test('a refused event stream throws with the wait', () async {
      final api = HttpPasselApi(
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.value(utf8.encode(problem)),
            429,
            headers: {'retry-after': '30'},
          ),
        ),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      await expectLater(
        api.openEvents(),
        throwsA(
          isA<ApiException>().having(
            (e) => e.retryAfter,
            'retryAfter',
            const Duration(seconds: 30),
          ),
        ),
      );
    });

    test(
      'credentials refused with 429 send nothing, and keep the wait',
      () async {
        var requests = 0;
        final api = HttpPasselApi(
          client: MockClient((_) async {
            requests++;
            return http.Response('', 200);
          }),
          baseUri: base,
          credentials: _RateLimitedCredentials(),
        );

        await expectLater(
          api.send(const OutgoingNote('hello')),
          throwsA(
            isA<ApiException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having((e) => e.unsent, 'unsent', isTrue)
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 8),
                ),
          ),
        );
        expect(requests, 0);
      },
    );
  });

  group('the auth endpoints', () {
    test('a sign-in refused with 429 throws with the wait', () async {
      final api = HttpAuthApi(
        client: MockClient((_) async => tooMany('40')),
        baseUri: base,
      );

      await expectLater(
        api.signInWithGoogle(idToken: 'id', nonce: 'n'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 40),
              ),
        ),
      );
    });

    test('a refresh refused with 429 is not a 401', () async {
      final api = HttpAuthApi(
        client: MockClient((_) async => tooMany('5')),
        baseUri: base,
      );

      await expectLater(
        api.refresh('r1'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isUnauthorized, 'isUnauthorized', isFalse)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 5),
              ),
        ),
      );
    });
  });
}

final class _RateLimitedCredentials implements Credentials {
  @override
  Future<String> authorization() async => throw const ApiException(
    status: 429,
    message: 'Too many requests',
    retryAfter: Duration(seconds: 8),
  );

  @override
  Future<String?> renew(String rejected) async => null;
}
