import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/feed/feed_state.dart';
import 'package:passel/providers.dart';
import 'package:passel/push/deleted_items.dart';
import 'package:passel/push/messaging.dart';
import 'package:passel/push/push_registration.dart';
import 'package:passel/push/push_store.dart';

import 'support/fake_passel_api.dart';
import 'support/fake_push.dart';

/// The session the test sets: null when signed out.
final class _Session extends Notifier<int?> {
  @override
  int? build() => null;

  void set(int? session) => state = session;
}

final _session = NotifierProvider<_Session, int?>(_Session.new);

/// Whether the app knows it is signed out, which the test sets: false while the session is read.
final class _SignedOut extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool signedOut) => state = signedOut;
}

final _signedOut = NotifierProvider<_SignedOut, bool>(_SignedOut.new);

/// Storage that keeps the device id it has.
final class _UnwritableStore implements PushStore {
  @override
  Future<String?> deviceId() async => 'Hq3vN8mXr2Tk7Lp4WcZ9sBd';

  @override
  Future<void> setDeviceId(String? id) async =>
      throw StateError('Keystore lost');

  @override
  Future<bool> promptAnswered() async => false;

  @override
  Future<void> setPromptAnswered() async {}
}

/// Storage whose answers and writes wait while it is [held], as the phone's may.
final class _SlowStore implements PushStore {
  _SlowStore(this.device);

  String? device;
  Completer<void>? held;

  @override
  Future<String?> deviceId() async {
    final read = device;
    await held?.future;
    return read;
  }

  @override
  Future<void> setDeviceId(String? id) async {
    await held?.future;
    device = id;
  }

  @override
  Future<bool> promptAnswered() async => false;

  @override
  Future<void> setPromptAnswered() async {}
}

