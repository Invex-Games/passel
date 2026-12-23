import 'deleted_items.dart';
import 'notifications.dart';
import 'push_message.dart';
import 'push_store.dart';

/// The notifications of new items: shown when one arrives, and taken away when the item is deleted or
/// the user opens the app, whose feed shows it. The main isolate and the background one each have
/// their own, over the same storage.
///
/// A deletion may come before the item's own push, or while the other isolate is about to show it.
/// So a deletion is written down before its notification is taken away, and a new item's notification
/// is checked for both before it is shown and after. Whichever way the two fall, either the check
/// finds the deletion or the deletion finds the notification.
///
/// The background isolate may also be about to show one as the app opens. So it tells the main one of
/// each it has shown (shown_items.dart). Whichever way the two fall, either the app is open when it
/// hears of the notification or opening it finds the notification.
///
/// Never throws: nobody could act on it, and the feed is right either way.
final class ItemNotifications {
  const ItemNotifications({
    required PushStore store,
    required DeletedItems deletedItems,
    required LocalNotifications notifications,
    void Function(String itemId)? onShown,
  }) : _store = store,
       _deletedItems = deletedItems,
       _notifications = notifications,
       _onShown = onShown;

  final PushStore _store;
  final DeletedItems _deletedItems;
  final LocalNotifications _notifications;

  /// Told of each item whose notification has been shown.
  final void Function(String itemId)? _onShown;

  /// Shows the notification for [push], unless the item is deleted.
  Future<void> itemCreated(ItemCreatedPush push) async {
    if (await _isDeleted(push.itemId)) return;

    try {
      await _notifications.show(push);
      _onShown?.call(push.itemId);
    } on Object {
      return;
    }

    if (await _isDeleted(push.itemId)) await _cancel(push.itemId);
  }

  /// Takes the notification of the item [id] away, and shows none for it from now on.
  Future<void> itemDeleted(String id) async {
    // Apart, so that a list that can't be written doesn't leave the notification there
    await _remember(id);
    await _cancel(id);
  }

  /// Takes every notification away: the user has opened the app. What is remembered of deleted items
  /// stays, since a push for one of them may still come.
  Future<void> appOpened() async {
    try {
      await _notifications.clear();
    } on Object {
      // They stay until the user dismisses them, or opens the app again
    }
  }

  /// Takes the notification of the item [id] away, which the background isolate showed while the app
  /// is open.
  Future<void> shownWhileOpen(String id) => _cancel(id);

  Future<void> _remember(String id) async {
    try {
      // Every push is dropped while no device is stored, so there is nothing to remember an id for
      final device = await _store.deviceId();
      if (device == null) return;

      await _deletedItems.add(id);

      // The session's end forgets the device and then the list, perhaps before this was added to it
      if (await _store.deviceId() != device) await _deletedItems.remove(id);
    } on Object {
      // A push for the item that comes late shows it, as if the deletion hadn't been heard of
    }
  }

  /// False when the list can't be read: a notification that leads to nothing is a smaller loss than
  /// a new item nobody hears of.
  Future<bool> _isDeleted(String id) async {
    try {
      return await _deletedItems.contains(id);
    } on Object {
      return false;
    }
  }

  Future<void> _cancel(String id) async {
    try {
      await _notifications.cancel(id);
    } on Object {
      // It stays until the user dismisses it, or opens the app
    }
  }
}
