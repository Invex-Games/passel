import 'deleted_items.dart';
import 'notifications.dart';
import 'push_message.dart';
import 'push_store.dart';

/// The notifications of new items: shown when one arrives, and taken away when the item is deleted.
/// The main isolate and the background one each have their own, over the same storage.
///
/// A deletion may come before the item's own push, or while the other isolate is about to show it.
/// So a deletion is written down before its notification is taken away, and a new item's notification
/// is checked for both before it is shown and after. Whichever way the two fall, either the check
/// finds the deletion or the deletion finds the notification.
///
/// Never throws: nobody could act on it, and the feed is right either way.
final class ItemNotifications {
  const ItemNotifications({
    required PushStore store,
    required DeletedItems deletedItems,
    required LocalNotifications notifications,
  }) : _store = store,
       _deletedItems = deletedItems,
       _notifications = notifications;

  final PushStore _store;
  final DeletedItems _deletedItems;
  final LocalNotifications _notifications;

  /// Shows the notification for [push], unless the item is deleted.
  Future<void> itemCreated(ItemCreatedPush push) async {
    if (await _isDeleted(push.itemId)) return;

    try {
      await _notifications.show(push);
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
      // It stays until the user dismisses it
    }
  }
}
