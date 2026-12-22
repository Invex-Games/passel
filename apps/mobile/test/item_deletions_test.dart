import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/feed/item_deletions.dart';
import 'package:passel/providers.dart';

import 'support/fake_auth.dart';
import 'support/fake_passel_api.dart';

/// Where each deletion the user asked for stands.
void main() {
  late FakePasselApi api;
  late ProviderContainer container;
  late FakeAsync async;
  final session = NotifierProvider<_Session, int?>(_Session.new);

  Map<String, ItemDeletion> state() => container.read(itemDeletionsProvider);
  List<String> feed() =>
      container.read(feedProvider).items.map((i) => i.id).toList();

  /// Runs [body] in fake time, with a feed that holds [items].
  void run(List<Item> items, void Function() body) {
    fakeAsync((a) {
      async = a;
      api = FakePasselApi();
      container = ProviderContainer(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          randomProvider.overrideWithValue(FixedRandom()),
          sessionProvider.overrideWith((ref) => ref.watch(session)),
        ],
      );
      container
        ..listen(feedProvider, (_, _) {})
        ..listen(itemDeletionsProvider, (_, _) {});
      async.flushMicrotasks();
      api.stream.resync();
      async.flushMicrotasks();
      api.pendingLists.single.succeed(page(items));
      async.flushMicrotasks();

      body();

      container.dispose();
      async.flushMicrotasks();
    });
  }

  /// Starts deleting [id], and tells what it answered once it has.
  bool? Function() delete(String id) {
    bool? result;
    unawaited(
      container
          .read(itemDeletionsProvider.notifier)
          .delete(id)
          .then((done) => result = done),
    );
    async.flushMicrotasks();
    return () => result;
  }

  void failEveryTry(ApiException error) {
    while (!api.deleteItemRequests.last.isAnswered) {
      api.deleteItemRequests.last.fail(error);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));
    }
  }

  test('one is under way until the API confirms, and is not started twice', () {
    run([note('b'), note('a')], () {
      final first = delete('a');
      expect(state(), {'a': isA<Deleting>()});

      final second = delete('a');
      expect(second(), isFalse);
      expect(api.deleteItemRequests, hasLength(1));

      // Another item's is its own
      delete('b');
      expect(state().keys, ['a', 'b']);
      expect(api.deleteItemRequests, hasLength(2));

      api.deleteItemRequests.first.succeed(null);
      async.flushMicrotasks();
      expect(first(), isTrue);
      expect(state().keys, ['b']);
      expect(feed(), ['b']);
    });
  });

  test('one that fails keeps the item, says why, and may be tried again', () {
    for (final (error, message) in [
      (
        const ApiException.network('Connection refused'),
        'Not deleted: Passel could not be reached. Try again.',
      ),
      (serverError, 'Not deleted: ${serverError.message}'),
      (
        tooManyRequests(90).asUnsent(),
        'Not deleted: too many requests from this network. Try again in 90 '
            'seconds.',
      ),
      (unauthorized, 'Not deleted: ${unauthorized.message}'),
    ]) {
      run([note('a')], () {
        final deletion = delete('a');
        failEveryTry(error);

        expect(deletion(), isFalse);
        expect((state()['a']! as DeletionFailed).message, message);
        expect(feed(), ['a']);

        final again = delete('a');
        expect(state()['a'], isA<Deleting>());
        api.deleteItemRequests.last.succeed(null);
        async.flushMicrotasks();
        expect(again(), isTrue);
        expect(state(), isEmpty);
        expect(feed(), isEmpty);
      });
    }
  });

  test('one that failed, and then turns out to have worked, is done', () {
    run([note('a')], () {
      delete('a');
      failEveryTry(const ApiException.network('gone'));
      expect(state()['a'], isA<DeletionFailed>());

      api.stream.deleted('a');
      async.flushMicrotasks();
      expect(feed(), isEmpty);
    });
  });

  test('one from an earlier session says nothing in the next', () {
    run([note('a')], () {
      final deletion = delete('a');
      container.read(session.notifier).session = 2;
      async.flushMicrotasks();
      expect(state(), isEmpty);

      api.deleteItemRequests.single.fail(serverError);
      async.elapse(const Duration(minutes: 1));
      expect(deletion(), isFalse);
      expect(state(), isEmpty);
      expect(api.deleteItemRequests, hasLength(1));
    });
  });
}

final class _Session extends Notifier<int?> {
  @override
  int? build() => 1;

  set session(int? value) => state = value;
}
