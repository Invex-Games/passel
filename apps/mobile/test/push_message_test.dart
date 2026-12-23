import 'package:flutter_test/flutter_test.dart';
import 'package:passel/push/background.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/push/push_message.dart';
import 'package:passel/push/push_store.dart';
import 'package:passel/push/shown_items.dart';

import 'support/fake_push.dart';

void main() {
  const device = 'Hq3vN8mXr2Tk7Lp4WcZ9sBd';
  const item = 'x7Kp2mQ9vR4tL8wN3bZ6cHf';

  group('pushes', () {
    test('read the shared fixture', () {
      final push = Push.tryParse(fixturePush())! as ItemCreatedPush;

      expect(push.itemId, item);
      expect(push.kind, 'note');
      expect(push.deviceId, device);

      final deleted = Push.tryParse(fixtureDeletedPush())! as ItemDeletedPush;

      expect(deleted.itemId, item);
      expect(deleted.deviceId, device);
    });

    test('of a type the app does not know, or missing a part, are ignored', () {
      expect(Push.tryParse({...fixturePush(), 'type': 'later'}), isNull);
      expect(Push.tryParse(fixturePush()..remove('kind')), isNull);
      expect(Push.tryParse(const {}), isNull);

      for (final push in [fixturePush, fixtureDeletedPush]) {
        expect(Push.tryParse(push()..remove('type')), isNull);
        expect(Push.tryParse(push()..remove('deviceId')), isNull);
        expect(Push.tryParse(push()..remove('itemId')), isNull);
        expect(Push.tryParse({...push(), 'itemId': ''}), isNull);
      }
    });

    test('are for this device only', () {
      for (final push in [fixturePush(), fixtureDeletedPush()]) {
        expect(pushFor(push, device), isNotNull);
        // An earlier sign-in's, perhaps of another account
        expect(pushFor(push, 'Mz8kQ2wTn5Rb7Yc3VdL9pXf'), isNull);
        // No device known: signed out
        expect(pushFor(push, null), isNull);
      }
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
      expect(notificationId(item), isNot(notificationId('other')));
      expect(notificationId(item), inInclusiveRange(0, 0x7fffffff));
      // FNV-1a of the fixture's id: fixed, so it doesn't move between Dart versions, or between
      // versions of the app, which take away what an earlier one showed
      expect(notificationId(item), 1380235911);
    });
  });

  group('a push in the background', () {
    late MemoryPushStore store;
    late MemoryDeletedItems deletedItems;
    late FakeNotifications notifications;

    setUp(() {
      store = MemoryPushStore(device: device);
      deletedItems = MemoryDeletedItems();
      notifications = FakeNotifications();
    });

    Future<void> handle(Map<String, Object?> data, {PushStore? from}) =>
        handleBackgroundPush(
          data,
          store: from ?? store,
          deletedItems: deletedItems,
          notifications: notifications,
        );

    test('shows a notification when it is for the stored device', () async {
      await handle(fixturePush());

      expect(notifications.shown.single.itemId, item);
    });

    test('that the item was deleted takes the notification away', () async {
      await handle(fixturePush());
      await handle({...fixturePush(), 'itemId': 'other'});
      await handle(fixtureDeletedPush());

      expect(notifications.present, {'other'});
    });

    test('for an item whose deletion came first shows nothing', () async {
      await handle(fixtureDeletedPush());
      await handle(fixturePush());

      expect(notifications.shown, isEmpty);

      // Only that item's
      await handle({...fixturePush(), 'itemId': 'other'});
      expect(notifications.present, {'other'});
    });

    test('tells the main isolate of a notification it shows', () async {
      final heard = <String>[];
      final listening = shownItems().listen(heard.add);
      addTearDown(listening.cancel);

      await handle(fixturePush());
      await handle(fixtureDeletedPush());
      await handle({...fixturePush(), 'deviceId': 'another'});
      await pumpEventQueue();

      expect(heard, [item]);
    });

    test('is dropped for another device, or when signed out', () async {
      await handle(fixturePush());

      for (final other in ['Mz8kQ2wTn5Rb7Yc3VdL9pXf', null]) {
        store.device = other;
        await handle({...fixturePush(), 'itemId': 'late'});
        await handle(fixtureDeletedPush());
      }

      expect(notifications.present, {item});
      expect(notifications.cancelled, isEmpty);
      expect(deletedItems.ids, isEmpty);
    });

    test('never throws, even when the store cannot be read', () async {
      await handle(fixturePush(), from: _BrokenStore());
      await handle(fixtureDeletedPush(), from: _BrokenStore());

      notifications.cancelError = StateError('No notifications');
      await handle(fixtureDeletedPush());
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
