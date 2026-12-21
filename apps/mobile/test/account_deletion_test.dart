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

    test(
      'a network failure keeps the session, and the retry may finish it',
      () async {
        await start();

        var result = deletion().delete();
        await settle();
        api.deleteRequests.last.fail(const ApiException.network('offline'));

        expect(await result, contains('could not be reached'));
        expect(state(), isA<AuthSignedIn>());
        expect(store.session, isNotNull);

        // The first one went through after all: the account and its tokens are gone
        result = deletion().delete();
        await settle();
        expect(api.deleteRequests, hasLength(2));
        api.deleteRequests.last.fail(unauthorized);

        expect(await result, isNull);
        expect(state(), isA<AuthAccountDeleted>());
        expect(store.session, isNull);
      },
    );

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

    test('a 401 on the first attempt is not taken for a deletion', () async {
      await start();

      final result = deletion().delete();
      await settle();
      api.deleteRequests.single.fail(unauthorized);

      expect(await result, contains('Signed out'));
      expect(state(), isNot(isA<AuthAccountDeleted>()));
    });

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

    test('the 204 still shows the deleted page after the ended streams signed the app out', () async {
      await start();

      final result = deletion().delete();
      await settle();

      // The account's stream ends, and the feed's refresh is refused before the 204 is read
      final refreshing = container
          .read(authProvider.notifier)
          .authorization()
          .then<Object?>((v) => v, onError: (Object e) => e);
      await settle();
      authApi.refreshes.single.fail(refusedRefresh());
      await refreshing;
      expect(state(), isA<AuthSignedOut>());

      api.deleteRequests.single.succeed(null);

      expect(await result, isNull);
      expect(state(), isA<AuthAccountDeleted>());
      expect(store.session, isNull);
    });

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
}
