import 'package:flutter_test/flutter_test.dart';
import 'package:passel/push/background.dart';
import 'package:passel/push/push_message.dart';
import 'package:passel/push/push_store.dart';

import 'support/fake_push.dart';

void main() {
  const device = 'Hq3vN8mXr2Tk7Lp4WcZ9sBd';

  group('pushes', () {
    test('read the shared fixture', () {
      final push = ItemCreatedPush.tryParse(fixturePush());

      expect(push?.itemId, 'x7Kp2mQ9vR4tL8wN3bZ6cHf');
      expect(push?.kind, 'note');
      expect(push?.deviceId, device);
    });

    test('of a type the app does not know, or missing a part, are ignored', () {
      expect(
        ItemCreatedPush.tryParse({...fixturePush(), 'type': 'later'}),
        isNull,
      );
      expect(
        ItemCreatedPush.tryParse({...fixturePush()}..remove('deviceId')),
        isNull,
      );
      expect(
        ItemCreatedPush.tryParse({...fixturePush(), 'itemId': ''}),
        isNull,
      );
      expect(ItemCreatedPush.tryParse(const {}), isNull);
    });

    test('are for this device only', () {
      expect(pushFor(fixturePush(), device), isNotNull);
      // An earlier sign-in's, perhaps of another account
      expect(pushFor(fixturePush(), 'Mz8kQ2wTn5Rb7Yc3VdL9pXf'), isNull);
      // No device known: signed out
      expect(pushFor(fixturePush(), null), isNull);
    });

    test('name only the kind in their notification', () {
      ItemCreatedPush of(String kind) =>
          ItemCreatedPush(itemId: 'i', kind: kind, deviceId: device);

      expect(notificationText(of('note')).title, 'New note');
      expect(notificationText(of('link')).title, 'New link');
      expect(notificationText(of('file')).title, 'New file');
      expect(notificationText(of('later')).title, 'Something new');
    });

    test('get one notification id per item, the same in every run', () {
      final push = ItemCreatedPush.tryParse(fixturePush())!;
      final again = ItemCreatedPush(
        itemId: push.itemId,
        kind: 'note',
        deviceId: device,
      );
      final other = ItemCreatedPush(
        itemId: 'other',
        kind: 'note',
        deviceId: device,
      );

      expect(notificationId(push), notificationId(again));
      expect(notificationId(push), isNot(notificationId(other)));
      expect(notificationId(push), inInclusiveRange(0, 0x7fffffff));
      // FNV-1a of the fixture's id: fixed, so it doesn't move between Dart versions
      expect(notificationId(push), 1380235911);
    });
  });

  group('a push in the background', () {
    test('shows a notification when it is for the stored device', () async {
      final notifications = FakeNotifications();

      await handleBackgroundPush(
        fixturePush(),
        store: MemoryPushStore(device: device),
        notifications: notifications,
      );

      expect(notifications.shown.single.itemId, 'x7Kp2mQ9vR4tL8wN3bZ6cHf');
    });

    test('is dropped for another device, or when signed out', () async {
      final notifications = FakeNotifications();

      await handleBackgroundPush(
        fixturePush(),
        store: MemoryPushStore(device: 'Mz8kQ2wTn5Rb7Yc3VdL9pXf'),
        notifications: notifications,
      );
      await handleBackgroundPush(
        fixturePush(),
        store: MemoryPushStore(),
        notifications: notifications,
      );

      expect(notifications.shown, isEmpty);
    });

    test('never throws, even when the store cannot be read', () async {
      await handleBackgroundPush(
        fixturePush(),
        store: _BrokenStore(),
        notifications: FakeNotifications(),
      );
    });
  });
}

final class _BrokenStore implements PushStore {
  @override
  Future<String?> deviceId() async => throw StateError('Keystore lost');

  @override
  Future<void> setDeviceId(String? id) async {}

  @override
  Future<bool> promptAnswered() async => false;

  @override
  Future<void> setPromptAnswered() async {}
}
