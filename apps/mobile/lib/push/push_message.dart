/// A push the app acts on: the `data` of an FCM message (docs/api/README.md, "What a push carries").
/// It holds no content of the item, only what names it.
sealed class Push {
  const Push({required this.itemId, required this.deviceId});

  final String itemId;

  /// The device the message is for.
  final String deviceId;

  /// Null for a message the app ignores: another `type`, which later messages may add, or one that
  /// is missing what it needs.
  static Push? tryParse(Map<String, Object?> data) {
    if (data
        case {
          'type': final String type,
          'itemId': final String itemId,
          'deviceId': final String deviceId,
        }
        when itemId.isNotEmpty && deviceId.isNotEmpty) {
      return switch ((type, data['kind'])) {
        ('item-created', final String kind) => ItemCreatedPush(
          itemId: itemId,
          kind: kind,
          deviceId: deviceId,
        ),
        ('item-deleted', _) => ItemDeletedPush(
          itemId: itemId,
          deviceId: deviceId,
        ),
        _ => null,
      };
    }

    return null;
  }
}

/// An item was sent from another device.
final class ItemCreatedPush extends Push {
  const ItemCreatedPush({
    required super.itemId,
    required this.kind,
    required super.deviceId,
  });

  /// `note`, `link` or `file`, or a kind the app doesn't know yet.
  final String kind;

  @override
  String toString() => 'ItemCreatedPush($kind, $itemId)';
}

/// An item was deleted on another device. It may come before the item's [ItemCreatedPush].
final class ItemDeletedPush extends Push {
  const ItemDeletedPush({required super.itemId, required super.deviceId});

  @override
  String toString() => 'ItemDeletedPush($itemId)';
}

/// The push in [data] when it is for [currentDeviceId], this installation's device; null otherwise.
/// A message for another device id was meant for an earlier sign-in, perhaps of another account, and
/// is dropped, as is any message while the app knows no device of its own.
Push? pushFor(Map<String, Object?> data, String? currentDeviceId) {
  final push = Push.tryParse(data);
  if (push == null || currentDeviceId == null) return null;
  return push.deviceId == currentDeviceId ? push : null;
}

/// What the notification for [push] says. Only the kind: the push carries no content, and the app
/// doesn't fetch the item for it (lib/push/background.dart says why).
({String title, String body}) notificationText(ItemCreatedPush push) =>
    switch (push.kind) {
      'note' => (title: 'New note', body: 'A note was sent to your devices.'),
      'link' => (title: 'New link', body: 'A link was sent to your devices.'),
      'file' => (title: 'New file', body: 'A file was sent to your devices.'),
      _ => (
        title: 'Something new',
        body: 'Something was sent to your devices.',
      ),
    };

/// The notification id for the item [itemId]: one per item, so a push delivered twice shows once, and
/// its deletion finds the notification. FNV-1a of the id, kept to 31 bits, so it is the same in every
/// isolate and every run, as `hashCode` needn't be, and must stay the same in every version: an
/// updated app takes away what the one before it showed.
int notificationId(String itemId) {
  var hash = 0x811c9dc5;
  for (final unit in itemId.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}