/// This installation's device and its pushes, against fakes of the API and FCM, following
/// docs/api/README.md's "Devices and push".
void main() {
  late FakePasselApi api;
  late FakePushMessaging messaging;
  late FakeNotifications notifications;
  late MemoryPushStore store;
  late MemoryDeletedItems deletedItems;
  late ProviderContainer container;
  late FakeAsync async;

  const thisDevice = 'Hq3vN8mXr2Tk7Lp4WcZ9sBd';
  const item = 'x7Kp2mQ9vR4tL8wN3bZ6cHf';

  PushState push() => container.read(pushProvider);
  void signIn([int session = 1]) {
    container.read(_session.notifier).set(session);
    async.elapse(Duration.zero);
  }

  void signOut() {
    container.read(_session.notifier).set(null);
    async.elapse(Duration.zero);
  }

  void answerDescribe() {
    api.describeRequests.last.succeed(fixtureDevice());
    async.elapse(Duration.zero);
  }

  void answerToken() {
    api.pushTokenRequests.last.succeed(null);
    async.elapse(Duration.zero);
  }

  void run(
    void Function() body, {
    bool fcm = true,
    String? name = 'Pixel 8',
    bool allowed = false,
    PushStore? storage,
  }) {
    fakeAsync((a) {
      async = a;
      api = FakePasselApi();
      messaging = FakePushMessaging();
      notifications = FakeNotifications(allowed: allowed);
      store = MemoryPushStore();
      deletedItems = MemoryDeletedItems();
      container = ProviderContainer(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          randomProvider.overrideWithValue(FixedRandom()),
          sessionProvider.overrideWith((ref) => ref.watch(_session)),
          signedOutProvider.overrideWith((ref) => ref.watch(_signedOut)),
          pushMessagingProvider.overrideWithValue(
            fcm ? messaging : const NoPushMessaging(),
          ),
          localNotificationsProvider.overrideWithValue(notifications),
          pushStoreProvider.overrideWithValue(storage ?? store),
          deletedItemsProvider.overrideWithValue(deletedItems),
          deviceNamesProvider.overrideWithValue(FixedDeviceNames(name)),
        ],
      );
      container.listen(pushProvider, (_, _) {});
      async.elapse(Duration.zero);

      body();

      container.dispose();
      async.elapse(Duration.zero);
    });
  }

  group('at the start of a session', () {
    test('describes the device, keeps its id, then sets the FCM token', () {
      run(() {
        expect(api.describeRequests, isEmpty, reason: 'signed out');

        signIn();

        expect(api.describeRequests.single.argument, {
          'name': 'Pixel 8',
          'kind': 'android',
        });
        expect(api.pushTokenRequests, isEmpty);

        answerDescribe();

        expect(push().deviceId, thisDevice);
        expect(store.device, thisDevice);
        expect(api.pushTokenRequests.single.argument, 'token-1');

        answerToken();

        expect(push().registered, isTrue);
        expect(push().notificationsEnabled, isFalse);
        expect(push().showPrompt, isTrue);
      });
    });

    test('sets the token only once the device id is stored, so no push comes '
        'before it', () {
      final slow = _SlowStore(null);
      run(() {
        notifications.present.add(item);
        signIn();
        slow.held = Completer();
        answerDescribe();

        expect(push().deviceId, thisDevice);
        expect(api.pushTokenRequests, isEmpty);

        slow.held!.complete();
        slow.held = null;
        async.elapse(Duration.zero);

        expect(slow.device, thisDevice);
        expect(api.pushTokenRequests.single.argument, 'token-1');

        // From now on a push may come, and a deletion is remembered
        messaging.messages.add(fixtureDeletedPush());
        async.elapse(Duration.zero);
        expect(notifications.present, isEmpty);
        expect(deletedItems.ids, {item});
      }, storage: slow);
    });

    test('keeps the id stored by an earlier run while the API answers', () {
      run(() {
        store.device = thisDevice;
        signIn();

        expect(store.device, thisDevice);

        api.describeRequests.last.fail(serverError);
        async.elapse(Duration.zero);

        expect(store.device, thisDevice);
      });
    });

    test('names the device by its model when Android gives no name', () {
      run(() {
        signIn();
        expect(
          (api.describeRequests.single.argument! as Map)['name'],
          PushRegistration.fallbackName,
        );
      }, name: '  ');
    });

    test(
      'without the Firebase options, describes the device and nothing more',
      () {
        run(() {
          signIn();
          answerDescribe();

          expect(push().deviceId, thisDevice);
          expect(api.pushTokenRequests, isEmpty);
          expect(push().registered, isFalse);
          expect(push().showPrompt, isFalse);
        }, fcm: false);
      },
    );

    test('a 403 means no device, as under the development scheme', () {
      run(() {
        signIn(0);
        api.describeRequests.single.fail(
          const ApiException(status: 403, message: 'No device'),
        );
        async.elapse(Duration.zero);

        expect(push().noDevice, isTrue);
        expect(messaging.tokenCalls, 0);
        expect(api.pushTokenRequests, isEmpty);

        // Not tried again
        async.elapse(const Duration(hours: 1));
        expect(api.describeRequests, hasLength(1));
      });
    });

    test('no token from FCM leaves push off, and sends nothing', () {
      run(() {
        messaging.nextToken = null;
        signIn();
        answerDescribe();

        expect(api.pushTokenRequests, isEmpty);
        expect(push().registered, isFalse);

        async.elapse(const Duration(hours: 1));
        expect(api.describeRequests, hasLength(1));
      });
    });

    test('a first token that FCM gives later registers, with the prompt', () {
      run(() {
        messaging.nextToken = null;
        signIn();
        answerDescribe();
        expect(api.pushTokenRequests, isEmpty);

        messaging.rotations.add('token-2');
        async.elapse(Duration.zero);
        answerToken();

        expect(push().registered, isTrue);
        expect(push().showPrompt, isTrue);
      });
    });

    test('a failure to get the token from FCM is tried again', () {
      run(() {
        messaging.tokenError = StateError('SERVICE_NOT_AVAILABLE');
        signIn();
        answerDescribe();
        expect(api.pushTokenRequests, isEmpty);

        messaging.tokenError = null;
        async.elapse(PushRegistration.firstRetry * 2);
        answerDescribe();

        expect(api.pushTokenRequests.single.argument, 'token-1');
        answerToken();
        expect(push().registered, isTrue);
      });
    });

    test('a failure is tried again with backoff, and at once on resume', () {
      run(() {
        signIn();
        api.describeRequests.single.fail(serverError);
        async.elapse(Duration.zero);

        async.elapse(PushRegistration.firstRetry - const Duration(seconds: 1));
        expect(api.describeRequests, hasLength(1));
        async.elapse(const Duration(seconds: 1));
        expect(api.describeRequests, hasLength(2));

        api.describeRequests.last.succeed(fixtureDevice());
        async.elapse(Duration.zero);
        api.pushTokenRequests.single.fail(serverError);
        async.elapse(Duration.zero);

        // The app comes back to the foreground before the next wait is over
        container.read(pushProvider.notifier).resumed();
        async.elapse(Duration.zero);
        expect(api.describeRequests, hasLength(3));
        answerDescribe();
        answerToken();
        expect(push().registered, isTrue);

        // Nothing more is pending
        async.elapse(const Duration(hours: 1));
        expect(api.describeRequests, hasLength(3));
      });
    });

    test('a 401 is left to signing out, and not tried again', () {
      run(() {
        signIn();
        api.describeRequests.single.fail(unauthorized);
        async.elapse(Duration.zero);

        async.elapse(const Duration(hours: 1));
        expect(api.describeRequests, hasLength(1));
      });
    });
  });

  group('token rotation', () {
    test('sends each new token FCM gives', () {
      run(() {
        signIn();
        answerDescribe();
        answerToken();

        messaging.rotations.add('token-2');
        async.elapse(Duration.zero);

        expect(api.pushTokenRequests.map((r) => r.argument), [
          'token-1',
          'token-2',
        ]);
        answerToken();
        expect(push().registered, isTrue);
      });
    });

    test(
      'a rotation while the first token is sent follows it, newest last',
      () {
        run(() {
          signIn();
          answerDescribe();
          expect(api.pushTokenRequests.single.argument, 'token-1');

          // Rotated before the API answers: not sent alongside, but after
          messaging.rotations.add('token-2');
          async.elapse(Duration.zero);
          expect(api.pushTokenRequests, hasLength(1));

          answerToken();
          expect(api.pushTokenRequests.map((r) => r.argument), [
            'token-1',
            'token-2',
          ]);
          answerToken();
          expect(push().registered, isTrue);
        });
      },
    );

    test('rotations while one is sent send only the newest next', () {
      run(() {
        signIn();
        answerDescribe();
        answerToken();

        messaging.rotations.add('token-2');
        async.elapse(Duration.zero);
        messaging.rotations.add('token-3');
        messaging.rotations.add('token-4');
        async.elapse(Duration.zero);
        expect(api.pushTokenRequests, hasLength(2));

        answerToken();
        expect(api.pushTokenRequests.map((r) => r.argument), [
          'token-1',
          'token-2',
          'token-4',
        ]);
        answerToken();
        async.elapse(Duration.zero);
        expect(api.pushTokenRequests, hasLength(3));
      });
    });

    test('a rotation that fails registers again later', () {
      run(() {
        signIn();
        answerDescribe();
        answerToken();

        messaging.nextToken = 'token-2';
        messaging.rotations.add('token-2');
        async.elapse(Duration.zero);
        api.pushTokenRequests.last.fail(serverError);
        async.elapse(Duration.zero);

        async.elapse(PushRegistration.firstRetry * 2);
        answerDescribe();
        expect(api.pushTokenRequests.last.argument, 'token-2');
      });
    });

    test('a rotation after the session ended is not sent', () {
      run(() {
        signIn();
        answerDescribe();
        answerToken();
        signOut();

        messaging.rotations.add('token-2');
        async.elapse(Duration.zero);

        expect(api.pushTokenRequests, hasLength(1));
      });
    });
  });

  group('at the end of a session', () {
    test('forgets the device id at once, and deletes the FCM token', () {
      run(() {
        signIn();
        answerDescribe();
        answerToken();

        signOut();

        expect(store.device, isNull);
        expect(messaging.deletes, 1);
        expect(push().deviceId, isNull);
        expect(push().registered, isFalse);
      });
    });

    test('forgets which items it was told are deleted', () {
      run(() {
        signIn();
        answerDescribe();
        deletedItems.ids.add(item);

        signOut();

        expect(deletedItems.ids, isEmpty);
      });
    });

    test('forgets them even when the device id cannot be deleted', () {
      run(() {
        signIn();
        answerDescribe();
        deletedItems.ids.add(item);

        signOut();

        expect(deletedItems.ids, isEmpty);
      }, storage: _UnwritableStore());
    });

    test('forgets them when another session follows at once', () {
      run(() {
        signIn(1);
        answerDescribe();
        deletedItems.ids.add(item);

        signIn(2);

        expect(deletedItems.ids, isEmpty);
      });
    });

    test('an app that starts signed out forgets what an earlier run left', () {
      run(() {
        store.device = thisDevice;
        deletedItems.ids.add(item);

        container.read(_signedOut.notifier).set(true);
        async.elapse(Duration.zero);

        expect(store.device, isNull);
        expect(deletedItems.ids, isEmpty);
      });
    });

    test('a session kept from an earlier run keeps them', () {
      run(() {
        store.device = thisDevice;
        deletedItems.ids.add(item);

        signIn();
        answerDescribe();
        answerToken();

        expect(deletedItems.ids, {item});
      });
    });

    test('a late answer from the ended session changes nothing', () {
      run(() {
        signIn();
        signOut();

        answerDescribe();

        expect(store.device, isNull);
        expect(push().deviceId, isNull);
        expect(api.pushTokenRequests, isEmpty);
      });
    });

    test('the next session registers its own device and token', () {
      run(() {
        signIn(1);
        answerDescribe();
        answerToken();
        signOut();

        messaging.nextToken = 'token-2';
        signIn(2);
        api.describeRequests.last.succeed(fixtureDevices().first);
        async.elapse(Duration.zero);

        expect(store.device, 'Mz8kQ2wTn5Rb7Yc3VdL9pXf');
        expect(api.pushTokenRequests.last.argument, 'token-2');
      });
    });
  });

  group('a push in the foreground', () {
    test('for this device makes a feed that is waiting reconnect now', () {
      run(() {
        container.listen(feedProvider, (_, _) {});
        api.openFailures.add(serverError);
        signIn();
        answerDescribe();
        answerToken();

        expect(container.read(feedProvider).stream, isNot(StreamStatus.live));
        expect(api.lastEventIds, hasLength(1));

        messaging.messages.add(fixturePush());
        async.elapse(Duration.zero);

        expect(api.lastEventIds, hasLength(2));
        expect(container.read(feedProvider).stream, StreamStatus.live);
      });
    });

    test('that an item was deleted does too', () {
      run(() {
        container.listen(feedProvider, (_, _) {});
        api.openFailures.add(serverError);
        signIn();
        answerDescribe();
        expect(container.read(feedProvider).stream, isNot(StreamStatus.live));

        messaging.messages.add(fixtureDeletedPush());
        async.elapse(Duration.zero);

        expect(container.read(feedProvider).stream, StreamStatus.live);
      });
    });

    test('that an item was deleted takes its notification away', () {
      run(() {
        notifications.present.addAll({item, 'other'});
        signIn();
        answerDescribe();

        messaging.messages.add(fixtureDeletedPush());
        async.elapse(Duration.zero);

        expect(notifications.present, {'other'});
        expect(deletedItems.ids, {item});
      });
    });

    test('is heard before the device has described itself', () {
      run(() {
        // Shown in an earlier run
        store.device = thisDevice;
        notifications.present.add(item);
        signIn();
        expect(api.describeRequests.single.isAnswered, isFalse);

        messaging.messages.add(fixtureDeletedPush());
        async.elapse(Duration.zero);

        expect(notifications.present, isEmpty);
        expect(deletedItems.ids, {item});
      });
    });

    test('is heard while the stored session is still being read', () {
      run(() {
        store.device = thisDevice;
        notifications.present.add(item);

        messaging.messages.add(fixtureDeletedPush());
        async.elapse(Duration.zero);

        expect(notifications.present, isEmpty);
        expect(api.lastEventIds, isEmpty, reason: 'no feed without a session');
      });
    });

    group('whose device is slow to be read', () {
      late _SlowStore slow;

      setUp(() => slow = _SlowStore(thisDevice));

      void hold() => slow.held = Completer();

      void release() {
        slow.held!.complete();
        slow.held = null;
        async.elapse(Duration.zero);
      }

      void receive() {
        messaging.messages.add(fixtureDeletedPush());
        async.elapse(Duration.zero);
      }

      /// The push was the ended session's: nothing of it reaches the one after.
      void expectDropped() {
        expect(notifications.present, {item});
        expect(deletedItems.ids, isEmpty);
        expect(api.lastEventIds, hasLength(2), reason: 'one for each session');
      }

      test('is dropped when its session ends meanwhile', () {
        run(() {
          container.listen(feedProvider, (_, _) {});
          api.openFailures.addAll([serverError, serverError]);
          notifications.present.add(item);
          signIn(1);

          hold();
          receive();
          signIn(2);
          release();

          expectDropped();
        }, storage: slow);
      });

      test('is dropped when it comes before the ended session\'s device is '
          'forgotten', () {
        run(() {
          container.listen(feedProvider, (_, _) {});
          api.openFailures.addAll([serverError, serverError]);
          notifications.present.add(item);
          signIn(1);

          hold();
          signOut();
          receive();
          signIn(2);
          release();

          expectDropped();
        }, storage: slow);
      });

      test('is heard when the stored session is restored meanwhile', () {
        run(() {
          notifications.present.add(item);

          hold();
          receive();
          signIn();
          release();

          expect(notifications.present, isEmpty);
          expect(deletedItems.ids, {item});
        }, storage: slow);
      });
    });

    test('that an item was deleted is dropped for another device', () {
      run(() {
        notifications.present.add(item);
        signIn();
        answerDescribe();

        messaging.messages.add({
          ...fixtureDeletedPush(),
          'deviceId': 'Mz8kQ2wTn5Rb7Yc3VdL9pXf',
        });
        async.elapse(Duration.zero);
        signOut();
        messaging.messages.add(fixtureDeletedPush());
        async.elapse(Duration.zero);

        expect(notifications.present, {item});
        expect(deletedItems.ids, isEmpty);
      });
    });

    test('for another device is dropped', () {
      run(() {
        container.listen(feedProvider, (_, _) {});
        api.openFailures.add(serverError);
        signIn();
        answerDescribe();

        messaging.messages.add({
          ...fixturePush(),
          'deviceId': 'Mz8kQ2wTn5Rb7Yc3VdL9pXf',
        });
        async.elapse(Duration.zero);

        expect(api.lastEventIds, hasLength(1));
        expect(container.read(feedProvider).stream, isNot(StreamStatus.live));
      });
    });
  });

  group('the notification permission', () {
    test('is asked for from the prompt, which is answered either way', () {
      run(() {
        notifications.grant = false;
        signIn();
        answerDescribe();
        answerToken();
        expect(push().showPrompt, isTrue);

        container.read(pushProvider.notifier).requestNotifications();
        async.elapse(Duration.zero);

        expect(notifications.requests, 1);
        expect(push().notificationsEnabled, isFalse);
        expect(push().showPrompt, isFalse);
        expect(store.answered, isTrue);
      });
    });

    test('granted but switched off in Android\'s settings is off', () {
      run(() {
        notifications
          ..allowed = true
          ..switchedOff = true;
        signIn();
        answerDescribe();
        answerToken();
        expect(push().notificationsEnabled, isFalse);

        late bool enabled;
        container
            .read(pushProvider.notifier)
            .requestNotifications()
            .then((value) => enabled = value);
        async.elapse(Duration.zero);

        expect(enabled, isFalse);
        expect(push().notificationsEnabled, isFalse);
      });
    });

    test('a prompt answered in an earlier run is not shown', () {
      run(() {
        store.answered = true;
        signIn();
        answerDescribe();
        answerToken();

        expect(push().showPrompt, isFalse);
      });
    });

    test('is read again on resume', () {
      run(() {
        signIn();
        answerDescribe();
        answerToken();
        expect(push().notificationsEnabled, isFalse);

        // Turned on in Android's settings
        notifications.allowed = true;
        container.read(pushProvider.notifier).resumed();
        async.elapse(Duration.zero);

        expect(push().notificationsEnabled, isTrue);
        expect(push().showPrompt, isFalse);
      });
    });

    test('when on already, there is no prompt', () {
      run(() {
        signIn();
        answerDescribe();
        answerToken();

        expect(push().showPrompt, isFalse);
      }, allowed: true);
    });
  });
}
