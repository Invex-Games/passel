import 'dart:ui' show DartPluginRegistrant;

import 'package:firebase_messaging/firebase_messaging.dart';

import 'notifications.dart';
import 'push_message.dart';
import 'push_store.dart';

/// A push that arrives while the app is in the background, or not running at all. FCM runs this in
/// an isolate of its own, even when the app's main isolate is alive, so it shares nothing with it but
/// storage.
///
/// It shows a notification that names only the kind, and doesn't fetch the item, which decision
/// 0018 has the app do: fetching needs an access token, which only the main isolate holds, and a
/// refresh from here would rotate the refresh token under it, which the API takes for a stolen
/// token and signs the installation out. Opening the notification opens the feed, which has the
/// item.
@pragma('vm:entry-point')
Future<void> onBackgroundPush(RemoteMessage message) async {
  // The plugins' Dart halves, which this isolate's entry point doesn't register by itself
  DartPluginRegistrant.ensureInitialized();

  await handleBackgroundPush(
    message.data,
    store: SecurePushStore(),
    notifications: PlatformLocalNotifications(),
  );
}

/// [onBackgroundPush]'s work: shows the notification for a push in [data] that is for the device in
/// [store], and drops anything else. Never throws: a push it can't show is lost, and the item is in
/// the feed either way.
Future<void> handleBackgroundPush(
  Map<String, Object?> data, {
  required PushStore store,
  required LocalNotifications notifications,
}) async {
  try {
    final push = pushFor(data, await store.deviceId());
    if (push != null) await notifications.show(push);
  } on Object {
    // Nothing to tell anyone from here
  }
}
