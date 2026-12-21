import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/account/account_deletion.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/passel_api.dart';
import 'package:passel/auth/auth_state.dart';
import 'package:passel/auth/credentials.dart';
import 'package:passel/auth/token_store.dart';
import 'package:passel/providers.dart';

import 'support/fake_auth.dart';
import 'support/fake_passel_api.dart';

void main() {
  group('DELETE /api/me over HTTP', () {
    final base = Uri.parse('https://passel.link');

    test(
      'sends the fixture body with the caller\'s id, and takes the 204',
      () async {
        late http.Request seen;
        final api = HttpPasselApi(
          client: MockClient((request) async {
            seen = request;
            return http.Response('', 204);
          }),
          baseUri: base,
          credentials: const DevCredentials('dev'),
        );

        await api.deleteAccount(user.id);

        final body = jsonDecode(fixture('account/delete.json')) as Map;
        expect(seen.method, 'DELETE');
        expect(seen.url.toString(), 'https://passel.link/api/me');
        expect(seen.headers['Content-Type'], startsWith('application/json'));
        expect(jsonDecode(seen.body), {...body, 'userId': user.id});
      },
    );

    test('a 400 is an ApiException with its status', () async {
      final api = HttpPasselApi(
        client: MockClient(
          (_) async => http.Response(
            fixture('problems/validation.json'),
            400,
            headers: {'content-type': 'application/problem+json'},
          ),
        ),
        baseUri: base,
        credentials: const DevCredentials('dev'),
      );

      await expectLater(
        api.deleteAccount('someone-else'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 400)),
      );
    });
  });

  group('deleting the account', () {
    late FakePasselApi api;
    late FakeAuthApi authApi;
    late FakeGoogle google;
    late RecordingTokenStore store;
    late ProviderContainer container;

    const stored = StoredSession(refreshToken: 'refresh-0', user: user);

    AuthState state() => container.read(authProvider);
    AccountDeletion deletion() => container.read(accountDeletionProvider);
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    Future<void> start({SignInMode mode = SignInMode.google}) async {
      api = FakePasselApi();
      authApi = FakeAuthApi();
      google = FakeGoogle();
      store = RecordingTokenStore(stored);
      container = ProviderContainer(
        overrides: [
          signInModeProvider.overrideWithValue(mode),
          authApiProvider.overrideWithValue(authApi),
          tokenStoreProvider.overrideWithValue(store),
          googleIdTokensProvider.overrideWithValue(google),
          passelApiProvider.overrideWithValue(api),
          monotonicClockProvider.overrideWithValue(FakeClock().call),
          secureRandomProvider.overrideWithValue(Random(1)),
        ],
      );
      addTearDown(container.dispose);
      container.listen(authProvider, (_, _) {});
      await settle();
    }

    final validation = ApiException.fromResponse(
      400,
      fixture('problems/validation.json'),
    );

    // The feed's next request finds the access token gone, and the API refuses the refresh
    Future<void> refuseRefresh() async {
      final refreshing = container
          .read(authProvider.notifier)
          .authorization()
          .then<Object?>((v) => v, onError: (Object e) => e);
      await settle();
      authApi.refreshes.last.fail(refusedRefresh());
      await refreshing;
    }

    test('a 204 forgets the tokens and shows the deleted page', () async {
      await start();

      final result = deletion().delete();
      await settle();
      expect(api.deleteRequests.single.argument, user.id);
      api.deleteRequests.single.succeed(null);

      expect(await result, isNull);
      expect(state(), isA<AuthAccountDeleted>());
      expect(store.session, isNull);
      expect(google.signOuts, 1);
      expect(
        authApi.signedOut,
        isEmpty,
        reason: 'the API has already ended the tokens',
      );

      container.read(authProvider.notifier).dismissDeleted();
      expect(state(), isA<AuthSignedOut>());
      expect((state() as AuthSignedOut).message, isNull);
    });

    test('a 400 deletes nothing here and keeps the session', () async {
      await start();

      final result = deletion().delete();
      await settle();
      api.deleteRequests.single.fail(validation);

      expect(await result, contains('did not delete anything'));
      expect(state(), isA<AuthSignedIn>());
      expect(store.session, isNotNull);
      expect(google.signOuts, 0);
    });

    test('a network failure keeps the session, and a refused refresh on the retry finishes it', () async {
      await start();

      var result = deletion().delete();
      await settle();
      api.deleteRequests.last.fail(const ApiException.network('offline'));

      expect(await result, contains('could not be reached'));
      expect(state(), isA<AuthSignedIn>());
      expect(store.session, isNotNull);

      // The first one went through after all: the retry's refresh is refused
      result = deletion().delete();
      await settle();
      expect(api.deleteRequests, hasLength(2));
      await refuseRefresh();
      api.deleteRequests.last.fail(unauthorized);

      expect(await result, isNull);
      expect(state(), isA<AuthAccountDeleted>());
      expect(store.session, isNull);
      expect(google.signOuts, 1);
    });

    test('after a lost 204, the feed finding its stream ended shows the deleted page', () async {
      await start();

      final result = deletion().delete();
      await settle();
      api.deleteRequests.single.fail(const ApiException.network('lost'));
      expect(await result, contains('could not be reached'));

      await refuseRefresh();

      expect(state(), isA<AuthAccountDeleted>());
      expect(store.session, isNull);
    });

    test('after a 400, a refused refresh is only a sign-out', () async {
      await start();

      final result = deletion().delete();
      await settle();
      api.deleteRequests.single.fail(validation);
      await result;

      await refuseRefresh();

      expect(state(), isA<AuthSignedOut>());
    });

    test(
      'a 204 after the deleted page was shown and dismissed changes nothing',
      () async {
        await start();

        final result = deletion().delete();
        await settle();
        await refuseRefresh();
        expect(state(), isA<AuthAccountDeleted>());
        expect(google.signOuts, 1);

        container.read(authProvider.notifier).dismissDeleted();
        api.deleteRequests.single.succeed(null);

        expect(await result, isNull);
        expect(state(), isA<AuthSignedOut>());
        expect(google.signOuts, 1);
      },
    );

    for (final status in [404, 413, 415]) {
      test(
        'a $status deleted nothing: a refused refresh after it is only a sign-out',
        () async {
          await start();

          final result = deletion().delete();
          await settle();
          api.deleteRequests.single.fail(
            ApiException(status: status, message: 'Refused'),
          );
          expect(await result, contains('did not finish'));

          await refuseRefresh();

          expect(state(), isA<AuthSignedOut>());
        },
      );
    }

    test('a 404 after a lost response keeps the earlier doubt', () async {
      await start();

      var result = deletion().delete();
      await settle();
      api.deleteRequests.last.fail(const ApiException.network('lost'));
      await result;

      result = deletion().delete();
      await settle();
      api.deleteRequests.last.fail(
        const ApiException(status: 404, message: 'Not found'),
      );
      await result;

      await refuseRefresh();

      expect(state(), isA<AuthAccountDeleted>());
    });

    test('a server fault says so, and the session stays', () async {
      await start();

      final result = deletion().delete();
      await settle();
      api.deleteRequests.single.fail(serverError);

      expect(
        await result,
        'The deletion did not finish: Unavailable. Try again.',
      );
      expect(state(), isA<AuthSignedIn>());
    });

    test(
      'a 401 the refresh got past deletes nothing and keeps the session',
      () async {
        await start();

        final result = deletion().delete();
        await settle();
        api.deleteRequests.single.fail(unauthorized);

        expect(await result, contains('did not accept'));
        expect(state(), isA<AuthSignedIn>());
        expect(store.session, isNotNull);

        // Not taken for a deletion later either
        await refuseRefresh();
        expect(state(), isA<AuthSignedOut>());
      },
    );

    test('a second tap while one runs sends nothing', () async {
      await start();

      final first = deletion().delete();
      final second = deletion().delete();
      await settle();

      expect(await second, isNull);
      expect(api.deleteRequests, hasLength(1));

      api.deleteRequests.single.succeed(null);
      await first;
    });

    test('the ended streams show the deleted page before the 204 arrives, and the 204 keeps it', () async {
      await start();

      final result = deletion().delete();
      await settle();

      await refuseRefresh();
      expect(state(), isA<AuthAccountDeleted>());

      api.deleteRequests.single.succeed(null);

      expect(await result, isNull);
      expect(state(), isA<AuthAccountDeleted>());
      expect(store.session, isNull);
    });

    test(
      'a 204 from an earlier session leaves a later sign-out alone',
      () async {
        await start();

        final result = deletion().delete();
        await settle();

        final auth = container.read(authProvider.notifier);
        await auth.signOut();
        final signingIn = auth.signIn();
        await settle();
        authApi.signIns.single.succeed(tokens(1));
        await signingIn;
        await auth.signOut();
        final signOuts = google.signOuts;

        api.deleteRequests.single.succeed(null);
        await result;

        expect(state(), isA<AuthSignedOut>());
        expect(google.signOuts, signOuts);
      },
    );

    test('a late 204 leaves a later session alone', () async {
      await start();

      final result = deletion().delete();
      await settle();

      await container.read(authProvider.notifier).signOut();
      final signingIn = container.read(authProvider.notifier).signIn();
      await settle();
      authApi.signIns.single.succeed(tokens(1));
      await signingIn;
      final later = state();
      expect(later, isA<AuthSignedIn>());

      api.deleteRequests.single.succeed(null);
      await result;

      expect(state(), same(later));
      expect(store.session?.refreshToken, 'refresh-1');
    });

    test('the development scheme offers no deletion', () async {
      await start(mode: SignInMode.dev);

      expect(deletion().available, isFalse);
      expect(await deletion().delete(), isNull);
      expect(api.deleteRequests, isEmpty);
    });
  });

  group('deleting with the real API client', () {
    late FakeAuthApi authApi;
    late ProviderContainer container;
    late List<http.Request> sent;
    late Future<http.Response> Function(http.Request) answer;

    AuthState state() => container.read(authProvider);
    AccountDeletion deletion() => container.read(accountDeletionProvider);
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    Future<void> start() async {
      authApi = FakeAuthApi();
      sent = [];
      answer = (_) async => http.Response('', 204);
      container = ProviderContainer(
        overrides: [
          signInModeProvider.overrideWithValue(SignInMode.google),
          authApiProvider.overrideWithValue(authApi),
          tokenStoreProvider.overrideWithValue(
            RecordingTokenStore(
              const StoredSession(refreshToken: 'refresh-0', user: user),
            ),
          ),
          googleIdTokensProvider.overrideWithValue(FakeGoogle()),
          monotonicClockProvider.overrideWithValue(FakeClock().call),
          secureRandomProvider.overrideWithValue(Random(1)),
          passelApiProvider.overrideWith(
            (ref) => HttpPasselApi(
              client: MockClient((request) {
                sent.add(request);
                return answer(request);
              }),
              baseUri: Uri.parse('https://passel.link'),
              credentials: ref.watch(authProvider.notifier),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(authProvider, (_, _) {});
      await settle();
    }

    test(
      'a refresh lost before the DELETE was sent leaves no doubt behind',
      () async {
        await start();

        // The restored session has no access token yet, so the deletion refreshes first
        var result = deletion().delete();
        await settle();
        authApi.refreshes.single.fail(const ApiException.network('offline'));

        expect(await result, contains('could not be reached'));
        expect(sent, isEmpty);

        // The account still exists; the session ended some other way
        result = deletion().delete();
        await settle();
        authApi.refreshes.last.fail(refusedRefresh());

        expect(await result, isNull);
        expect(sent, isEmpty);
        expect(state(), isA<AuthSignedOut>());
      },
    );

    test(
      'a DELETE whose response was lost, then a refused refresh, is a deletion',
      () async {
        await start();
        answer = (_) async => throw http.ClientException('connection reset');

        final result = deletion().delete();
        await settle();
        authApi.refreshes.single.succeed(tokens(1));

        expect(await result, contains('could not be reached'));
        expect(sent.single.method, 'DELETE');
        expect(sent.single.headers['Authorization'], 'Bearer access-1');

        // The deleted account's tokens are refused from now on
        answer = (_) async => http.Response('', 401);
        final retry = deletion().delete();
        await settle();
        authApi.refreshes.last.fail(refusedRefresh());

        expect(await retry, isNull);
        expect(state(), isA<AuthAccountDeleted>());
      },
    );

    test(
      'a DELETE answered 401, then a refused refresh, is only a sign-out',
      () async {
        await start();
        answer = (_) async => http.Response('', 401);

        final result = deletion().delete();
        await settle();
        authApi.refreshes.single.succeed(tokens(1));
        await settle();
        await settle();
        authApi.refreshes.last.fail(refusedRefresh());

        expect(await result, isNull);
        expect(sent.single.method, 'DELETE');
        expect(state(), isA<AuthSignedOut>());
      },
    );
  });
}
