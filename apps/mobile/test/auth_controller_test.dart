import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/auth/auth_controller.dart';
import 'package:passel/auth/auth_state.dart';
import 'package:passel/auth/google_id_tokens.dart';
import 'package:passel/auth/token_store.dart';
import 'package:passel/providers.dart';

import 'support/fake_auth.dart';
import 'support/fake_passel_api.dart';

void main() {
  late FakeAuthApi api;
  late FakeGoogle google;
  late RecordingTokenStore store;
  late FakeClock clock;
  late ProviderContainer container;

  AuthState state() => container.read(authProvider);
  AuthController auth() => container.read(authProvider.notifier);

  // Lets the microtasks and awaits in flight run
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  Future<void> start({
    StoredSession? stored,
    SignInMode mode = SignInMode.google,
  }) async {
    api = FakeAuthApi();
    google = FakeGoogle();
    store = RecordingTokenStore(stored);
    clock = FakeClock();
    container = ProviderContainer(
      overrides: [
        signInModeProvider.overrideWithValue(mode),
        authApiProvider.overrideWithValue(api),
        tokenStoreProvider.overrideWithValue(store),
        googleIdTokensProvider.overrideWithValue(google),
        monotonicClockProvider.overrideWithValue(clock.call),
        secureRandomProvider.overrideWithValue(Random(1)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(authProvider, (_, _) {});
    await settle();
  }

  const stored = StoredSession(refreshToken: 'refresh-0', user: user);

  group('starting', () {
    test(
      'with a stored session, is signed in without asking the API',
      () async {
        await start(stored: stored);

        expect(
          state(),
          isA<AuthSignedIn>().having((s) => s.user, 'user', user),
        );
        expect(api.refreshes, isEmpty);
      },
    );

    test('with nothing stored, shows the sign-in page', () async {
      await start();

      expect(state(), isA<AuthSignedOut>());
    });

    test('a store that cannot be read is signed out', () async {
      api = FakeAuthApi();
      store = RecordingTokenStore(stored)..readError = StateError('Keystore');
      container = ProviderContainer(
        overrides: [
          signInModeProvider.overrideWithValue(SignInMode.google),
          authApiProvider.overrideWithValue(api),
          tokenStoreProvider.overrideWithValue(store),
          googleIdTokensProvider.overrideWithValue(FakeGoogle()),
        ],
      );
      addTearDown(container.dispose);
      container.listen(authProvider, (_, _) {});
      await settle();

      expect(state(), isA<AuthSignedOut>());
    });

    test(
      'the development scheme is signed in at once, and never refreshes',
      () async {
        await start(mode: SignInMode.dev);

        expect(state(), isA<AuthSignedIn>());
        expect(await auth().authorization(), 'Dev dev android');
        expect(await auth().renew('Dev dev android'), isNull);
        expect(auth().canSignOut, isFalse);
      },
    );

    test('a release build with no client id is not configured', () {
      expect(
        signInModeFor(serverClientId: '', release: true),
        SignInMode.notConfigured,
      );
      expect(signInModeFor(serverClientId: '', release: false), SignInMode.dev);
      expect(
        signInModeFor(serverClientId: 'id', release: true),
        SignInMode.google,
      );
      expect(
        signInModeFor(serverClientId: 'id', release: false),
        SignInMode.google,
      );
    });
  });

  group('signing in', () {
    test(
      'sends Google the nonce it sends Passel, and stores the refresh token',
      () async {
        await start();

        final signingIn = auth().signIn();
        await settle();
        expect(state(), isA<AuthSigningIn>());

        api.signIns.single.succeed(tokens(1));
        await signingIn;

        expect(google.nonces.single, matches(RegExp(r'^[0-9a-f]{32}$')));
        expect(api.nonces.single, google.nonces.single);
        expect(api.signIns.single.argument, 'google-id-token');
        expect(store.session?.refreshToken, 'refresh-1');
        expect(state(), isA<AuthSignedIn>());
        expect(await auth().authorization(), 'Bearer access-1');
        expect(api.refreshes, isEmpty);
      },
    );

    test('every sign-in has a new nonce', () async {
      await start();

      google.answers.addAll([null, null]);
      await auth().signIn();
      await auth().signIn();

      expect(google.nonces, hasLength(2));
      expect(google.nonces.first, isNot(google.nonces.last));
    });

    test('cancelling stays on the sign-in page with nothing to say', () async {
      await start();
      google.answers.add(null);

      await auth().signIn();

      expect(
        state(),
        isA<AuthSignedOut>().having((s) => s.message, 'message', isNull),
      );
      expect(api.signIns, isEmpty);
    });

    test(
      'an unexpected error from Google does not leave it signing in',
      () async {
        await start();
        google.answers.addAll([StateError('no Play services'), null]);

        await auth().signIn();

        expect(
          state(),
          isA<AuthSignedOut>().having(
            (s) => s.message,
            'message',
            'Google sign-in did not finish',
          ),
        );

        await auth().signIn();
        expect(google.nonces, hasLength(2), reason: 'it can be tried again');
      },
    );

    test('a Google failure says why', () async {
      await start();
      google.answers.add(
        const GoogleSignInFailure('Google sign-in could not open'),
      );

      await auth().signIn();

      expect(
        state(),
        isA<AuthSignedOut>().having(
          (s) => s.message,
          'message',
          'Google sign-in could not open',
        ),
      );
    });

    test(
      'past the signup cap, shows "Passel is full" and keeps nothing',
      () async {
        await start();

        final signingIn = auth().signIn();
        await settle();
        api.signIns.single.fail(fullProblem());
        await signingIn;

        expect(
          state(),
          isA<AuthFull>().having(
            (s) => s.detail,
            'detail',
            "Passel has room for no more accounts, so it can't create one for this Google account.",
          ),
        );
        expect(store.written, isEmpty);
        expect(google.signOuts, 1);

        auth().dismissFull();
        expect(state(), isA<AuthSignedOut>());
      },
    );

    test('a sign-in refused with 429 says how long to wait', () async {
      await start();

      final signingIn = auth().signIn();
      await settle();
      api.signIns.single.fail(tooManyRequests(42));
      await signingIn;

      expect(
        state(),
        isA<AuthSignedOut>().having(
          (s) => s.message,
          'message',
          'Too many sign-ins from this network. Try again in 42 seconds.',
        ),
      );
      expect(store.written, isEmpty);

      // The page is ready for another try
      final again = auth().signIn();
      await settle();
      expect(api.signIns, hasLength(2));
      api.signIns.last.succeed(tokens(1));
      await again;
      expect(state(), isA<AuthSignedIn>());
    });

    test('a 403 of another type is not "Passel is full"', () async {
      await start();

      final signingIn = auth().signIn();
      await settle();
      api.signIns.single.fail(
        ApiException.fromResponse(
          403,
          '{"type":"about:blank","title":"Forbidden","status":403}',
        ),
      );
      await signingIn;

      expect(
        state(),
        isA<AuthSignedOut>().having((s) => s.message, 'message', 'Forbidden'),
      );
    });
  });

  group('refreshing', () {
    test('the first request after a restart refreshes, and stores the new token first', () async {
      await start(stored: stored);

      final authorization = auth().authorization();
      await settle();
      expect(api.refreshes.single.argument, 'refresh-0');

      api.refreshes.single.succeed(tokens(1));

      expect(await authorization, 'Bearer access-1');
      expect(store.written, ['refresh-1']);
    });

    test('requests at once share one refresh', () async {
      await start(stored: stored);

      final first = auth().authorization();
      final second = auth().authorization();
      final third = auth().authorization();
      await settle();

      expect(api.refreshes, hasLength(1));
      api.refreshes.single.succeed(tokens(1));

      expect(await Future.wait([first, second, third]), [
        'Bearer access-1',
        'Bearer access-1',
        'Bearer access-1',
      ]);
    });

    test('a 401 for a token another request already replaced does not refresh again', () async {
      await start(stored: stored);

      final first = auth().authorization();
      await settle();
      api.refreshes.single.succeed(tokens(1));
      await first;

      final renewed = auth().renew('Bearer access-1');
      await settle();
      api.refreshes.last.succeed(tokens(2));
      await renewed;

      // Another request sent with access-1 comes back 401 after that refresh
      expect(await auth().renew('Bearer access-1'), 'Bearer access-2');
      expect(api.refreshes, hasLength(2));
    });

    test('a 401 for a token from before a sign-out is not retried as the next session', () async {
      await start();

      var signingIn = auth().signIn();
      await settle();
      api.signIns.last.succeed(tokens(1));
      await signingIn;
      expect(await auth().authorization(), 'Bearer access-1');

      await auth().signOut();
      signingIn = auth().signIn();
      await settle();
      api.signIns.last.succeed(tokens(2));
      await signingIn;

      // The first account's request comes back 401 now
      expect(await auth().renew('Bearer access-1'), isNull);
      expect(api.refreshes, isEmpty);
    });

    test(
      'a 401 for the current token refreshes, with the rotated refresh token',
      () async {
        await start(stored: stored);

        final first = auth().authorization();
        await settle();
        api.refreshes.single.succeed(tokens(1));
        await first;

        final renewed = auth().renew('Bearer access-1');
        await settle();
        expect(api.refreshes.last.argument, 'refresh-1');
        api.refreshes.last.succeed(tokens(2));

        expect(await renewed, 'Bearer access-2');
        expect(store.session?.refreshToken, 'refresh-2');
      },
    );

    test('refreshes a minute before the access token expires', () async {
      await start(stored: stored);

      final first = auth().authorization();
      await settle();
      api.refreshes.single.succeed(tokens(1));
      await first;

      clock.now = const Duration(minutes: 13, seconds: 59);
      expect(await auth().authorization(), 'Bearer access-1');
      expect(api.refreshes, hasLength(1));

      clock.now = const Duration(minutes: 14, seconds: 1);
      final second = auth().authorization();
      await settle();
      expect(api.refreshes, hasLength(2));
      api.refreshes.last.succeed(tokens(2));
      expect(await second, 'Bearer access-2');
    });

    test('a refused refresh (reused, revoked or expired) signs out and forgets the tokens', () async {
      await start(stored: stored);

      final authorization = auth().authorization();
      await settle();
      api.refreshes.single.fail(refusedRefresh());

      await expectLater(
        authorization,
        throwsA(
          isA<ApiException>().having(
            (e) => e.isUnauthorized,
            'isUnauthorized',
            isTrue,
          ),
        ),
      );
      expect(
        state(),
        isA<AuthSignedOut>().having((s) => s.message, 'message', isNotNull),
      );
      expect(store.session, isNull);

      // Nothing left to refresh with
      await expectLater(auth().authorization(), throwsA(isA<ApiException>()));
      expect(api.refreshes, hasLength(1));
    });

    test(
      'a refresh that fails on the network keeps the session for next time',
      () async {
        await start(stored: stored);

        final authorization = auth().authorization();
        await settle();
        api.refreshes.single.fail(const ApiException.network('offline'));

        await expectLater(
          authorization,
          throwsA(
            isA<ApiException>().having(
              (e) => e.isTransient,
              'isTransient',
              isTrue,
            ),
          ),
        );
        expect(state(), isA<AuthSignedIn>());
        expect(store.session?.refreshToken, 'refresh-0');

        final again = auth().authorization();
        await settle();
        expect(api.refreshes.last.argument, 'refresh-0');
        api.refreshes.last.succeed(tokens(1));
        expect(await again, 'Bearer access-1');
      },
    );

    test('a server fault in refresh does not sign out', () async {
      await start(stored: stored);

      final authorization = auth().authorization();
      await settle();
      api.refreshes.single.fail(serverError);

      await expectLater(authorization, throwsA(isA<ApiException>()));
      expect(state(), isA<AuthSignedIn>());
      expect(store.session, isNotNull);
    });

    test(
      'a refresh refused with 429 keeps the session and the refresh token',
      () async {
        await start(stored: stored);

        final authorization = auth().authorization();
        await settle();
        api.refreshes.single.fail(tooManyRequests(20));

        await expectLater(
          authorization,
          throwsA(
            isA<ApiException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 20),
                ),
          ),
        );
        expect(state(), isA<AuthSignedIn>());
        expect(store.session?.refreshToken, 'refresh-0');
      },
    );

    test('after a 429, nothing is sent until Retry-After has passed, '
        'then the same refresh token is sent once for every caller', () async {
      await start(stored: stored);

      final first = auth().authorization();
      await settle();
      api.refreshes.single.fail(tooManyRequests(20));
      await expectLater(first, throwsA(isA<ApiException>()));

      // Five seconds on, callers are refused at once with the wait that is left
      clock.now = const Duration(seconds: 5);
      await expectLater(
        auth().authorization(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 15),
              ),
        ),
      );
      expect(api.refreshes, hasLength(1));

      // Past the wait, callers at once share one refresh, with the token that was kept
      clock.now = const Duration(seconds: 20);
      final second = auth().authorization();
      final third = auth().authorization();
      await settle();

      expect(api.refreshes, hasLength(2));
      expect(api.refreshes.last.argument, 'refresh-0');
      api.refreshes.last.succeed(tokens(1));

      expect(await Future.wait([second, third]), [
        'Bearer access-1',
        'Bearer access-1',
      ]);
      expect(state(), isA<AuthSignedIn>());
    });

    test('a refresh refused with 429 inside the margin keeps using the token '
        'until it expires', () async {
      await start();
      final signingIn = auth().signIn();
      await settle();
      api.signIns.single.succeed(tokens(1));
      await signingIn;

      // 50 seconds left: refreshed early, and refused
      clock.now = const Duration(minutes: 14, seconds: 10);
      final early = auth().authorization();
      await settle();
      api.refreshes.single.fail(tooManyRequests(60));
      expect(await early, 'Bearer access-1');

      // Still held back, the token still works
      clock.now = const Duration(minutes: 14, seconds: 30);
      expect(await auth().authorization(), 'Bearer access-1');
      expect(api.refreshes, hasLength(1));

      // Expired and still held back: refused with the wait that is left
      clock.now = const Duration(minutes: 15);
      api.refreshes.clear();
      await expectLater(
        auth().authorization(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 10),
              ),
        ),
      );
      expect(api.refreshes, isEmpty);
    });

    test('a 401 after a 429 still signs out', () async {
      await start(stored: stored);

      final first = auth().authorization();
      await settle();
      api.refreshes.single.fail(tooManyRequests(1));
      await expectLater(first, throwsA(isA<ApiException>()));

      clock.now = const Duration(seconds: 1);
      final second = auth().authorization();
      await settle();
      api.refreshes.last.fail(refusedRefresh());

      await expectLater(second, throwsA(isA<ApiException>()));
      expect(state(), isA<AuthSignedOut>());
    });

    test('signing out and in again is not held back by a 429', () async {
      await start(stored: stored);

      final first = auth().authorization();
      await settle();
      api.refreshes.single.fail(tooManyRequests(60));
      await expectLater(first, throwsA(isA<ApiException>()));

      await auth().signOut();
      final signingIn = auth().signIn();
      await settle();
      api.signIns.single.succeed(
        tokens(1, expiresIn: const Duration(seconds: 30)),
      );
      await signingIn;

      // The access token is nearly spent, so the next request refreshes at once
      final authorization = auth().authorization();
      await settle();
      expect(api.refreshes, hasLength(2));
      api.refreshes.last.succeed(tokens(2));
      expect(await authorization, 'Bearer access-2');
    });
  });

  group('signing out', () {
    test(
      'forgets the tokens, tells the API and forgets the Google account',
      () async {
        await start(stored: stored);

        final first = auth().authorization();
        await settle();
        api.refreshes.single.succeed(tokens(1));
        await first;

        await auth().signOut();

        expect(
          state(),
          isA<AuthSignedOut>().having((s) => s.message, 'message', isNull),
        );
        expect(store.session, isNull);
        expect(api.signedOut, ['refresh-1']);
        expect(google.signOuts, 1);
        await expectLater(auth().authorization(), throwsA(isA<ApiException>()));
      },
    );

    test('a refresh stored across a sign-out and a new sign-in leaves the new session stored', () async {
      api = FakeAuthApi();
      google = FakeGoogle();
      final gated = GatedTokenStore(stored);
      clock = FakeClock();
      container = ProviderContainer(
        overrides: [
          signInModeProvider.overrideWithValue(SignInMode.google),
          authApiProvider.overrideWithValue(api),
          tokenStoreProvider.overrideWithValue(gated),
          googleIdTokensProvider.overrideWithValue(google),
          monotonicClockProvider.overrideWithValue(clock.call),
          secureRandomProvider.overrideWithValue(Random(1)),
        ],
      );
      addTearDown(container.dispose);
      container.listen(authProvider, (_, _) {});
      await settle();

      final authorization = auth().authorization().catchError((Object _) => '');
      await settle();
      gated.gate = Completer<void>();
      api.refreshes.single.succeed(tokens(1));
      await settle();

      // The refresh's write is held; sign out and in again meanwhile
      final signingOut = auth().signOut();
      final signingIn = auth().signIn();
      await settle();
      api.signIns.single.succeed(tokens(2));
      await settle();

      gated.gate!.complete();
      await signingOut;
      await signingIn;
      await authorization;
      await settle();

      expect(gated.session?.refreshToken, 'refresh-2');
      expect(state(), isA<AuthSignedIn>());
    });

    test(
      'a refresh that answers after signing out is dropped and signed out too',
      () async {
        await start(stored: stored);

        final authorization = auth().authorization();
        await settle();
        await auth().signOut();

        api.refreshes.single.succeed(tokens(1));
        expect(
          await authorization.catchError((Object _) => 'refused'),
          'refused',
        );
        await settle();

        expect(store.session, isNull);
        expect(api.signedOut, ['refresh-0', 'refresh-1']);
        expect(state(), isA<AuthSignedOut>());
      },
    );

    test('signing in again starts a new session', () async {
      await start(stored: stored);
      final firstSession = (state() as AuthSignedIn).session;

      await auth().signOut();
      final signingIn = auth().signIn();
      await settle();
      api.signIns.single.succeed(tokens(5));
      await signingIn;

      expect((state() as AuthSignedIn).session, isNot(firstSession));
      expect(
        container.read(sessionProvider),
        (state() as AuthSignedIn).session,
      );
      expect(store.session?.refreshToken, 'refresh-5');
    });
  });

  test('tokens never show in a log', () {
    expect('${tokens(1)}', isNot(contains('refresh-1')));
    expect('${tokens(1)}', isNot(contains('access-1')));
    expect('$stored', isNot(contains('refresh-0')));
  });

  test('a stored session reads back, and anything else reads as none', () {
    expect(
      StoredSession.tryParse(stored.toJsonText())?.refreshToken,
      'refresh-0',
    );
    expect(StoredSession.tryParse(stored.toJsonText())?.user, user);
    expect(StoredSession.tryParse('not json'), isNull);
    expect(StoredSession.tryParse('{"refreshToken":""}'), isNull);
  });
}
