import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/auth/auth_state.dart';
import 'package:passel/auth/token_store.dart';
import 'package:passel/feed/feed_state.dart';
import 'package:passel/providers.dart';

import 'support/fake_auth.dart';
import 'support/fake_passel_api.dart' show FixedRandom;

/// The feed, the sign-in and the API client together, over one fake HTTP server: the event stream
/// that the server closes when its access token expires opens again with a fresh one, as
/// docs/api/README.md ("Live events" and "Google sign-in") says.
void main() {
  late _Server server;
  late RecordingTokenStore store;
  late FakeClock clock;
  late ProviderContainer container;
  late FakeAsync async;

  FeedState feed() => container.read(feedProvider);

  /// Runs [body] in fake time, signed in from a stored session, with the feed's stream open and its
  /// first page loaded.
  void run(void Function() body) {
    fakeAsync((a) {
      async = a;
      server = _Server();
      store = RecordingTokenStore(
        const StoredSession(refreshToken: 'refresh-0', user: user),
      );
      clock = FakeClock();
      final client = MockClient.streaming(server.handle);

      container = ProviderContainer(
        overrides: [
          signInModeProvider.overrideWithValue(SignInMode.google),
          httpClientProvider.overrideWithValue(client),
          tokenStoreProvider.overrideWithValue(store),
          googleIdTokensProvider.overrideWithValue(FakeGoogle()),
          monotonicClockProvider.overrideWithValue(clock.call),
          secureRandomProvider.overrideWithValue(Random(1)),
          randomProvider.overrideWithValue(FixedRandom()),
        ],
      );
      container.listen(feedProvider, (_, _) {});
      async.elapse(const Duration(milliseconds: 1));

      // The first request refreshes, since a stored session has no access token
      expect(server.refreshTokens, ['refresh-0']);
      expect(server.streams, hasLength(1));
      expect(server.streams.single.authorization, 'Bearer access-1');
      expect(feed().stream, StreamStatus.live);

      server.streams.single
        ..send('retry: 5000\n\n')
        ..send('id: 7\nevent: resync\ndata: {}\n\n');
      async.elapse(const Duration(milliseconds: 1));
      expect(feed().firstPageLoaded, isTrue);

      body();

      container.dispose();
      async.elapse(const Duration(milliseconds: 1));
    });
  }

  test('the server closing the stream as its token expires is a normal close, '
      'and the next attempt refreshes first', () {
    run(() {
      // The access token's 15 minutes run out, and the server ends the stream
      clock.now = const Duration(minutes: 15);
      server.streams.single.close();
      async.elapse(const Duration(milliseconds: 1));

      expect(feed().stream, StreamStatus.reconnecting);
      async.elapse(const Duration(milliseconds: 4900));
      expect(server.streams, hasLength(1), reason: 'waits for retry:');

      async.elapse(const Duration(milliseconds: 100));

      expect(server.refreshTokens, ['refresh-0', 'refresh-1']);
      expect(server.streams, hasLength(2));
      expect(server.streams.last.authorization, 'Bearer access-2');
      expect(server.streams.last.lastEventId, '7');
      expect(server.unauthorized, 0, reason: 'the old token is never sent');
      expect(store.session?.refreshToken, 'refresh-2');
      expect(feed().stream, StreamStatus.live);
      expect(container.read(authProvider), isA<AuthSignedIn>());
    });
  });

  test('a stream refused with 401 when the server thinks the token expired '
      'sooner opens again once the token is refreshed', () {
    run(() {
      // The server's clock runs ahead: it closes the stream, and refuses the token, while the app
      // still thinks it has over a minute left
      clock.now = const Duration(minutes: 13);
      server.expired.add('Bearer access-1');
      server.streams.single.close();
      async.elapse(const Duration(milliseconds: 1));

      async.elapse(const Duration(seconds: 5));

      expect(server.unauthorized, 1);
      expect(server.refreshTokens, ['refresh-0', 'refresh-1']);
      expect(server.streams, hasLength(2));
      expect(server.streams.last.authorization, 'Bearer access-2');
      expect(server.streams.last.lastEventId, '7');
      expect(feed().stream, StreamStatus.live);
      expect(container.read(authProvider), isA<AuthSignedIn>());
    });
  });

  test('a refresh refused with 429 keeps the session, and the stream opens '
      'again after Retry-After with the same refresh token', () {
    run(() {
      server.refreshLimits.add(30);
      clock.now = const Duration(minutes: 15);
      server.streams.single.close();
      async.elapse(const Duration(milliseconds: 1));

      // The reconnect after retry: asks for a fresh token, and the refresh is refused
      async.elapse(const Duration(seconds: 5));
      expect(server.refreshTokens, ['refresh-0', 'refresh-1']);
      expect(server.streams, hasLength(1));
      expect(feed().stream, StreamStatus.reconnecting);
      expect(container.read(authProvider), isA<AuthSignedIn>());
      expect(store.session?.refreshToken, 'refresh-1');

      // Nothing more is sent for 30 seconds, rather than the backoff's 10. The app's two clocks,
      // the timers' and the tokens', move together
      clock.now += const Duration(seconds: 30);
      async.elapse(const Duration(milliseconds: 29900));
      expect(server.refreshTokens, hasLength(2));
      expect(server.streams, hasLength(1));

      async.elapse(const Duration(milliseconds: 200));

      expect(server.refreshTokens, ['refresh-0', 'refresh-1', 'refresh-1']);
      expect(server.streams, hasLength(2));
      expect(server.streams.last.authorization, 'Bearer access-2');
      expect(server.streams.last.lastEventId, '7');
      expect(feed().stream, StreamStatus.live);
      expect(container.read(authProvider), isA<AuthSignedIn>());
    });
  });

  test('a stream that keeps closing refreshes once per expired token', () {
    run(() {
      for (var n = 2; n <= 4; n++) {
        clock.now += const Duration(minutes: 15);
        server.streams.last.close();
        async.elapse(const Duration(milliseconds: 1));
        async.elapse(const Duration(seconds: 5));

        expect(server.streams, hasLength(n));
        expect(server.streams.last.authorization, 'Bearer access-$n');
      }

      expect(server.refreshTokens, [
        'refresh-0',
        'refresh-1',
        'refresh-2',
        'refresh-3',
      ]);
      expect(feed().stream, StreamStatus.live);
    });
  });
}

