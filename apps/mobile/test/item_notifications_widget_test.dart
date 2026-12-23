import 'dart:async';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/app.dart';
import 'package:passel/auth/auth_state.dart';
import 'package:passel/providers.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/push/push_store.dart';
import 'package:passel/push/shown_items.dart';
import 'package:passel/share/share_intents.dart';

import 'support/fake_auth.dart';
import 'support/fake_passel_api.dart';
import 'support/fake_push.dart';

/// Opening the app takes the new items' notifications away, however it is opened.
void main() {
  late FakePasselApi api;
  late FakeNotifications notifications;
  late MemoryDeletedItems deletedItems;
  late StreamController<Share> shares;

  /// Starts the app on a phone that showed a notification for each of [present] before. Android has
  /// brought it to the front by then, unless it [isInFront] only later.
  Future<void> pumpApp(
    WidgetTester tester, {
    Set<String> present = const {},
    bool hasPush = true,
    bool isSignedIn = true,
    bool isInFront = true,
    Object? error,
  }) async {
    if (isInFront) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    api = FakePasselApi();
    notifications = FakeNotifications()
      ..present.addAll(present)
      ..cancelError = error;
    deletedItems = MemoryDeletedItems()..ids.add('gone');
    shares = StreamController<Share>();
    addTearDown(shares.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          sharesProvider.overrideWithValue(shares.stream),
          randomProvider.overrideWithValue(FixedRandom()),
          if (!isSignedIn) ...[
            signInModeProvider.overrideWithValue(SignInMode.google),
            authApiProvider.overrideWithValue(FakeAuthApi()),
            tokenStoreProvider.overrideWithValue(RecordingTokenStore(null)),
            googleIdTokensProvider.overrideWithValue(FakeGoogle()),
          ],
          deletedItemsProvider.overrideWithValue(deletedItems),
          pushStoreProvider.overrideWithValue(MemoryPushStore(device: 'd')),
          deviceNamesProvider.overrideWithValue(
            const FixedDeviceNames('Pixel 8'),
          ),
          localNotificationsProvider.overrideWithValue(notifications),
          if (hasPush)
            pushMessagingProvider.overrideWithValue(FakePushMessaging()),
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

  void go(WidgetTester tester, List<AppLifecycleState> states) {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  void leave(WidgetTester tester) => go(tester, [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]);

  void comeBack(WidgetTester tester) => go(tester, [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]);

  /// As the background isolate does.
  Future<void> showInBackground(WidgetTester tester, String itemId) async {
    notifications.present.add(itemId);
    await tester.runAsync(() => _tellFromAnother(itemId));
    await tester.pump();
  }

  testWidgets('starting it does, and keeps the list of deleted items', (
    tester,
  ) async {
    await pumpApp(tester, present: {'a', 'b', 'c', 'd'});

    expect(notifications.present, isEmpty);
    expect(deletedItems.ids, {'gone'});

    await unmount(tester);
  });

  testWidgets('so does starting it before it has come to the front', (
    tester,
  ) async {
    await pumpApp(tester, present: {'a'}, isInFront: false);
    expect(notifications.present, isEmpty);

    // The background isolate is still at work, and the word of it comes too early
    await showInBackground(tester, 'b');
    expect(notifications.present, {'b'});

    go(tester, [AppLifecycleState.resumed]);
    await tester.pump();
    expect(notifications.present, isEmpty);

    await unmount(tester);
  });

  testWidgets('coming back to it does, and leaving it does not', (
    tester,
  ) async {
    await pumpApp(tester);

    leave(tester);
    notifications.present.addAll({'a', 'b'});
    await tester.pump(const Duration(minutes: 1));
    expect(notifications.present, {'a', 'b'});

    comeBack(tester);
    await tester.pump();
    expect(notifications.present, isEmpty);

    // From something that left it in sight, such as another app beside it
    go(tester, [AppLifecycleState.inactive]);
    notifications.present.add('c');
    await tester.pump();
    expect(notifications.present, {'c'});

    go(tester, [AppLifecycleState.resumed]);
    await tester.pump();
    expect(notifications.present, isEmpty);

    await unmount(tester);
  });

  testWidgets('a tap on one takes the others too', (tester) async {
    await pumpApp(tester);
    leave(tester);
    notifications.present.addAll({'a', 'b', 'c'});

    // Android takes the tapped one away
    notifications.present.remove('b');
    notifications.taps.add(null);
    comeBack(tester);
    await settle(tester);

    expect(notifications.present, isEmpty);

    await unmount(tester);
  });

  testWidgets('a share from another app does', (tester) async {
    await pumpApp(tester);
    leave(tester);
    notifications.present.add('a');

    shares.add(const Share('Hello'));
    comeBack(tester);
    await settle(tester);

    expect(find.text('Hello'), findsOneWidget);
    expect(notifications.present, isEmpty);

    await unmount(tester);
  });

  testWidgets('it does while signed out', (tester) async {
    await pumpApp(tester, present: {'a'}, isSignedIn: false);

    expect(find.text('Sign in with Google'), findsOneWidget);
    expect(notifications.present, isEmpty);

    await unmount(tester);
  });

  testWidgets('one shown in the background goes while the app is in front, '
      'and stays while it is not', (tester) async {
    await pumpApp(tester);
    await showInBackground(tester, 'a');
    expect(notifications.present, isEmpty);

    go(tester, [AppLifecycleState.inactive]);
    await showInBackground(tester, 'b');
    expect(notifications.present, {'b'});

    go(tester, [AppLifecycleState.hidden, AppLifecycleState.paused]);
    await showInBackground(tester, 'c');
    expect(notifications.present, {'b', 'c'});

    comeBack(tester);
    await tester.pump();
    expect(notifications.present, isEmpty);

    await unmount(tester);
  });

  group('a feed that is waiting to reconnect', () {
    /// Fails until the wait for the next attempt is a minute or so.
    Future<int> cutOff(WidgetTester tester) async {
      api.openFailures.addAll([
        for (var i = 0; i < 6; i++) const ApiException.network('gone'),
      ]);
      await api.stream.close();
      await tester.pump();
      while (api.openFailures.isNotEmpty) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump(const Duration(seconds: 5));
      return api.lastEventIds.length;
    }

    testWidgets('does so as the app comes back', (tester) async {
      await pumpApp(tester);
      leave(tester);
      final attempts = await cutOff(tester);
      expect(attempts, 7);

      comeBack(tester);
      await tester.pump();
      expect(api.lastEventIds, hasLength(attempts + 1));

      await unmount(tester);
    });

    testWidgets('does so when one is shown while the app is in front', (
      tester,
    ) async {
      await pumpApp(tester);
      final attempts = await cutOff(tester);

      await showInBackground(tester, 'a');
      expect(api.lastEventIds, hasLength(attempts + 1));

      await unmount(tester);
    });
  });

  testWidgets('notifications that cannot be taken away are no error', (
    tester,
  ) async {
    await pumpApp(tester, present: {'a'}, error: StateError('No'));
    await showInBackground(tester, 'b');
    leave(tester);
    comeBack(tester);
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Live'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('nothing is looked for without push', (tester) async {
    await pumpApp(tester, hasPush: false, present: {'a'});
    leave(tester);
    comeBack(tester);
    await showInBackground(tester, 'b');

    expect(notifications.clears, 0);
    expect(notifications.present, {'a', 'b'});

    await unmount(tester);
  });
}

// Apart from the tests, whose variables can't go to another isolate
Future<void> _tellFromAnother(String itemId) =>
    Isolate.run(() => tellShown(itemId));
