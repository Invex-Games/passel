import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../api/retry_after.dart';
import '../providers.dart';

/// Where deleting an item stands. An item nobody deletes, or that is gone, has none.
sealed class ItemDeletion {
  const ItemDeletion();
}

/// The API was asked, and hasn't confirmed it yet.
final class Deleting extends ItemDeletion {
  const Deleting();
}

/// It wasn't deleted, as far as the app can tell, so the item stays.
final class DeletionFailed extends ItemDeletion {
  const DeletionFailed(this.message);

  final String message;
}

/// The deletions the user asked for that are under way or failed, by their item's id. They are kept
/// here rather than in the cards, which don't outlive being scrolled away.
final class ItemDeletions extends Notifier<Map<String, ItemDeletion>> {
  int _epoch = 0;

  @override
  Map<String, ItemDeletion> build() {
    ref.watch(sessionProvider);
    ref.onDispose(() => _epoch++);
    return const {};
  }

  /// Deletes the item [id] from every device, unless that is under way already, and answers whether
  /// this did. The item leaves the feed by itself; one that couldn't be deleted has a
  /// [DeletionFailed], and may be tried again.
  Future<bool> delete(String id) async {
    if (state[id] is Deleting) return false;

    final epoch = _epoch;
    _show(id, const Deleting());

    try {
      await ref.read(feedProvider.notifier).delete(id);
      if (epoch != _epoch) return false;
      _show(id, null);
      return true;
    } on ApiException catch (e) {
      if (epoch == _epoch) _show(id, DeletionFailed(_message(e)));
      return false;
    }
  }

  void _show(String id, ItemDeletion? deletion) => state = {
    for (final MapEntry(:key, :value) in state.entries)
      if (key != id) key: value,
    id: ?deletion,
  };

  static String _message(ApiException e) => switch (e) {
    // The API doesn't limit deletions: refreshing the sign-in was refused
    ApiException(isRateLimited: true) =>
      'Not deleted: too many requests from this network. Try again in '
          '${describeWait(e.retryAfter ?? minRetryAfter)}.',
    ApiException(status: null) =>
      'Not deleted: Passel could not be reached. Try again.',
    _ => 'Not deleted: ${e.message}',
  };
}
