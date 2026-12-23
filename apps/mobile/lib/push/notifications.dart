import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'push_message.dart';

/// The app's own notifications, which it shows for a push: FCM's messages are data only, so the
/// system shows none by itself.
abstract interface class LocalNotifications {
  /// Shows the notification for [push]. May throw.
  Future<void> show(ItemCreatedPush push);

  /// Takes away the notification that [show] showed for the item [itemId], in this run or an earlier
  /// one. Does nothing when there is none. May throw.
  Future<void> cancel(String itemId);

  /// Whether the user lets the app show notifications: Android 13's permission, or the app's switch
  /// in Android's settings.
  Future<bool> enabled();

  /// Asks for Android 13's notification permission, and answers whether notifications are now on.
  /// Once the user has refused twice, Android answers at once without asking.
  Future<bool> requestPermission();

  /// Each tap on one of the app's notifications while the app is running, so it can go back to
  /// the feed. A tap that starts the app opens it at the feed anyway.
  Stream<void> get opened;
}

/// No notifications: what a build without push, and a test, has.
final class NoLocalNotifications implements LocalNotifications {
  const NoLocalNotifications();

  @override
  Future<void> show(ItemCreatedPush push) async {}

  @override
  Future<void> cancel(String itemId) async {}

  @override
  Future<bool> enabled() async => false;

  @override
  Future<bool> requestPermission() async => false;

  @override
  Stream<void> get opened => const Stream.empty();
}

/// flutter_local_notifications, in one channel, "New items". Usable in the background isolate too.
final class PlatformLocalNotifications implements LocalNotifications {
  PlatformLocalNotifications([FlutterLocalNotificationsPlugin? plugin])
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  Future<void>? _started;
  final _opened = StreamController<void>.broadcast();

  static const _channel = AndroidNotificationDetails(
    'items',
    'New items',
    channelDescription: 'Links, notes and files sent to your devices',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.message,
    // The text names only the kind, but a lock screen needn't show even that
    visibility: NotificationVisibility.private,
    autoCancel: true,
  );

  // A tap reaches the isolate that started the plugin while the app runs: the main one, which reads
  // the permission as soon as push is registered
  Future<void> _start() => _started ??= _plugin.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('ic_notification'),
    ),
    onDidReceiveNotificationResponse: (_) => _opened.add(null),
  );

  @override
  Stream<void> get opened => _opened.stream;

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();

  @override
  Future<void> show(ItemCreatedPush push) async {
    await _start();
    final text = notificationText(push);
    await _plugin.show(
      id: notificationId(push.itemId),
      title: text.title,
      body: text.body,
      notificationDetails: const NotificationDetails(android: _channel),
    );
  }

  // With no tag, as it was shown. The notifications of files on their way (TransferService.kt) have an
  // id of their own, 1, and one of them a tag. Needs no start: nothing is shown or heard
  @override
  Future<void> cancel(String itemId) =>
      _plugin.cancel(id: notificationId(itemId));

  @override
  Future<bool> enabled() async {
    await _start();
    return await _android?.areNotificationsEnabled() ?? false;
  }

  @override
  Future<bool> requestPermission() async {
    await _start();
    return await _android?.requestNotificationsPermission() ?? false;
  }
}
