import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/files/thumbnails.dart';
import 'package:passel/providers.dart';

import 'support/fake_auth.dart' show tooManyRequests;
import 'support/fake_passel_api.dart';
import 'support/fake_pictures.dart';

/// The pictures of the image files, against a fake of the contract (docs/api/README.md,
/// "Thumbnails").
void main() {
  late FakePasselApi api;
  late ProviderContainer container;
  late FakeAsync async;
  late KeptPictures kept;

  final session = NotifierProvider<_Session, int?>(_Session.new);

  Thumbnails thumbnails() => container.read(thumbnailsProvider.notifier);

  /// The feed's first page, as after every new stream.
  void resync(List<Item> items) {
    api.stream.resync();
    async.flushMicrotasks();
    api.pendingLists.single.succeed(page(items));
    async.flushMicrotasks();
  }

  /// Runs [body] in fake time, with photos `a` to `j` in the feed and nothing listening to the
  /// pictures, as when no card is on the screen.
  void run(void Function() body, {int memoryLimit = 1000}) {
    fakeAsync((a) {
      async = a;
      api = FakePasselApi();
      kept = KeptPictures();
      container = ProviderContainer(
        observers: [kept],
        overrides: [
          passelApiProvider.overrideWithValue(api),
          sessionProvider.overrideWith((ref) => ref.watch(session)),
          thumbnailsProvider.overrideWith(
            () => Thumbnails(memoryLimit: memoryLimit),
          ),
        ],
      );
      thumbnails();
      async.flushMicrotasks();
      resync([for (final id in 'abcdefghij'.split('')) photo(id)]);

      body();

      container.dispose();
      async.flushTimers();
    });
  }

  /// Starts the session [next], or none. Riverpod tells of it in a new event.
  void signIn(int? next) {
    container.read(session.notifier).session = next;
    async.elapse(Duration.zero);
  }

  void show(String ids) {
    ids.split('').forEach(thumbnails().shown);
    async.flushMicrotasks();
  }

  void hide(String ids) {
    ids.split('').forEach(thumbnails().hidden);
    async.flushMicrotasks();
  }

  PendingThumbnail request(String id) =>
      api.thumbnails.lastWhere((t) => t.id == id);

  void succeed(String id, [int size = 10]) {
    request(id).succeed(Uint8List(size));
    async.flushMicrotasks();
  }

  void fail(String id, ApiException error) {
    request(id).fail(error);
    async.flushMicrotasks();
  }

  const none = ApiException(status: 404, message: 'Not found');
  const offline = ApiException.network('gone');

  String asked() => api.thumbnails.map((t) => t.id).join();
  String pending() => api.pendingThumbnails.join();

  group('asking', () {
    test('starts when a card is shown, once, and keeps the picture', () {
      run(() {
        expect(asked(), '');
        show('a');
        show('a');
        expect(asked(), 'a');

        succeed('a');
        expect(kept.ids, 'a');

        hide('a');
        show('a');
        expect(asked(), 'a');
      });
    });

    test('is for four at a time, the first shown first', () {
      run(() {
        show('abcdef');
        expect(pending(), 'abcd');

        succeed('b');
        expect(pending(), 'acde');
        fail('a', none);
        expect(pending(), 'cdef');
        fail('c', offline);
        succeed('d');
        expect(pending(), 'ef');
      });
    });

    test('is given up when the card leaves, for the next one', () {
      run(() {
        show('abcde');
        hide('b');
        expect(request('b').isAborted, isTrue);
        expect(pending(), 'acde');

        // Too late to be kept, or to count against it
        succeed('b');
        expect(kept.ids, '');

        hide('acd');
        show('b');
        expect(pending(), 'eb');
      });
    });

    test('that was given up, and began again, only heeds the new answer', () {
      run(() {
        show('a');
        final first = request('a');
        hide('a');
        show('a');
        expect(pending(), 'a');

        first.fail(none);
        async.flushMicrotasks();
        expect(pending(), 'a');
        succeed('a');
        expect(kept.ids, 'a');
      });
    });

    test('for cards that leave together asks for none of them', () {
      run(() {
        show('abcdefgh');
        hide('abcdefgh');
        expect(asked(), 'abcd');
        expect(pending(), '');
      });
    });
  });

  group('after a failure', () {
    test('a 404 is final while the app is open', () {
      run(() {
        show('a');
        fail('a', none);
        hide('a');
        show('a');
        thumbnails()
          ..appShown(false)
          ..appShown(true);
        async.elapse(const Duration(seconds: 40));
        expect(asked(), 'a');

        // Its item can leave the feed with the older pages, and come back
        hide('a');
        resync([photo('b')]);
        resync([photo('b'), photo('a')]);
        show('a');
        expect(asked(), 'a');

        signIn(2);
        resync([photo('a')]);
        show('a');
        expect(asked(), 'a');
      });
    });

    test('no connection or a server fault waits for the next showing', () {
      for (final error in [offline, serverError, unauthorized]) {
        run(() {
          show('a');
          fail('a', error);
          show('a');
          async.elapse(const Duration(hours: 1));
          expect(asked(), 'a', reason: '$error');

          hide('a');
          show('a');
          expect(asked(), 'aa', reason: '$error');
          succeed('a');
          expect(kept.ids, 'a');
        });
      }
    });

    test('a 429 asks again after its wait, and nothing sooner', () {
      run(() {
        show('ab');
        fail('a', tooManyRequests(7));
        succeed('b');

        // Another card, and coming back to this one, don't get round it
        show('c');
        hide('a');
        show('a');
        async.elapse(const Duration(milliseconds: 6999));
        expect(asked(), 'ab');

        async.elapse(const Duration(milliseconds: 1));
        expect(pending(), 'ca');
        succeed('a');
        expect(kept.ids, 'ab');
      });
    });

    test('several 429s wait for the longest', () {
      run(() {
        show('ab');
        fail('a', tooManyRequests(60));
        fail('b', tooManyRequests(1));

        async.elapse(const Duration(seconds: 59));
        expect(asked(), 'ab');
        async.elapse(const Duration(seconds: 1));
        expect(pending(), 'ab');
      });
    });

    test('a 429 whose card has left is asked for by nobody', () {
      run(() {
        show('a');
        fail('a', tooManyRequests(1));
        hide('a');
        async.elapse(const Duration(minutes: 1));
        expect(asked(), 'a');
      });
    });
  });

  test('leaving the app gives up what is on its way, until it is back', () {
    run(() {
      show('ab');
      fail('a', offline);
      thumbnails().appShown(false);
      async.flushMicrotasks();
      expect(request('b').isAborted, isTrue);

      show('c');
      expect(pending(), '');

      thumbnails().appShown(true);
      async.flushMicrotasks();
      expect(pending(), 'abc');
    });
  });

  group('a picture is forgotten', () {
    test('when its item is deleted here', () {
      run(() {
        show('ab');
        succeed('a');
        succeed('b');

        container.read(feedProvider.notifier).delete('a');
        async.flushMicrotasks();
        expect(kept.ids, 'ab', reason: 'not deleted yet');
        api.deleteItemRequests.single.succeed(null);
        async.flushMicrotasks();
        expect(kept.ids, 'b');
      });
    });

    test('when its item is deleted on another device', () {
      run(() {
        show('ab');
        succeed('a');
        hide('a');

        api.stream.deleted('a');
        async.flushMicrotasks();
        expect(kept.ids, '');

        // One still on its way is too
        api.stream.deleted('b');
        async.flushMicrotasks();
        expect(request('b').isAborted, isTrue);
        succeed('b');
        expect(kept.ids, '');
      });
    });

    test('when its item is gone after a reconnect', () {
      run(() {
        show('abc');
        succeed('a');
        succeed('b');
        succeed('c');

        resync([photo('a'), photo('c')]);
        expect(kept.ids, 'ac');
      });
    });

    test('when its item went with the older pages, deleted or not', () {
      run(() {
        show('ab');
        succeed('a');
        succeed('b');

        api.stream.resync();
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([photo('a')], 'more'));
        async.flushMicrotasks();
        expect(container.read(feedProvider).deletedIds, isNot(contains('b')));
        expect(kept.ids, 'a');
      });
    });

    test('when the user signs out, or another signs in', () {
      for (final next in [null, 2]) {
        run(() {
          show('ab');
          succeed('a');

          signIn(next);
          expect(kept.ids, '', reason: '$next');
          expect(request('b').isAborted, isTrue);
          succeed('b');
          expect(container.read(thumbnailsProvider), isEmpty);
          expect(kept.ids, '');
        });
      }
    });

    test('and no wait is left for the next user', () {
      run(() {
        show('a');
        fail('a', tooManyRequests(60));
        signIn(2);
        resync([photo('b')]);

        show('b');
        expect(pending(), 'b');
      });
    });
  });

  group('the memory', () {
    test('has a limit: the picture shown longest ago goes first', () {
      run(() {
        for (final id in ['a', 'b', 'c']) {
          show(id);
          succeed(id, 10);
          hide(id);
        }
        // Shown again, so b is now the oldest
        show('a');
        hide('a');

        show('d');
        succeed('d', 10);
        expect(kept.ids, 'acd');

        // It is asked for like any other
        show('b');
        expect(pending(), 'b');
      }, memoryLimit: 30);
    });

    test('keeps what is on the screen, whatever its size', () {
      run(() {
        show('abc');
        succeed('a', 20);
        succeed('b', 20);
        succeed('c', 20);
        expect(kept.ids, 'abc');

        hide('abc');
        show('d');
        succeed('d', 30);
        expect(kept.ids, 'd');
      }, memoryLimit: 30);
    });
  });
}

final class _Session extends Notifier<int?> {
  @override
  int? build() => 1;

  set session(int? value) => state = value;
}
