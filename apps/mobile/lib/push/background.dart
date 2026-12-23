import 'dart:ui' show DartPluginRegistrant;

import 'package:firebase_messaging/firebase_messaging.dart';

import 'deleted_items.dart';
import 'item_notifications.dart';
import 'notifications.dart';
import 'push_message.dart';
import 'push_store.dart';
import 'shown_items.dart';

/// A push that arrives while the app is in the background, or not running at all. FCM runs this in
/// an isolate of its own, even when the app's main isolate is alive, so it shares nothing with it but
/// storage.
///
/// For a new item it shows a notification that names only the kind, and doesn't fetch the item:
/// fetching needs an access token, which only the main isolate holds, and a refresh from here would
/// rotate the refresh token under it, which the API takes for a stolen token and signs the
/// installation out (decision 0018, as amended). Opening the notification opens the feed, which has
/// the item. For a deleted one it takes the notification away (item_notifications.dart).
///
/// The app may have come to the front since FCM chose this isolate for the push, so the main one is
/// told of each notification shown.
@pragma('vm:entry-point')
Future<void> onBackgroundPush(RemoteMessage message) async {
  // The plugins' Dart halves, which this isolate's entry point doesn't register by itself
  DartPluginRegistrant.ensureInitialized();

  await handleBackgroundPush(
    message.data,
    store: SecurePushStore(),
    deletedItems: FileDeletedItems(),
    notifications: PlatformLocalNotifications(),
  );
}

/// [onBackgroundPush]'s work: shows a new item's notification, or takes a deleted one's away, for a
/// push in [data] that is for the device in [store], and drops anything else. Never throws: a push it
/// can't act on is lost, and the feed is right either way.
Future<void> handleBackgroundPush(
  Map<String, Object?> data, {
  required PushStore store,
  required DeletedItems deletedItems,
  required LocalNotifications notifications,
}) async {
  try {
    final items = ItemNotifications(
      store: store,
      deletedItems: deletedItems,
      notifications: notifications,
      onShown: tellShown,
    );

    switch (pushFor(data, await store.deviceId())) {
      case final ItemCreatedPush push:
        await items.itemCreated(push);
      case ItemDeletedPush(:final itemId):
        await items.itemDeleted(itemId);
      case null:
    }
  } on Object {
    // Nothing to tell anyone from here
  }
}
