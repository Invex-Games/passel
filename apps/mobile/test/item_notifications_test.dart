import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/push/item_notifications.dart';
import 'package:passel/push/notifications.dart';
import 'package:passel/push/push_message.dart';
import 'package:passel/push/push_store.dart';

import 'support/fake_push.dart';

const _device = 'Hq3vN8mXr2Tk7Lp4WcZ9sBd';
const _push = ItemCreatedPush(itemId: 'a', kind: 'note', deviceId: _device);

/// Showing a new item's notification and taking a deleted one's away, in both orders and with the two
/// isolates doing so at once.
void main() {
  late MemoryPushStore store;
  late MemoryDeletedItems deletedItems;
  late FakeNotifications notifications;

  setUp(() {
    store = MemoryPushStore(device: _device);
    deletedItems = MemoryDeletedItems();
    notifications = FakeNotifications();
  });

  /// One isolate's, over the storage and the notifications they share. Each step of its work waits
  /// for [turn].
  ItemNotifications isolate([
    Future<void> Function()? turn,
    void Function(String itemId)? onShown,
  ]) {
    final wait = turn ?? () async {};
    return ItemNotifications(
      store: _SteppedStore(store, wait),
      deletedItems: _SteppedDeletedItems(deletedItems, wait),
      notifications: _SteppedNotifications(notifications, wait),
      onShown: onShown,
    );
  }

  test('a deletion takes the notification away, and only that one', () async {
    final items = isolate();
    await items.itemCreated(_push);
    await items.itemCreated(
      const ItemCreatedPush(itemId: 'b', kind: 'file', deviceId: _device),
    );

    await items.itemDeleted('a');

    expect(notifications.present, {'b'});
  });

  test('a deletion that comes first leaves nothing to show', () async {
    await isolate().itemDeleted('a');
    await isolate().itemCreated(_push);

    expect(notifications.shown, isEmpty);
  });

  test('however the two isolates fall, no notification is left', () async {
    var schedules = 0;
    var shown = 0;

    await _everySchedule(
      (turns) => [
        isolate(turns[0]).itemCreated(_push),
        isolate(turns[1]).itemDeleted('a'),
      ],
      before: () {
        deletedItems.ids.clear();
        notifications.present.clear();
        notifications.shown.clear();
      },
      after: (schedule) {
        schedules++;
        if (notifications.shown.isNotEmpty) shown++;
        expect(notifications.present, isEmpty, reason: '$schedule');
        expect(deletedItems.ids, {'a'}, reason: '$schedule');
      },
    );

    // Both kinds were tried: those that showed it for a moment, and those that never did
    expect(schedules, greaterThan(20));
    expect(shown, inExclusiveRange(0, schedules));
  });

  test('however a deletion falls at a session\'s end, no id is left', () async {
    await _everySchedule(
      (turns) => [
        isolate(turns[0]).itemDeleted('a'),
        // As PushRegistration ends a session: the device, then the list
        () async {
          await turns[1]();
          store.device = null;
          await turns[1]();
          deletedItems.ids.clear();
        }(),
      ],
      before: () {
        store.device = _device;
        deletedItems.ids.clear();
      },
      after: (schedule) =>
          expect(deletedItems.ids, isEmpty, reason: '$schedule'),
    );
  });

  test('with no device stored, nothing is remembered', () async {
    store.device = null;
    notifications.present.add('a');

    await isolate().itemDeleted('a');

    expect(deletedItems.ids, isEmpty);
    expect(notifications.present, isEmpty);
  });

  group('when the list cannot be used', () {
    ItemNotifications broken() => ItemNotifications(
      store: store,
      deletedItems: _BrokenDeletedItems(),
      notifications: notifications,
    );

    test('a deletion still takes the notification away', () async {
      await isolate().itemCreated(_push);
      await broken().itemDeleted('a');

      expect(notifications.present, isEmpty);
    });

    test('a new item still shows', () async {
      await broken().itemCreated(_push);

      expect(notifications.present, {'a'});
    });
  });

  test('a notification that cannot be taken away is no error', () async {
    notifications.cancelError = StateError('No notifications');

    await isolate().itemDeleted('a');
    await isolate().appOpened();
    await isolate().shownWhileOpen('a');

    expect(deletedItems.ids, {'a'});
  });

  group('opening the app', () {
    test('takes every notification away, and forgets no deletion', () async {
      await isolate().itemDeleted('gone');
      for (final id in ['a', 'b']) {
        await isolate().itemCreated(
          ItemCreatedPush(itemId: id, kind: 'note', deviceId: _device),
        );
      }

      await isolate().appOpened();
      expect(notifications.present, isEmpty);

      await isolate().itemCreated(
        const ItemCreatedPush(itemId: 'gone', kind: 'note', deviceId: _device),
      );
      expect(notifications.present, isEmpty);
    });

    test('leaves none that the other isolate was about to show', () async {
      var schedules = 0;
      var heardOpen = 0;

      // Whether the app is in front, which the main isolate knows by itself
      var isOpen = false;

      await _everySchedule(
        (turns) {
          final background = turns[0];
          final main = isolate(turns[1]);
          final heard = <String>[];

          return [
            () async {
              await isolate(background, heard.add).itemCreated(_push);

              // The word is on its way for a while
              await background();
              if (isOpen) {
                heardOpen++;
                for (final id in heard) {
                  await isolate(background).shownWhileOpen(id);
                }
              }
            }(),
            () async {
              await turns[1]();
              isOpen = true;
              await main.appOpened();
            }(),
          ];
        },
        before: () {
          isOpen = false;
          notifications.present.clear();
          notifications.shown.clear();
        },
        after: (schedule) {
          schedules++;
          expect(notifications.shown, [_push], reason: '$schedule');
          expect(notifications.present, isEmpty, reason: '$schedule');
        },
      );

      // Both kinds were tried: the word that finds the app open, and the one that comes before
      expect(schedules, greaterThan(20));
      expect(heardOpen, inExclusiveRange(0, schedules));
    });

    test('hears only of what was shown', () async {
      final heard = <String>[];
      await isolate(null, heard.add).itemDeleted('gone');
      await isolate(null, heard.add).itemCreated(
        const ItemCreatedPush(itemId: 'gone', kind: 'note', deviceId: _device),
      );
      expect(heard, isEmpty);

      await isolate(null, heard.add).itemCreated(_push);
      expect(heard, ['a']);
    });
  });
}

