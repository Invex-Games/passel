import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/feed/feed_controller.dart';
import 'package:passel/feed/feed_state.dart';
import 'package:passel/providers.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/push/push_store.dart';

import 'support/fake_auth.dart' show tooManyRequests;
import 'support/fake_passel_api.dart';
import 'support/fake_push.dart';

/// The feed's state against a fake of the contract, following docs/api/README.md's "Live events"
/// and "Ordering and paging".
void main() {
  late FakePasselApi api;
  late ProviderContainer container;
  late FakeAsync async;

  FeedState feed() => container.read(feedProvider);
  FeedController controller() => container.read(feedProvider.notifier);
  List<String> ids() => feed().items.map((i) => i.id).toList();

  /// Runs [body] in fake time with a fresh feed whose stream is open.
  void run(
    void Function() body, {
    double jitter = 0,
    List<Override> overrides = const [],
  }) {
    fakeAsync((a) {
      async = a;
      api = FakePasselApi();
      container = ProviderContainer(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          randomProvider.overrideWithValue(FixedRandom(jitter)),
          ...overrides,
        ],
      );
      container.listen(feedProvider, (_, _) {});
      async.flushMicrotasks();

      body();

      container.dispose();
      async.flushMicrotasks();
    });
  }

  /// Answers the first-page fetch a resync started.
  void answerFirstPage(List<Item> items, [String? cursor]) {
    final request = api.pendingLists.single;
    expect(request.argument, isNull, reason: 'a resync fetches the first page');
    request.succeed(page(items, cursor));
    async.flushMicrotasks();
  }

  void resyncWith(List<Item> items, [String? cursor]) {
    api.stream.resync();
    async.flushMicrotasks();
    answerFirstPage(items, cursor);
  }

  group('starting and resyncing', () {
    test('opens the stream and fetches nothing until resync arrives', () {
      run(() {
        expect(api.streams, hasLength(1));
        expect(api.listRequests, isEmpty);
        expect(feed().stream, StreamStatus.live);
        expect(feed().firstPageLoaded, isFalse);

        api.stream.resync();
        async.flushMicrotasks();

        expect(api.listRequests, hasLength(1));

        answerFirstPage([note('b'), note('a')], 'cursor1');

        expect(ids(), ['b', 'a']);
        expect(feed().nextCursor, 'cursor1');
        expect(feed().firstPageLoaded, isTrue);
      });
    });

    test(
      'holds events back during the fetch and applies them in order after it',
      () {
        run(() {
          api.stream.resync();
          api.stream.created(note('c'));
          api.stream.deleted('a');
          api.stream.created(note('b', 'B, edited'));
          async.flushMicrotasks();

          expect(
            feed().items,
            isEmpty,
            reason: 'held back until the page arrives',
          );

          // The page was read before c was created and still has a
          answerFirstPage([note('b'), note('a')]);

          expect(ids(), ['c', 'b']);
          expect((feed().items[1] as NoteItem).text, 'B, edited');
        });
      },
    );

    test(
      'an item created during the fetch appears once even when the page has it',
      () {
        run(() {
          api.stream.resync();
          api.stream.created(note('c'));
          async.flushMicrotasks();

          answerFirstPage([note('c'), note('b')]);

          expect(ids(), ['c', 'b']);
        });
      },
    );

    test(
      'an item deleted during the fetch stays deleted when the page has it',
      () {
        run(() {
          api.stream.resync();
          api.stream.deleted('b');
          async.flushMicrotasks();

          answerFirstPage([note('c'), note('b')]);

          expect(ids(), ['c']);
        });
      },
    );

    test('replaces the whole list, dropping older pages', () {
      run(() {
        resyncWith([note('d')], 'c1');
        async.elapse(Duration.zero);
        controller().loadOlder();
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([note('c')], 'c2'));
        async.flushMicrotasks();
        expect(ids(), ['d', 'c']);

        resyncWith([note('e'), note('d')], 'c3');

        expect(ids(), ['e', 'd']);
        expect(feed().nextCursor, 'c3');
      });
    });

    test(
      'a second resync discards held events and abandons the first fetch',
      () {
        run(() {
          api.stream.resync();
          api.stream.created(note('x'));
          async.flushMicrotasks();
          final first = api.pendingLists.single;

          api.stream.resync();
          api.stream.created(note('y'));
          async.flushMicrotasks();
          final second = api.pendingLists.last;
          expect(api.pendingLists, hasLength(2));

          first.succeed(page([note('old')]));
          async.flushMicrotasks();
          expect(
            feed().items,
            isEmpty,
            reason: "the first fetch's result is abandoned",
          );

          second.succeed(page([note('b')]));
          async.flushMicrotasks();

          expect(ids(), [
            'y',
            'b',
          ], reason: 'x was held before the second resync');
        });
      },
    );

    test(
      'a first page refused with 429 is fetched again after its Retry-After',
      () {
        run(() {
          api.stream.resync();
          async.flushMicrotasks();
          api.pendingLists.single.fail(tooManyRequests(20));
          async.flushMicrotasks();

          async.elapse(const Duration(milliseconds: 19999));
          expect(api.listRequests, hasLength(1));
          async.elapse(const Duration(milliseconds: 1));
          expect(api.listRequests, hasLength(2));
          expect(feed().stream, StreamStatus.live);

          answerFirstPage([note('a')]);
          expect(ids(), ['a']);
        });
      },
    );

    test('retries a failed fetch with backoff, still holding events back', () {
      run(() {
        api.stream.resync();
        async.flushMicrotasks();
        api.pendingLists.single.fail(serverError);
        api.stream.created(note('c'));
        async.flushMicrotasks();

        async.elapse(const Duration(milliseconds: 999));
        expect(api.listRequests, hasLength(1));
        async.elapse(const Duration(milliseconds: 1));
        expect(api.listRequests, hasLength(2));

        api.pendingLists.single.fail(const ApiException.network('offline'));
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 2));
        expect(api.listRequests, hasLength(3));

        answerFirstPage([note('b')]);

        expect(ids(), ['c', 'b']);
      });
    });

    test('a 401 on the fetch signs out and stops', () {
      run(() {
        api.stream.resync();
        async.flushMicrotasks();
        api.pendingLists.single.fail(unauthorized);
        async.flushMicrotasks();

        expect(feed().stream, StreamStatus.signedOut);
        expect(api.stream.isCancelled, isTrue);

        async.elapse(const Duration(minutes: 5));
        expect(api.listRequests, hasLength(1));
        expect(api.streams, hasLength(1));
      });
    });

    test('a first-page fetch in flight at a sign-out is not retried', () {
      run(() {
        api.stream.resync();
        async.flushMicrotasks();

        controller().send(const OutgoingNote('Hi')).ignore();
        async.flushMicrotasks();
        api.sendRequests.single.fail(unauthorized);
        async.flushMicrotasks();
        expect(feed().stream, StreamStatus.signedOut);

        api.pendingLists.single.fail(serverError);
        async.flushMicrotasks();

        async.elapse(const Duration(minutes: 5));
        expect(api.listRequests, hasLength(1));

        controller().reconnect();
        async.flushMicrotasks();
        resyncWith([note('a')]);
        expect(ids(), ['a']);
      });
    });

    test(
      'a stream that drops during the fetch still gets the fetch applied',
      () {
        run(() {
          api.stream.resync();
          async.flushMicrotasks();
          api.stream.close();
          async.flushMicrotasks();

          answerFirstPage([note('a')]);

          expect(ids(), ['a']);
          expect(feed().stream, StreamStatus.reconnecting);

          async.elapse(FeedController.defaultRetry);
          expect(api.streams, hasLength(2));

          resyncWith([note('b'), note('a')]);
          expect(ids(), ['b', 'a']);
        });
      },
    );
  });

  group('live events', () {
    test('item-created goes on top, and replaces an item with the same id in place', () {
      run(() {
        resyncWith([note('b'), note('a')]);

        api.stream.created(note('c'));
        async.flushMicrotasks();
        expect(ids(), ['c', 'b', 'a']);

        api.stream.created(note('a', 'A again'));
        async.flushMicrotasks();
        expect(ids(), ['c', 'b', 'a']);
        expect((feed().items.last as NoteItem).text, 'A again');
      });
    });

    test('item-deleted removes the item, and an unknown id does nothing', () {
      run(() {
        resyncWith([note('b'), note('a')]);

        api.stream.deleted('b');
        api.stream.deleted('zzz');
        api.stream.deleted('b');
        async.flushMicrotasks();

        expect(ids(), ['a']);
      });
    });

    test(
      'links appear; unknown kinds, unknown events and pings are ignored',
      () {
        run(() {
          resyncWith([note('a')]);

          api.stream.event('item-created', {
            'kind': 'file',
            'id': 'f1',
            'createdAt': '2026-12-17T10:15:30.123Z',
          });
          api.stream.event('item-updated', {'id': 'a'});
          api.stream.ping();
          api.stream.event('item-created', {
            'title': null,
            'url': 'https://example.com/',
            'createdAt': '2026-12-17T10:15:30.123Z',
            'id': 'l1',
            'kind': 'link',
            'unknownProperty': 42,
          });
          api.stream.write('event: item-created\ndata: not json\n\n');
          async.flushMicrotasks();

          expect(ids(), ['l1', 'a']);
          expect(feed().items.first, isA<LinkItem>());
        });
      },
    );

    test('the list is never sorted: it keeps the order events give it', () {
      run(() {
        resyncWith([note('b')]);

        // Sent at almost the same moment, announced in the opposite order to the API's
        api.stream.created(note('d'));
        api.stream.created(note('c'));
        async.flushMicrotasks();

        expect(ids(), ['c', 'd', 'b']);
      });
    });
  });

  group('older pages', () {
    test('appends the next page, and stops at a null cursor', () {
      run(() {
        resyncWith([note('c')], 'c1');

        controller().loadOlder();
        controller().loadOlder();
        async.flushMicrotasks();
        expect(api.pendingLists, hasLength(1), reason: 'one fetch at a time');
        expect(api.pendingLists.single.argument, 'c1');
        expect(feed().loadingOlder, isTrue);

        api.pendingLists.single.succeed(page([note('b'), note('a')]));
        async.flushMicrotasks();

        expect(ids(), ['c', 'b', 'a']);
        expect(feed().hasOlder, isFalse);
        expect(feed().loadingOlder, isFalse);

        controller().loadOlder();
        async.flushMicrotasks();
        expect(api.pendingLists, isEmpty);
      });
    });

    test(
      'an item already in the list is replaced in place, not added twice',
      () {
        run(() {
          resyncWith([note('c'), note('b')], 'c1');

          controller().loadOlder();
          async.flushMicrotasks();
          api.pendingLists.single.succeed(
            page([note('b', 'B from the older page'), note('a')]),
          );
          async.flushMicrotasks();

          expect(ids(), ['c', 'b', 'a']);
          expect((feed().items[1] as NoteItem).text, 'B from the older page');
        });
      },
    );

    test('a 401 signs out, and no page is fetched until it reconnects', () {
      run(() {
        resyncWith([note('c')], 'c1');

        controller().loadOlder();
        async.flushMicrotasks();
        api.pendingLists.single.fail(unauthorized);
        async.flushMicrotasks();

        expect(feed().stream, StreamStatus.signedOut);
        expect(feed().loadingOlder, isFalse);

        controller().loadOlder();
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 5));
        expect(api.listRequests, hasLength(2));

        controller().reconnect();
        async.flushMicrotasks();
        resyncWith([note('c')], 'c1');
        controller().loadOlder();
        async.flushMicrotasks();
        expect(api.pendingLists.single.argument, 'c1');
      });
    });

    test('leaves out ids deleted while the fetch was in flight', () {
      run(() {
        resyncWith([note('c')], 'c1');

        controller().loadOlder();
        async.flushMicrotasks();
        api.stream.deleted('a');
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([note('b'), note('a')]));
        async.flushMicrotasks();

        expect(ids(), ['c', 'b']);
      });
    });

    test('leaves out an item deleted from here while it was in flight', () {
      run(() {
        resyncWith([note('c')], 'c1');

        controller().loadOlder();
        controller().delete('a');
        async.flushMicrotasks();
        api.deleteItemRequests.single.succeed(null);
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([note('b'), note('a')]));
        async.flushMicrotasks();

        expect(ids(), ['c', 'b']);
      });
    });

    test('a resync abandons the fetch in flight and discards its result', () {
      run(() {
        resyncWith([note('c')], 'c1');

        controller().loadOlder();
        async.flushMicrotasks();
        final older = api.pendingLists.single;

        api.stream.resync();
        async.flushMicrotasks();
        expect(feed().loadingOlder, isFalse);

        older.succeed(page([note('b')]));
        async.flushMicrotasks();
        answerFirstPage([note('d'), note('c')], 'c2');

        expect(ids(), ['d', 'c']);
        expect(feed().nextCursor, 'c2');
      });
    });

    test(
      'retries a server fault, then shows the failure and can be tried again',
      () {
        run(() {
          resyncWith([note('c')], 'c1');

          controller().loadOlder();
          async.flushMicrotasks();

          for (
            var attempt = 1;
            attempt <= FeedController.olderPageAttempts;
            attempt++
          ) {
            expect(api.listRequests, hasLength(1 + attempt));
            api.pendingLists.single.fail(serverError);
            async.flushMicrotasks();
            async.elapse(const Duration(seconds: 30));
          }

          expect(feed().olderError, isNotNull);
          expect(feed().loadingOlder, isFalse);
          expect(api.pendingLists, isEmpty);

          controller().loadOlder();
          async.flushMicrotasks();
          expect(feed().olderError, isNull);
          api.pendingLists.single.succeed(page([note('b')]));
          async.flushMicrotasks();
          expect(ids(), ['c', 'b']);
        });
      },
    );
  });

  group('sending', () {
    test('a send refused with 429 throws with the wait, and is never sent again on its own', () {
      run(() {
        resyncWith([note('a')]);

        final sent = controller().send(const OutgoingNote('Pick up milk'));
        Object? error;
        sent.catchError((Object e) {
          error = e;
          return note('x');
        });
        async.flushMicrotasks();
        api.sendRequests.single.fail(tooManyRequests(12));
        async.flushMicrotasks();

        expect(
          error,
          isA<ApiException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 12),
              ),
        );

        async.elapse(const Duration(minutes: 5));
        expect(api.sendRequests, hasLength(1));
        expect(ids(), ['a']);
        expect(feed().stream, StreamStatus.live);
      });
    });

    test("the response puts the item on top, and its item-created event doesn't add it twice", () {
      run(() {
        resyncWith([note('a')]);

        final sent = controller().send(const OutgoingNote('Pick up milk'));
        async.flushMicrotasks();
        expect(
          api.sendRequests.single.argument,
          const OutgoingNote('Pick up milk'),
        );

        api.sendRequests.single.succeed(note('b', 'Pick up milk'));
        async.flushMicrotasks();
        api.stream.created(note('b', 'Pick up milk'));
        async.flushMicrotasks();

        expect(ids(), ['b', 'a']);
        expect(sent, completion(isA<NoteItem>()));
      });
    });

    test('item-created first, then the response: still once', () {
      run(() {
        resyncWith([note('a')]);

        controller().send(const OutgoingNote('Hi'));
        async.flushMicrotasks();
        api.stream.created(note('b', 'Hi'));
        async.flushMicrotasks();
        api.sendRequests.single.succeed(note('b', 'Hi'));
        async.flushMicrotasks();

        expect(ids(), ['b', 'a']);
      });
    });

    test('a response for an item deleted meanwhile adds nothing', () {
      run(() {
        resyncWith([note('a')]);

        controller().send(const OutgoingNote('Hi'));
        async.flushMicrotasks();
        api.stream.created(note('b', 'Hi'));
        api.stream.deleted('b');
        async.flushMicrotasks();
        api.sendRequests.single.succeed(note('b', 'Hi'));
        async.flushMicrotasks();

        expect(ids(), ['a']);
      });
    });

    test(
      'across a resync the response adds nothing, but still reports success',
      () {
        run(() {
          resyncWith([note('a')]);

          final sent = controller().send(const OutgoingNote('Hi'));
          async.flushMicrotasks();

          // The stream drops and comes back; the item was deleted while it was down
          api.stream.close();
          async.flushMicrotasks();
          async.elapse(FeedController.defaultRetry);
          resyncWith([note('a')]);

          api.sendRequests.single.succeed(note('b', 'Hi'));
          async.flushMicrotasks();

          expect(ids(), ['a']);
          expect(sent, completion(isA<NoteItem>()));
        });
      },
    );

    test('a failed send throws and is never retried on its own', () {
      run(() {
        resyncWith([note('a')]);

        Object? error;
        controller().send(const OutgoingNote('Hi')).catchError((Object e) {
          error = e;
          return note('never');
        });
        async.flushMicrotasks();
        api.sendRequests.single.fail(serverError);
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 5));

        expect(error, isA<ApiException>());
        expect(api.sendRequests, hasLength(1));
        expect(ids(), ['a']);
      });
    });
  });

  group('deleting', () {
    /// Starts deleting [id]: the answer is null once it is done, and the error when it failed.
    ({bool Function() isOver, Object? Function() error}) delete(String id) {
      var isOver = false;
      Object? error;
      unawaited(
        controller().delete(id).then((_) => isOver = true).onError((e, _) {
          error = e;
          return isOver = true;
        }),
      );
      async.flushMicrotasks();
      return (isOver: () => isOver, error: () => error);
    }

    void answer([ApiException? error]) {
      final request = api.deleteItemRequests.last;
      error == null ? request.succeed(null) : request.fail(error);
      async.flushMicrotasks();
    }

    test('the item stays until the API confirms, then leaves with no stream '
        'to say so', () {
      run(() {
        resyncWith([note('b'), note('a')]);
        api.stream.close();
        async.flushMicrotasks();

        final deletion = delete('a');
        expect(api.deleteItemRequests.single.argument, 'a');
        expect(ids(), ['b', 'a']);
        expect(deletion.isOver(), isFalse);

        answer();
        expect(ids(), ['b']);
        expect(feed().deletedIds, {'a'});
        expect(deletion.isOver(), isTrue);
        expect(deletion.error(), isNull);
      });
    });

    test('the event first, then whatever the API answers: it is done', () {
      for (final error in [null, serverError, tooManyRequests(9)]) {
        run(() {
          resyncWith([note('b'), note('a')]);
          final deletion = delete('a');
          api.stream.deleted('a');
          async.flushMicrotasks();
          expect(ids(), ['b']);

          answer(error);
          expect(deletion.isOver(), isTrue);
          expect(deletion.error(), isNull);

          async.elapse(const Duration(seconds: 30));
          expect(api.deleteItemRequests, hasLength(1));
        });
      }
    });

    test('an item that is gone already is not asked for', () {
      run(() {
        resyncWith([note('a')]);
        api.stream.deleted('a');
        async.flushMicrotasks();

        expect(delete('a').isOver(), isTrue);
        expect(api.deleteItemRequests, isEmpty);
      });
    });

    test('during a resync it leaves at once, and the page can not bring it '
        'back', () {
      run(() {
        resyncWith([note('b'), note('a')]);
        api.stream.resync();
        async.flushMicrotasks();

        delete('a');
        answer();
        expect(ids(), ['b']);

        answerFirstPage([note('b'), note('a')]);
        expect(ids(), ['b']);
      });
    });

    test('a server fault or no answer is tried again, then fails', () {
      for (final error in [serverError, const ApiException.network('gone')]) {
        run(() {
          resyncWith([note('a')]);
          final deletion = delete('a');

          for (var i = 1; i <= FeedController.deleteAttempts; i++) {
            expect(api.deleteItemRequests, hasLength(i));
            expect(deletion.isOver(), isFalse);
            answer(error);
            async.elapse(const Duration(seconds: 30));
          }

          expect(api.deleteItemRequests, hasLength(3));
          expect(deletion.error(), same(error));
          expect(ids(), ['a']);

          final again = delete('a');
          answer();
          expect(again.error(), isNull);
          expect(ids(), isEmpty);
        });
      }
    });

    test('one that never answers is given up, and tried again', () {
      run(() {
        resyncWith([note('a')]);
        delete('a');
        async.elapse(
          FeedController.requestTimeout + const Duration(seconds: 2),
        );
        expect(api.deleteItemRequests, hasLength(2));
        answer();
        expect(ids(), isEmpty);
      });
    });

    test('a 429 or a refusal is not tried again on its own', () {
      for (final error in [
        tooManyRequests(9).asUnsent(),
        const ApiException(status: 400, message: 'No'),
      ]) {
        run(() {
          resyncWith([note('a')]);
          final deletion = delete('a');
          answer(error);
          async.elapse(const Duration(minutes: 1));

          expect(deletion.error(), same(error));
          expect(api.deleteItemRequests, hasLength(1));
          expect(ids(), ['a']);
        });
      }
    });

    test('a 401 signs out', () {
      run(() {
        resyncWith([note('a')]);
        final deletion = delete('a');
        answer(unauthorized);

        expect(deletion.error(), same(unauthorized));
        expect(feed().stream, StreamStatus.signedOut);
      });
    });
  });

  group('an item deleted while no stream was open', () {
    test('is known from a page that has one below it', () {
      run(() {
        resyncWith([note('d'), note('c'), note('b'), note('a')], 'c1');
        // b and a may only be on the next page now
        resyncWith([note('e'), note('d'), note('c')], 'c2');
        expect(feed().deletedIds, isEmpty);

        resyncWith([note('e'), note('c')], 'c3');
        expect(feed().deletedIds, {'d'});
      });
    });

    test('is known from the last page', () {
      run(() {
        resyncWith([note('b'), note('a')]);
        resyncWith([note('b')]);
        expect(feed().deletedIds, {'a'});
      });
    });

    test('is not told from the order in which two items arrived', () {
      run(() {
        // Sent from two devices at once: b is the older one, and arrived last
        resyncWith([note('z')], 'c1');
        api.stream
          ..created(note('a'))
          ..created(note('b'));
        async.flushMicrotasks();
        expect(ids(), ['b', 'a', 'z']);

        resyncWith([note('c'), note('a')], 'c2');
        expect(ids(), ['c', 'a']);
        expect(feed().deletedIds, isEmpty);

        controller().loadOlder();
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([note('b'), note('z')]));
        async.flushMicrotasks();
        expect(ids(), ['c', 'a', 'b', 'z']);
      });
    });

    test('is not told from two that arrived during a resync either', () {
      run(() {
        api.stream.resync();
        async.flushMicrotasks();
        api.stream
          ..created(note('z'))
          ..created(note('a'))
          ..created(note('b'));
        async.flushMicrotasks();
        answerFirstPage([note('z')], 'c1');
        expect(ids(), ['b', 'a', 'z']);

        resyncWith([note('c'), note('a')], 'c2');
        expect(feed().deletedIds, isEmpty);

        // z came from a page, so what the feed has above it is newer
        resyncWith([note('c'), note('a'), note('z')], 'c3');
        api.stream.created(note('d'));
        async.flushMicrotasks();
        resyncWith([note('c'), note('z')], 'c4');
        expect(feed().deletedIds, {'d', 'a'});
      });
    });

    test('is not told of one an older page has shown the place of', () {
      run(() {
        // b is older than the whole page, which took long to come
        api.stream.resync();
        async.flushMicrotasks();
        api.stream.created(note('b'));
        async.flushMicrotasks();
        answerFirstPage([note('a')], 'c1');
        expect(ids(), ['b', 'a']);

        controller().loadOlder();
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([note('b'), note('z')], 'c2'));
        async.flushMicrotasks();
        expect(ids(), ['a', 'b', 'z']);

        resyncWith([note('c'), note('a')], 'c3');
        expect(ids(), ['c', 'a']);
        expect(feed().deletedIds, isEmpty);
      });
    });

    test('comes back when an older page has it after all', () {
      run(() {
        // The API was still storing b, sent just before a, when it answered with a's page
        resyncWith([note('a')], 'c1');
        api.stream.created(note('b'));
        async.flushMicrotasks();
        resyncWith([note('c'), note('a')], 'c2');
        expect(feed().deletedIds, {'b'});

        controller().loadOlder();
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([note('b')]));
        async.flushMicrotasks();
        expect(ids(), ['c', 'a', 'b']);
        expect(feed().deletedIds, isEmpty);
      });
    });

    test('stays deleted once an event has said so too', () {
      run(() {
        resyncWith([note('b'), note('a')], 'c1');
        resyncWith([note('c'), note('a')], 'c2');
        controller().loadOlder();
        api.stream.deleted('b');
        async.flushMicrotasks();
        api.pendingLists.single.succeed(page([note('b')]));
        async.flushMicrotasks();

        expect(ids(), ['c', 'a']);
        expect(feed().deletedIds, {'b'});
      });
    });

    test('is not told from a page of nothing but new items', () {
      run(() {
        resyncWith([note('b'), note('a')], 'c1');
        resyncWith([note('d'), note('c')], 'c2');
        expect(feed().deletedIds, isEmpty);
      });
    });
  });

  group('a deleted item\'s notification', () {
    late FakeNotifications notifications;
    late MemoryDeletedItems deletedItems;

    /// As [run], on a phone that gets pushes and showed a notification for each of [present].
    void runWithPush(Set<String> present, void Function() body) {
      notifications = FakeNotifications()..present.addAll(present);
      deletedItems = MemoryDeletedItems();
      run(
        body,
        overrides: [
          pushMessagingProvider.overrideWithValue(FakePushMessaging()),
          localNotificationsProvider.overrideWithValue(notifications),
          pushStoreProvider.overrideWithValue(MemoryPushStore(device: 'd')),
          deletedItemsProvider.overrideWithValue(deletedItems),
        ],
      );
    }

    test('goes when the stream says so, in the feed or not', () {
      runWithPush({'a', 'b', 'old'}, () {
        resyncWith([note('b'), note('a')], 'c1');

        // old is further down than the feed has fetched
        api.stream
          ..deleted('a')
          ..deleted('old');
        async.flushMicrotasks();

        expect(notifications.present, {'b'});
        expect(deletedItems.ids, {'a', 'old'});
      });
    });

    test('goes when this phone\'s own deletion is done, not before', () {
      runWithPush({'a', 'b'}, () {
        resyncWith([note('b'), note('a')]);

        unawaited(controller().delete('a'));
        async.flushMicrotasks();
        expect(notifications.present, {'a', 'b'});

        api.deleteItemRequests.single.succeed(null);
        async.flushMicrotasks();
        expect(notifications.present, {'b'});
        expect(deletedItems.ids, {'a'});

        // The stream's word of the same deletion does nothing more
        api.stream.deleted('a');
        async.flushMicrotasks();
        expect(notifications.cancelled, ['a']);
      });
    });

    test('stays when the deletion fails', () {
      runWithPush({'a'}, () {
        resyncWith([note('a')]);
        unawaited(controller().delete('a').catchError((Object _) {}));
        async.flushMicrotasks();
        api.deleteItemRequests.single.fail(
          const ApiException(status: 400, message: 'No'),
        );
        async.flushMicrotasks();

        expect(notifications.present, {'a'});
        expect(deletedItems.ids, isEmpty);
      });
    });

    test('stays while the item is only presumed deleted', () {
      runWithPush({'a', 'b'}, () {
        resyncWith([note('b'), note('a')], 'c1');
        resyncWith([note('c'), note('a')], 'c2');
        expect(feed().deletedIds, {'b'});
        expect(notifications.present, {'a', 'b'});
        expect(deletedItems.ids, isEmpty);

        api.stream.deleted('b');
        async.flushMicrotasks();
        expect(notifications.present, {'a'});
        expect(deletedItems.ids, {'b'});
      });
    });

    for (final (moment, wait) in [
      ('while the API is asked', false),
      ('before it is asked again', true),
    ]) {
      test('goes when this phone asked for the deletion, and a page without '
          'the item is all that tells of it $moment', () {
        runWithPush({'a', 'b'}, () {
          resyncWith([note('b'), note('a')], 'c1');
          Object? error;
          var isOver = false;
          unawaited(
            controller()
                .delete('b')
                .then((_) => isOver = true, onError: (Object e) => error = e),
          );
          async.flushMicrotasks();

          // The API deleted it, and its answer is lost
          void lose() {
            api.deleteItemRequests.single.fail(
              const ApiException.network('gone'),
            );
            async.flushMicrotasks();
          }

          if (wait) lose();
          resyncWith([note('c'), note('a')], 'c2');
          expect(notifications.present, {'a', 'b'});
          if (!wait) lose();
          async.elapse(const Duration(seconds: 30));

          expect(isOver, isTrue, reason: '$error');
          expect(api.deleteItemRequests, hasLength(1));
          expect(notifications.present, {'a'});
          expect(deletedItems.ids, {'b'});
        });
      });
    }

    test('is not looked for without push', () {
      run(() {
        expect(container.read(itemNotificationsProvider), isNull);
        resyncWith([note('a')]);
        api.stream.deleted('a');
        async.flushMicrotasks();
        expect(feed().deletedIds, {'a'});
      });
    });
  });

  group('reconnecting', () {
    test('a 429 waits its Retry-After, past the 60-second cap, '
        'and is not a sign-out', () {
      run(() {
        api.openFailures.add(tooManyRequests(90));
        api.stream.close();
        async.flushMicrotasks();

        // The first attempt, after the 3 seconds, is refused
        async.elapse(FeedController.defaultRetry);
        expect(api.lastEventIds, hasLength(2));
        expect(feed().stream, StreamStatus.reconnecting);

        // 90 seconds, not the 6 the backoff would wait
        async.elapse(
          const Duration(seconds: 90) - const Duration(milliseconds: 1),
        );
        expect(api.lastEventIds, hasLength(2));
        async.elapse(const Duration(milliseconds: 1));
        expect(api.lastEventIds, hasLength(3));
        expect(feed().stream, StreamStatus.live);
      });
    });

    test('a 429 with jitter waits at least its Retry-After', () {
      run(jitter: 0.999, () {
        api.openFailures.add(tooManyRequests(90));
        api.stream.close();
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 4500));
        expect(api.lastEventIds, hasLength(2));

        async.elapse(const Duration(seconds: 134));
        expect(api.lastEventIds, hasLength(2));
        async.elapse(const Duration(seconds: 1));
        expect(api.lastEventIds, hasLength(3));
      });
    });

    test('a Retry-After shorter than the backoff leaves the backoff', () {
      run(() {
        api.openFailures.add(tooManyRequests(1));
        api.stream.close();
        async.flushMicrotasks();
        async.elapse(FeedController.defaultRetry);
        expect(api.lastEventIds, hasLength(2));

        async.elapse(const Duration(milliseconds: 5999));
        expect(api.lastEventIds, hasLength(2));
        async.elapse(const Duration(milliseconds: 1));
        expect(api.lastEventIds, hasLength(3));
      });
    });

    test("waits the server's retry: delay after a stream ends", () {
      run(() {
        api.stream.retry(5000);
        resyncWith([note('a')]);
        api.stream.close();
        async.flushMicrotasks();

        expect(feed().stream, StreamStatus.reconnecting);
        async.elapse(const Duration(milliseconds: 4999));
        expect(api.streams, hasLength(1));
        async.elapse(const Duration(milliseconds: 1));
        expect(api.streams, hasLength(2));
        expect(feed().stream, StreamStatus.live);
        expect(
          feed().items,
          hasLength(1),
          reason: 'the list stays until the next resync',
        );
      });
    });

    test('waits 3 seconds plus up to 50% jitter when no retry: arrived', () {
      run(jitter: 0.999, () {
        api.stream.close();
        async.flushMicrotasks();

        async.elapse(const Duration(milliseconds: 4490));
        expect(api.streams, hasLength(1));
        async.elapse(const Duration(milliseconds: 10));
        expect(api.streams, hasLength(2));
      });
    });

    test('doubles the wait after each failed attempt, up to 60 seconds, and resets once open', () {
      run(() {
        api.openFailures.addAll(List.filled(6, serverError));
        api.stream.close();
        async.flushMicrotasks();

        // 3 s after the stream ends, then 6, 12, 24 and 48 after failed attempts, then at most 60;
        // the seventh attempt opens
        final waits = [3, 6, 12, 24, 48, 60, 60];
        for (final (index, seconds) in waits.indexed) {
          async.elapse(
            Duration(seconds: seconds) - const Duration(milliseconds: 1),
          );
          expect(
            api.lastEventIds,
            hasLength(1 + index),
            reason: 'attempt ${index + 1} not yet',
          );
          async.elapse(const Duration(milliseconds: 1));
          expect(
            api.lastEventIds,
            hasLength(2 + index),
            reason: 'attempt ${index + 1}',
          );
        }

        expect(api.streams, hasLength(2));

        api.stream.close();
        async.flushMicrotasks();
        async.elapse(FeedController.defaultRetry);
        expect(
          api.streams,
          hasLength(3),
          reason: 'back to the retry delay once a stream opened',
        );
      });
    });

    test('keeps waiting 60 seconds however long the failures go on', () {
      run(() {
        api.openFailures.addAll(List.filled(500, serverError));
        api.stream.close();
        async.flushMicrotasks();

        // Let the attempts run until the shift would have overflowed a 64-bit int
        async.elapse(const Duration(hours: 2));
        expect(api.lastEventIds.length, greaterThan(64));

        // Step to just after the next attempt
        final before = api.lastEventIds.length;
        while (api.lastEventIds.length == before) {
          async.elapse(const Duration(milliseconds: 100));
        }
        final attempts = api.lastEventIds.length;

        async.elapse(const Duration(milliseconds: 59800));
        expect(
          api.lastEventIds,
          hasLength(attempts),
          reason: 'still 60 s apart',
        );
        async.elapse(const Duration(milliseconds: 200));
        expect(api.lastEventIds, hasLength(attempts + 1));
      });
    });

    test('a retry: below half a second is raised to it', () {
      run(() {
        api.stream.retry(0);
        async.flushMicrotasks();
        api.openFailures.add(serverError);
        api.stream.close();
        async.flushMicrotasks();

        async.elapse(const Duration(milliseconds: 499));
        expect(api.lastEventIds, hasLength(1));
        async.elapse(const Duration(milliseconds: 1));
        expect(api.lastEventIds, hasLength(2));

        // Failed: doubled from the floor, not from zero
        async.elapse(const Duration(milliseconds: 999));
        expect(api.lastEventIds, hasLength(2));
        async.elapse(const Duration(milliseconds: 1));
        expect(api.lastEventIds, hasLength(3));
      });
    });

    test('a stream that never answers is given up and opened again', () {
      run(() {
        final hung = Completer<Stream<List<int>>>();
        api.openOverride = () => hung.future;
        api.stream.close();
        async.flushMicrotasks();
        async.elapse(FeedController.defaultRetry);
        expect(api.lastEventIds, hasLength(2));

        api.openOverride = null;
        async.elapse(FeedController.silenceLimit);
        expect(feed().stream, StreamStatus.reconnecting);
        async.elapse(FeedController.defaultRetry * 2);
        expect(api.streams, hasLength(2));
        expect(feed().stream, StreamStatus.live);

        // The hung request opening late is closed at once
        final late = FakeEventStream();
        hung.complete(late.stream);
        async.flushMicrotasks();
        expect(late.isCancelled, isTrue);
      });
    });

    test('a resync fetch that never answers times out and is retried', () {
      run(() {
        api.stream.resync();
        async.flushMicrotasks();
        expect(api.listRequests, hasLength(1));

        async.elapse(FeedController.requestTimeout);
        async.elapse(const Duration(seconds: 1));
        expect(api.listRequests, hasLength(2));

        // The timed-out request answering late changes nothing
        api.listRequests.first.succeed(page([note('stale')]));
        api.listRequests.last.succeed(page([note('a')]));
        async.flushMicrotasks();
        expect(ids(), ['a']);
      });
    });

    test('sends the last event id when it reconnects', () {
      run(() {
        api.stream.event('item-created', toJson(note('a')), id: 'e1');
        api.stream.event('ping', <String, Object?>{}, id: 'e2');
        api.stream.close();
        async.flushMicrotasks();
        async.elapse(FeedController.defaultRetry);

        expect(api.lastEventIds, [null, 'e2']);
      });
    });

    test('keeps the last event id across a stream whose events carry none', () {
      run(() {
        api.stream.event('item-created', toJson(note('a')), id: 'e7');
        api.stream.close();
        async.flushMicrotasks();
        async.elapse(FeedController.defaultRetry);

        api.stream.ping();
        api.stream.close();
        async.flushMicrotasks();
        async.elapse(FeedController.defaultRetry);

        expect(api.lastEventIds, [null, 'e7', 'e7']);
      });
    });

    test('treats 45 seconds without a byte as a dead stream', () {
      run(() {
        resyncWith([note('a')]);

        async.elapse(const Duration(seconds: 44));
        api.stream.ping();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 44));
        expect(api.stream.isCancelled, isFalse);

        // Any bytes count, even a partial line
        api.stream.write(':');
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 44));
        expect(api.stream.isCancelled, isFalse);

        async.elapse(const Duration(seconds: 1));
        expect(api.stream.isCancelled, isTrue);
        expect(feed().stream, StreamStatus.reconnecting);

        async.elapse(FeedController.defaultRetry);
        expect(api.streams, hasLength(2));
      });
    });

    test(
      'a 401 when opening signs out, and stops until the user asks again',
      () {
        run(() {
          api.openFailures.add(unauthorized);
          api.stream.close();
          async.flushMicrotasks();
          async.elapse(FeedController.defaultRetry);

          expect(feed().stream, StreamStatus.signedOut);
          async.elapse(const Duration(minutes: 10));
          expect(api.lastEventIds, hasLength(2));

          controller().reconnect();
          async.flushMicrotasks();
          expect(api.streams, hasLength(2));
          expect(feed().stream, StreamStatus.live);
        });
      },
    );

    test('closes the stream when the feed is disposed', () {
      run(() {
        final stream = api.stream;
        container.dispose();
        async.flushMicrotasks();

        expect(stream.isCancelled, isTrue);
        container = ProviderContainer();
      });
    });
  });

  group('a push', () {
    test('opens a stream that is waiting to reconnect at once', () {
      run(() {
        api.stream.close();
        async.flushMicrotasks();
        expect(feed().stream, StreamStatus.reconnecting);
        expect(api.streams, hasLength(1));

        controller().refresh();
        async.elapse(Duration.zero);

        expect(api.streams, hasLength(2));
        expect(feed().stream, StreamStatus.live);

        // The backoff's timer was cancelled: no third stream while this one stays live
        async.elapse(FeedController.defaultRetry * 4);
        expect(api.streams, hasLength(2));
      });
    });

    test('leaves a live stream, and a signed-out feed, alone', () {
      run(() {
        controller().refresh();
        async.elapse(Duration.zero);
        expect(api.streams, hasLength(1));

        api.openFailures.add(unauthorized);
        api.stream.close();
        async.elapse(FeedController.maxReconnectDelay * 2);
        expect(feed().stream, StreamStatus.signedOut);

        final attempts = api.lastEventIds.length;
        controller().refresh();
        async.elapse(Duration.zero);
        expect(api.lastEventIds, hasLength(attempts));
      });
    });

    test('never cuts a 429\'s Retry-After short', () {
      run(() {
        api.openFailures.add(tooManyRequests(90));
        api.stream.close();
        async.flushMicrotasks();
        async.elapse(FeedController.defaultRetry);
        expect(api.lastEventIds, hasLength(2));

        controller().refresh();
        async.elapse(Duration.zero);
        expect(api.lastEventIds, hasLength(2));

        async.elapse(const Duration(seconds: 90));
        expect(api.lastEventIds, hasLength(3));
        expect(feed().stream, StreamStatus.live);
      });
    });
  });
}
