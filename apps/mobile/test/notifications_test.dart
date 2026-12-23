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

  // As Android keeps them: by tag and id
  late Set<(String?, int)> present;

  setUp(() {
    present = {};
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
              present.add((specifics['tag'] as String?, id));
            case 'cancel':
              final {'id': int id, 'tag': String? tag} = call.arguments as Map;
              present.remove((tag, id));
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
    expect(present, {(null, 1380235911)});

    await PlatformLocalNotifications().cancel(push.itemId);
    expect(present, isEmpty);
  });

  test('those of files on their way stay, and other items\' do', () async {
    // TransferService.kt's: the progress, and a failure
    const transfers = {(null, 1), ('transfers', 1)};
    present.addAll(transfers);

    final notifications = PlatformLocalNotifications();
    await notifications.show(push);
    await notifications.show(
      const ItemCreatedPush(itemId: 'other', kind: 'file', deviceId: 'd'),
    );
    await notifications.cancel(push.itemId);

    expect(present, {...transfers, (null, notificationId('other'))});
  });
}