/// Runs the two tasks [start] begins under every order their steps can take, one step at a time. A
/// task's step begins with a call of its `turn`, and goes on until its next one.
Future<void> _everySchedule(
  List<Future<void>> Function(List<Future<void> Function()> turns) start, {
  required void Function() before,
  required void Function(List<int> schedule) after,
}) async {
  // The choices still to follow, and those made past them, which are always the first task
  List<int>? next = [];

  while (next != null) {
    before();
    final waiting = <Completer<void>?>[null, null];
    final done = [false, false];
    final schedule = <int>[];
    final choices = <int>[]; // how many tasks could have gone

    final tasks = start([
      for (var i = 0; i < 2; i++) () => (waiting[i] = Completer<void>()).future,
    ]);
    for (final (i, task) in tasks.indexed) {
      unawaited(task.whenComplete(() => done[i] = true));
    }

    while (true) {
      // Until both wait for a turn or are done
      await Future<void>.delayed(Duration.zero);
      final ready = [
        for (var i = 0; i < 2; i++)
          if (!done[i] && waiting[i] != null) i,
      ];
      if (ready.isEmpty) break;

      final step = schedule.length;
      final pick = step < next.length ? next[step] : 0;
      choices.add(ready.length);
      schedule.add(pick);

      final turn = waiting[ready[pick]]!;
      waiting[ready[pick]] = null;
      turn.complete();
    }

    expect(done, [true, true]);
    after(schedule);

    // The next schedule: the last step that had another choice takes it
    var last = schedule.length - 1;
    while (last >= 0 && schedule[last] + 1 >= choices[last]) {
      last--;
    }
    next = last < 0 ? null : [...schedule.take(last), schedule[last] + 1];
  }
}

final class _SteppedStore implements PushStore {
  _SteppedStore(this._store, this._turn);

  final PushStore _store;
  final Future<void> Function() _turn;

  @override
  Future<String?> deviceId() async {
    await _turn();
    return _store.deviceId();
  }

  @override
  Future<void> setDeviceId(String? id) => throw UnimplementedError();

  @override
  Future<bool> promptAnswered() => throw UnimplementedError();

  @override
  Future<void> setPromptAnswered() => throw UnimplementedError();
}

final class _SteppedDeletedItems implements DeletedItems {
  _SteppedDeletedItems(this._items, this._turn);

  final DeletedItems _items;
  final Future<void> Function() _turn;

  @override
  Future<void> add(String id) async {
    await _turn();
    await _items.add(id);
  }

  @override
  Future<bool> contains(String id) async {
    await _turn();
    return _items.contains(id);
  }

  @override
  Future<void> remove(String id) async {
    await _turn();
    await _items.remove(id);
  }

  @override
  Future<void> clear() => throw UnimplementedError();
}

final class _SteppedNotifications implements LocalNotifications {
  _SteppedNotifications(this._shared, this._turn);

  final FakeNotifications _shared;
  final Future<void> Function() _turn;

  @override
  Future<void> show(ItemCreatedPush push) async {
    await _turn();
    await _shared.show(push);
  }

  @override
  Future<void> cancel(String itemId) async {
    await _turn();
    await _shared.cancel(itemId);
  }

  // As the platform's does it: it looks for them, and then takes away the ones it found
  @override
  Future<void> clear() async {
    await _turn();
    final found = {..._shared.present};
    for (final itemId in found) {
      await _turn();
      await _shared.cancel(itemId);
    }
    if (_shared.cancelError case final error?) throw error;
  }

  @override
  Future<bool> enabled() => throw UnimplementedError();

  @override
  Future<bool> requestPermission() => throw UnimplementedError();

  @override
  Stream<void> get opened => throw UnimplementedError();
}

final class _BrokenDeletedItems implements DeletedItems {
  @override
  Future<void> add(String id) async => throw StateError('Disk full');

  @override
  Future<bool> contains(String id) async => throw StateError('Disk gone');

  @override
  Future<void> remove(String id) async => throw StateError('Disk gone');

  @override
  Future<void> clear() async => throw StateError('Disk gone');
}
