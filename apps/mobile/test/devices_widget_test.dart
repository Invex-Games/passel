import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/app.dart';
import 'package:passel/providers.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/push/push_store.dart';
import 'package:passel/share/share_intents.dart';
import 'package:passel/ui/devices_screen.dart';

import 'support/fake_passel_api.dart';
import 'support/fake_push.dart';

void main() {
  late FakePasselApi api;
  late FakePushMessaging messaging;
  late FakeNotifications notifications;
  late MemoryPushStore store;
  late StreamController<Share> shares;

  // The fixture's devices were last seen on 21 December 2026, mid-morning
  final now = DateTime.utc(2026, 12, 21, 12);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  /// The app under the development scheme, which signs in at once, with push.
  Future<void> pumpApp(WidgetTester tester, {bool allowed = false}) async {
    api = FakePasselApi();
    messaging = FakePushMessaging();
    notifications = FakeNotifications(allowed: allowed);
    store = MemoryPushStore();
    shares = StreamController<Share>();
    addTearDown(shares.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          sharesProvider.overrideWithValue(shares.stream),
          randomProvider.overrideWithValue(FixedRandom()),
          pushMessagingProvider.overrideWithValue(messaging),
          deletedItemsProvider.overrideWithValue(MemoryDeletedItems()),
          localNotificationsProvider.overrideWithValue(notifications),
          pushStoreProvider.overrideWithValue(store),
          deviceNamesProvider.overrideWithValue(
            const FixedDeviceNames('Pixel 8'),
          ),
        ],
        child: const PasselApp(useDynamicColor: false),
      ),
    );
    await tester.pump();
  }

  /// The device list on its own, against the fake API.
  Future<void> pumpDevices(WidgetTester tester) async {
    api = FakePasselApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          pushStoreProvider.overrideWithValue(MemoryPushStore()),
          deviceNamesProvider.overrideWithValue(const FixedDeviceNames(null)),
        ],
        child: MaterialApp(home: DevicesScreen(now: () => now)),
      ),
    );
    await tester.pump();
  }

  Future<void> registerDevice(WidgetTester tester) async {
    api.describeRequests.single.succeed(fixtureDevice());
    await tester.pump();
    api.pushTokenRequests.single.succeed(null);
    await tester.pump();
    await tester.pump();
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  group('the device list', () {
    testWidgets(
      'names each device, marks this one and says when the others were seen',
      (tester) async {
        await pumpDevices(tester);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        api.deviceListRequests.single.succeed(fixtureDevices());
        await settle(tester);

        expect(find.text('Chrome on Windows'), findsOneWidget);
        expect(find.text('Seen 1 hour ago'), findsOneWidget);
        expect(find.text('Web app'), findsOneWidget);
        expect(find.text('Pixel 8'), findsOneWidget);
        expect(find.text('This device'), findsOneWidget);
        // Only the other device can be signed out from here
        expect(find.widgetWithText(TextButton, 'Sign out'), findsOneWidget);

        await unmount(tester);
      },
    );

    testWidgets('signs another device out after asking', (tester) async {
      await pumpDevices(tester);
      api.deviceListRequests.single.succeed(fixtureDevices());
      await settle(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
      await settle(tester);
      expect(find.text('Sign out Chrome on Windows?'), findsOneWidget);

      // Cancelled: nothing is sent
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(api.signOutDeviceRequests, isEmpty);

      await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await tester.pump();

      expect(
        api.signOutDeviceRequests.single.argument,
        'Mz8kQ2wTn5Rb7Yc3VdL9pXf',
      );

      api.signOutDeviceRequests.single.succeed(null);
      await settle(tester);

      expect(find.text('Chrome on Windows'), findsNothing);
      expect(find.text('Signed out Chrome on Windows'), findsOneWidget);
      expect(find.text('Pixel 8'), findsOneWidget);

      await unmount(tester);
    });

    testWidgets('a failed sign-out keeps the device and says why', (
      tester,
    ) async {
      await pumpDevices(tester);
      api.deviceListRequests.single.succeed(fixtureDevices());
      await settle(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await tester.pump();
      api.signOutDeviceRequests.single.fail(serverError);
      await settle(tester);

      expect(find.text('Chrome on Windows'), findsOneWidget);
      expect(find.text('Not signed out: Unavailable'), findsOneWidget);

      await unmount(tester);
    });

    testWidgets('a list that did not load can be tried again', (tester) async {
      await pumpDevices(tester);
      api.deviceListRequests.single.fail(serverError);
      await settle(tester);

      expect(
        find.text('The devices did not load: Unavailable'),
        findsOneWidget,
      );

      await tester.tap(find.text('Retry'));
      await tester.pump();
      api.deviceListRequests.last.succeed(fixtureDevices());
      await settle(tester);

      expect(find.text('Pixel 8'), findsOneWidget);
      expect(find.textContaining('did not load'), findsNothing);

      await unmount(tester);
    });

    testWidgets('the development scheme has none', (tester) async {
      await pumpDevices(tester);
      api.deviceListRequests.single.succeed(const []);
      await settle(tester);

      expect(find.text('No devices'), findsOneWidget);

      await unmount(tester);
    });

    testWidgets('opens from the feed menu', (tester) async {
      await pumpApp(tester);

      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Devices'));
      await settle(tester);

      // The large app bar's title, expanded and collapsed
      expect(find.text('Devices'), findsWidgets);
      expect(api.deviceListRequests, hasLength(1));

      await unmount(tester);
    });

    testWidgets('a tap on a notification goes back to the feed', (
      tester,
    ) async {
      await pumpApp(tester);
      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Devices'));
      await settle(tester);
      expect(find.byType(DevicesScreen), findsOneWidget);

      notifications.taps.add(null);
      await settle(tester);

      expect(find.byType(DevicesScreen), findsNothing);
      expect(find.text('Passel'), findsWidgets);

      await unmount(tester);
    });
  });

  group('describing when a device was last seen', () {
    final at = DateTime(2026, 12, 21, 12);

    test('within the 15 minutes it lags by, it is active now', () {
      expect(
        describeLastSeen(at.subtract(const Duration(minutes: 14)), at),
        'Active now',
      );
    });

    test('then in minutes, hours, yesterday and a date', () {
      expect(
        describeLastSeen(at.subtract(const Duration(minutes: 40)), at),
        'Seen 40 minutes ago',
      );
      expect(
        describeLastSeen(at.subtract(const Duration(hours: 1)), at),
        'Seen 1 hour ago',
      );
      expect(
        describeLastSeen(at.subtract(const Duration(hours: 5)), at),
        'Seen 5 hours ago',
      );
      expect(describeLastSeen(DateTime(2026, 12, 20, 9), at), 'Seen yesterday');
      expect(describeLastSeen(DateTime(2026, 12, 2, 9), at), 'Seen 2 Dec');
      expect(
        describeLastSeen(DateTime(2025, 11, 30, 9), at),
        'Seen 30 Nov 2025',
      );
    });
  });

  group('the notification prompt', () {
    testWidgets(
      'shows once pushes reach this phone but cannot be shown, and asks',
      (tester) async {
        await pumpApp(tester);
        expect(find.text('Know when something arrives'), findsNothing);

        await registerDevice(tester);
        await settle(tester);

        expect(find.text('Know when something arrives'), findsOneWidget);

        await tester.tap(find.text('Turn on'));
        await settle(tester);

        expect(notifications.requests, 1);
        expect(find.text('Know when something arrives'), findsNothing);
        expect(store.answered, isTrue);

        await unmount(tester);
      },
    );

    testWidgets('"Not now" hides it without asking', (tester) async {
      await pumpApp(tester);
      await registerDevice(tester);
      await settle(tester);

      await tester.tap(find.text('Not now'));
      await settle(tester);

      expect(notifications.requests, 0);
      expect(find.text('Know when something arrives'), findsNothing);
      expect(store.answered, isTrue);

      await unmount(tester);
    });

    testWidgets('is not shown when notifications are on', (tester) async {
      await pumpApp(tester, allowed: true);
      await registerDevice(tester);
      await settle(tester);

      expect(find.text('Know when something arrives'), findsNothing);

      await unmount(tester);
    });
  });
}
