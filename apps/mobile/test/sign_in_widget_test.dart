import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/app.dart';
import 'package:passel/auth/auth_state.dart';
import 'package:passel/auth/token_store.dart';
import 'package:passel/providers.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/push/push_store.dart';
import 'package:passel/share/share_intents.dart';
import 'package:passel/theme/passel_tokens.g.dart';

import 'support/fake_auth.dart';
import 'support/fake_passel_api.dart';
import 'support/fake_push.dart';

void main() {
  late FakePasselApi api;
  late FakeAuthApi authApi;
  late FakeGoogle google;
  late RecordingTokenStore store;
  late StreamController<Share> shares;

  const stored = StoredSession(refreshToken: 'refresh-0', user: user);

  Future<void> pumpApp(
    WidgetTester tester, {
    StoredSession? session,
    SignInMode mode = SignInMode.google,
    FakePushMessaging? messaging,
    MemoryPushStore? pushStore,
  }) async {
    api = FakePasselApi();
    authApi = FakeAuthApi();
    google = FakeGoogle();
    store = RecordingTokenStore(session);
    shares = StreamController<Share>();
    addTearDown(shares.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          signInModeProvider.overrideWithValue(mode),
          authApiProvider.overrideWithValue(authApi),
          tokenStoreProvider.overrideWithValue(store),
          googleIdTokensProvider.overrideWithValue(google),
          passelApiProvider.overrideWithValue(api),
          sharesProvider.overrideWithValue(shares.stream),
          randomProvider.overrideWithValue(FixedRandom()),
          if (messaging != null) ...[
            pushMessagingProvider.overrideWithValue(messaging),
            localNotificationsProvider.overrideWithValue(FakeNotifications()),
            // The real one's files never answer in a widget test's time
            deletedItemsProvider.overrideWithValue(MemoryDeletedItems()),
            deviceNamesProvider.overrideWithValue(
              const FixedDeviceNames('Pixel 8'),
            ),
          ],
          if (pushStore != null) pushStoreProvider.overrideWithValue(pushStore),
        ],
        child: const PasselApp(useDynamicColor: false),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  Future<void> signIn(WidgetTester tester) async {
    await tester.tap(find.text('Sign in with Google'));
    await tester.pump();
    await tester.pump();
    authApi.signIns.last.succeed(tokens(authApi.signIns.length));
    await settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('signed out, shows the sign-in page in the brand colours', (
    tester,
  ) async {
    await pumpApp(tester);

    expect(find.text('Sign in with Google'), findsOneWidget);
    expect(api.streams, isEmpty, reason: 'no feed without a session');

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, PasselColorsLight.primaryContainer);

    await unmount(tester);
  });

  testWidgets('starting signed out forgets a device an earlier run left', (
    tester,
  ) async {
    // The earlier run's session was never stored, so nothing signed it out
    final messaging = FakePushMessaging();
    final pushStore = MemoryPushStore(device: 'Hq3vN8mXr2Tk7Lp4WcZ9sBd');
    await pumpApp(tester, messaging: messaging, pushStore: pushStore);
    await settle(tester);

    expect(find.text('Sign in with Google'), findsOneWidget);
    expect(pushStore.device, isNull);
    expect(messaging.deletes, 1);

    // The next session is a device of its own, and signing out of it deletes its token once
    await signIn(tester);
    api.describeRequests.single.succeed(fixtureDevice());
    await settle(tester);
    expect(pushStore.device, fixtureDevice().id);
    expect(messaging.deletes, 1);

    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Sign out'));
    await settle(tester);
    expect(pushStore.device, isNull);
    expect(messaging.deletes, 2);

    await unmount(tester);
  });

  testWidgets('starting signed out with no device left deletes no token', (
    tester,
  ) async {
    final messaging = FakePushMessaging();
    await pumpApp(tester, messaging: messaging, pushStore: MemoryPushStore());
    await settle(tester);

    expect(messaging.deletes, 0);

    await unmount(tester);
  });

  testWidgets('starting signed in keeps the device an earlier run stored', (
    tester,
  ) async {
    final messaging = FakePushMessaging();
    final pushStore = MemoryPushStore(device: 'Hq3vN8mXr2Tk7Lp4WcZ9sBd');
    await pumpApp(
      tester,
      session: stored,
      messaging: messaging,
      pushStore: pushStore,
    );
    await settle(tester);

    expect(pushStore.device, 'Hq3vN8mXr2Tk7Lp4WcZ9sBd');
    expect(messaging.deletes, 0);

    await unmount(tester);
  });

  testWidgets('signing in opens the feed and its stream', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.text('Sign in with Google'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Signing in'), findsOneWidget);

    authApi.signIns.single.succeed(tokens(1));
    await settle(tester);

    expect(find.text('Sign in with Google'), findsNothing);
    expect(api.streams, hasLength(1));
    expect(store.session?.refreshToken, 'refresh-1');

    await unmount(tester);
  });

  testWidgets('past the signup cap, shows "Passel is full" from the API', (
    tester,
  ) async {
    await pumpApp(tester);

    await tester.tap(find.text('Sign in with Google'));
    await tester.pump();
    await tester.pump();
    authApi.signIns.single.fail(fullProblem());
    await settle(tester);

    expect(find.text('Passel is full'), findsOneWidget);
    expect(find.textContaining('room for no more accounts'), findsOneWidget);
    expect(api.streams, isEmpty);

    await tester.tap(find.text('Use another account'));
    await settle(tester);
    expect(find.text('Sign in with Google'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('a refused sign-in says so on the sign-in page', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.text('Sign in with Google'));
    await tester.pump();
    await tester.pump();
    authApi.signIns.single.fail(refusedRefresh());
    await settle(tester);

    expect(
      find.textContaining('did not accept that Google sign-in'),
      findsOneWidget,
    );

    await unmount(tester);
  });

  testWidgets(
    'a sign-in refused with 429 says how long to wait, and can try again',
    (tester) async {
      await pumpApp(tester);

      await tester.tap(find.text('Sign in with Google'));
      await tester.pump();
      await tester.pump();
      authApi.signIns.single.fail(tooManyRequests(42));
      await settle(tester);

      expect(
        find.text(
          'Too many sign-ins from this network. Try again in 42 seconds.',
        ),
        findsOneWidget,
      );
      expect(find.text('Sign in with Google'), findsOneWidget);

      await signIn(tester);
      expect(authApi.signIns, hasLength(2));
      expect(api.streams, hasLength(1));

      await unmount(tester);
    },
  );

  testWidgets('signing out from the menu closes the stream and shows sign-in', (
    tester,
  ) async {
    await pumpApp(tester, session: stored);

    expect(api.streams, hasLength(1));

    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Sign out'));
    await settle(tester);

    expect(find.text('Sign in with Google'), findsOneWidget);
    expect(api.stream.isCancelled, isTrue);
    expect(store.session, isNull);
    expect(authApi.signedOut, ['refresh-0']);

    await unmount(tester);
  });

  testWidgets('a share while signed out is sent after signing in', (
    tester,
  ) async {
    await pumpApp(tester);

    shares.add(const Share('https://example.com/shared'));
    await settle(tester);

    expect(find.text('Sign in to send what you shared.'), findsOneWidget);
    expect(find.text('Send a link'), findsNothing);

    await signIn(tester);

    expect(find.text('Send a link'), findsOneWidget);
    expect(find.text('https://example.com/shared'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('shares still arrive after signing out and in again', (
    tester,
  ) async {
    await pumpApp(tester, session: stored);

    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Sign out'));
    await settle(tester);
    await signIn(tester);

    shares.add(const Share('a note shared'));
    await settle(tester);

    expect(find.text('Send a note'), findsOneWidget);
    expect(api.streams, hasLength(2));
    expect(api.streams.first.isCancelled, isTrue);

    await unmount(tester);
  });

  testWidgets(
    'signing out closes the send sheet, and a late send leaves the next session alone',
    (tester) async {
      await pumpApp(tester, session: stored);

      await tester.tap(find.text('Send'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'From the first account');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pump();
      expect(api.sendRequests, hasLength(1));

      final container = ProviderScope.containerOf(
        tester.element(find.byType(PasselApp)),
      );
      await container.read(authProvider.notifier).signOut();
      await settle(tester);

      expect(find.text('Send a note'), findsNothing);
      expect(find.text('Sign in with Google'), findsOneWidget);

      await signIn(tester);
      expect(api.streams, hasLength(2));

      // The first account's send fails now
      api.sendRequests.single.fail(unauthorized);
      await settle(tester);

      expect(api.streams.last.isCancelled, isFalse);
      expect(find.text('Signed out'), findsNothing);

      await unmount(tester);
    },
  );

  testWidgets('the development scheme has no sign-in and no sign-out', (
    tester,
  ) async {
    await pumpApp(tester, mode: SignInMode.dev);

    expect(find.text('Sign in with Google'), findsNothing);
    expect(api.streams, hasLength(1));

    await tester.tap(find.byTooltip('More'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Sign out'), findsNothing);

    await unmount(tester);
  });

  testWidgets('a release build with no client id says it is not set up', (
    tester,
  ) async {
    await pumpApp(tester, mode: SignInMode.notConfigured);

    expect(find.text('Not set up'), findsOneWidget);
    expect(api.streams, isEmpty);

    await unmount(tester);
  });
}
