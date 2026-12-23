import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/push/notifications.dart';
import 'package:passel/push/push_message.dart';

/// The app's notifications as Android is told of them, over the plugin's channel.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  const push = ItemCreatedPush(
    itemId: 'x7Kp2mQ9vR4tL8wN3bZ6cHf',
    kind: 'note',
    deviceId: 'Hq3vN8mXr2Tk7Lp4WcZ9sBd',
  );

  // TransferService.kt's: the progress, and a failure
  const transfers = {
    (null, 1): 'transfers',
    ('transfers', 1): 'transfer-problems',
  };

  // As Android keeps them: by tag and id, each in its channel
  late Map<(String?, int), String> present;

  // Android 7 has none, so the plugin names none
  late bool hasChannels;

  // Those that can't be taken away
  late Set<int> stuck;

  setUp(() {
    present = {};
    hasChannels = true;
    stuck = {};
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'show':
              final {
                'id': int id,
                'platformSpecifics': Map<Object?, Object?> specifics,
              } = call.arguments as Map;
              present[(specifics['tag'] as String?, id)] =
                  specifics['channelId'] as String;
            case 'cancel':
              final {'id': int id, 'tag': String? tag} = call.arguments as Map;
              if (stuck.contains(id)) throw PlatformException(code: 'stuck');
              present.remove((tag, id));
            case 'getActiveNotifications':
              return [
                for (final MapEntry(key: (tag, id), value: channel)
                    in present.entries)
                  {'id': id, 'tag': tag, if (hasChannels) 'channelId': channel},
              ];
            case 'initialize':
              return true;
            default:
              fail('Not expected: ${call.method}');
          }
          return null;
        });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('one goes by its item\'s id, even after a restart', () async {
    await PlatformLocalNotifications().show(push);
    expect(present.keys, {(null, 1380235911)});

    await PlatformLocalNotifications().cancel(push.itemId);
    expect(present, isEmpty);
  });

  test('those of files on their way stay, and other items\' do', () async {
    present.addAll(transfers);

    final notifications = PlatformLocalNotifications();
    await notifications.show(push);
    await notifications.show(
      const ItemCreatedPush(itemId: 'other', kind: 'file', deviceId: 'd'),
    );
    await notifications.cancel(push.itemId);

    expect(present.keys, {...transfers.keys, (null, notificationId('other'))});
  });

  group('all of them', () {
    Future<void> showSome(PlatformLocalNotifications notifications) async {
      for (final id in ['a', 'b', 'c', 'd']) {
        await notifications.show(
          ItemCreatedPush(itemId: id, kind: 'note', deviceId: 'd'),
        );
      }
    }

    for (final channels in [true, false]) {
      final where = channels ? 'with channels' : 'on Android 7, without';

      test('go after a restart, and nothing else does, $where', () async {
        hasChannels = channels;
        // Android's own summary of four or more, which it takes away itself
        const summary = {('group_key_override', 0x7fffffff): 'items'};
        present
          ..addAll(transfers)
          ..addAll(summary);
        await showSome(PlatformLocalNotifications());
        expect(present, hasLength(7));

        await PlatformLocalNotifications().clear();

        expect(present, {...transfers, ...summary});
      });
    }

    test('stay when they are in a channel of another kind', () async {
      present[(null, 7)] = 'news';

      await PlatformLocalNotifications().clear();

      expect(present.keys, {(null, 7)});
    });

    test('go but for one that cannot, which is an error', () async {
      stuck = {notificationId('b')};
      final notifications = PlatformLocalNotifications();
      await showSome(notifications);

      await expectLater(
        notifications.clear(),
        throwsA(isA<PlatformException>()),
      );

      expect(present.keys, {(null, notificationId('b'))});
    });
  });
}
