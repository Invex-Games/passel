import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/app.dart';
import 'package:passel/auth/auth_state.dart';
import 'package:passel/auth/token_store.dart';
import 'package:passel/providers.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/share/share_intents.dart';

import 'support/fake_auth.dart';
import 'support/fake_passel_api.dart';

void main() {
  late FakePasselApi api;
  late FakeAuthApi authApi;
  late FakeGoogle google;
  late RecordingTokenStore store;
  late StreamController<Share> shares;

  const stored = StoredSession(refreshToken: 'refresh-0', user: user);

  Future<void> pumpApp(
    WidgetTester tester, {
    SignInMode mode = SignInMode.google,
  }) async {
    api = FakePasselApi();
    authApi = FakeAuthApi();
    google = FakeGoogle();
    store = RecordingTokenStore(stored);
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
          // The real one's files never answer in a widget test's time
          deletedItemsProvider.overrideWithValue(MemoryDeletedItems()),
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

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Future<void> openAccount(WidgetTester tester) async {
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Account'));
    await settle(tester);
  }

  Future<void> askToDelete(WidgetTester tester) async {
    final button = find.text('Delete my account');
    await tester.ensureVisible(button);
    await settle(tester);
    await tester.tap(button);
    await settle(tester);
  }

  testWidgets('the account page names the user and points to export', (
    tester,
  ) async {
    await pumpApp(tester);
    await openAccount(tester);

    expect(find.text('Test User'), findsOneWidget);
    expect(find.textContaining('passel.link'), findsOneWidget);
    expect(find.text('Delete my account'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('keeping the account in the confirmation sends nothing', (
    tester,
  ) async {
    await pumpApp(tester);
    await openAccount(tester);
    await askToDelete(tester);

    expect(find.text('Delete your account?'), findsOneWidget);
    await tester.tap(find.text('Keep my account'));
    await settle(tester);

    expect(find.text('Delete your account?'), findsNothing);
    expect(api.deleteRequests, isEmpty);
    expect(find.text('Delete my account'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('dismissing the confirmation sends nothing', (tester) async {
    await pumpApp(tester);
    await openAccount(tester);
    await askToDelete(tester);

    await tester.tapAt(const Offset(8, 8));
    await settle(tester);

    expect(find.text('Delete your account?'), findsNothing);
    expect(api.deleteRequests, isEmpty);

    await unmount(tester);
  });

  testWidgets(
    'a confirmed deletion shows the deleted page, then the sign-in page',
    (tester) async {
      await pumpApp(tester);
      expect(api.streams, hasLength(1));

      await openAccount(tester);
      await askToDelete(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pump();

      expect(api.deleteRequests.single.argument, user.id);
      expect(find.text('Deleting'), findsOneWidget);

      api.deleteRequests.single.succeed(null);
      await settle(tester);

      expect(find.text('Your account is deleted'), findsOneWidget);
      expect(find.text('Account'), findsNothing, reason: 'the page closed');
      expect(store.session, isNull);
      expect(api.stream.isCancelled, isTrue);
      expect(google.signOuts, 1);

      await tester.tap(find.text('Done'));
      await settle(tester);

      expect(find.text('Sign in with Google'), findsOneWidget);

      // Signing in again works, and opens a new feed
      await tester.tap(find.text('Sign in with Google'));
      await tester.pump();
      await tester.pump();
      authApi.signIns.single.succeed(tokens(1));
      await settle(tester);

      expect(api.streams, hasLength(2));
      expect(store.session?.refreshToken, 'refresh-1');

      await unmount(tester);
    },
  );

  testWidgets('a failed deletion says why and lets the user try again', (
    tester,
  ) async {
    await pumpApp(tester);
    await openAccount(tester);
    await askToDelete(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pump();

    api.deleteRequests.single.fail(const ApiException.network('offline'));
    await settle(tester);

    expect(find.textContaining('could not be reached'), findsOneWidget);
    expect(find.text('Delete my account'), findsOneWidget);
    expect(store.session, isNotNull);

    await askToDelete(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pump();
    expect(api.deleteRequests, hasLength(2));

    await unmount(tester);
  });

  testWidgets('a 400 says nothing was deleted, and stays signed in', (
    tester,
  ) async {
    await pumpApp(tester);
    await openAccount(tester);
    await askToDelete(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pump();

    api.deleteRequests.single.fail(
      ApiException.fromResponse(400, fixture('problems/validation.json')),
    );
    await settle(tester);

    expect(find.textContaining('did not delete anything'), findsOneWidget);
    expect(store.session, isNotNull);

    await unmount(tester);
  });

  testWidgets('the development scheme has no account page', (tester) async {
    await pumpApp(tester, mode: SignInMode.dev);

    // The menu has the device list only
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Account'), findsNothing);

    await unmount(tester);
  });
}