/// One event stream the server has open.
final class _OpenStream {
  _OpenStream(this.authorization, this.lastEventId);

  final String? authorization;
  final String? lastEventId;
  final StreamController<List<int>> body = StreamController<List<int>>();

  void send(String text) => body.add(utf8.encode(text));

  void close() => body.close();
}

/// The API's refresh, list and event endpoints, rotating tokens numbered as [tokens] numbers them.
final class _Server {
  final List<String> refreshTokens = [];
  final List<_OpenStream> streams = [];

  /// Access tokens the server refuses, as expired.
  final Set<String> expired = {};

  /// How many requests were refused with 401.
  int unauthorized = 0;

  /// `Retry-After` seconds for the next refreshes to refuse with 429, in order.
  final List<int> refreshLimits = [];

  int _issued = 0;

  bool _accepts(String? authorization) =>
      authorization != null &&
      authorization == 'Bearer access-$_issued' &&
      !expired.contains(authorization);

  Future<http.StreamedResponse> handle(
    http.BaseRequest request,
    http.ByteStream bodyStream,
  ) async {
    final body = await bodyStream.bytesToString();
    final authorization = request.headers['Authorization'];

    switch (request.url.path) {
      case '/api/auth/refresh':
        final refreshToken =
            (jsonDecode(body) as Map<String, Object?>)['refreshToken']
                as String;
        refreshTokens.add(refreshToken);
        if (refreshLimits.isNotEmpty) {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(fixture('problems/too-many-requests.json')),
            ),
            429,
            headers: {'retry-after': '${refreshLimits.removeAt(0)}'},
          );
        }
        if (refreshToken != 'refresh-$_issued') return _respond(401, '');
        _issued++;
        return _respond(200, tokensJson(tokens(_issued)));

      case '/api/items':
        if (!_accepts(authorization)) {
          unauthorized++;
          return _respond(401, '');
        }
        return _respond(200, '{"items":[],"nextCursor":null}');

      case '/api/events':
        if (!_accepts(authorization)) {
          unauthorized++;
          return _respond(401, '');
        }
        final stream = _OpenStream(
          authorization,
          request.headers['Last-Event-ID'],
        );
        streams.add(stream);
        return http.StreamedResponse(stream.body.stream, 200);

      default:
        return _respond(404, '');
    }
  }

  static http.StreamedResponse _respond(int status, String body) =>
      http.StreamedResponse(Stream.value(utf8.encode(body)), status);
}
