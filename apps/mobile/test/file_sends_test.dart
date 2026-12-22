import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/api/uploads.dart';
import 'package:passel/files/file_sends.dart';
import 'package:passel/files/phone_files.dart';
import 'package:passel/providers.dart';

import 'support/fake_auth.dart';
import 'support/fake_files.dart';
import 'support/fake_passel_api.dart';

/// Sending files, against a fake of the contract (docs/api/README.md, "Files").
void main() {
  late FakePasselApi api;
  late FakePhoneFiles phone;
  late ProviderContainer container;
  late FakeAsync async;
  late FakeClock clock;
  late DateTime now;

  FileSends sends() => container.read(fileSendsProvider.notifier);
  FileSendsState state() => container.read(fileSendsProvider);
  SendStatus status([int index = 0]) => state().files[index].status;
  SendFailed failed([int index = 0]) => status(index) as SendFailed;
  List<String> names() => state().files.map((f) => f.file.name).toList();
  List<String> feed() =>
      container.read(feedProvider).items.map((i) => i.id).toList();

  /// Lets everything already answered run.
  void flush() => async.flushMicrotasks();

  /// Moves both clocks and the timers on.
  void pass(Duration time) {
    clock.now += time;
    now = now.add(time);
    async.elapse(time);
  }

  /// Runs [body] in fake time, with a feed that holds [items].
  void run(void Function() body, {List<Item>? items = const []}) {
    fakeAsync((a) {
      async = a;
      api = FakePasselApi();
      phone = FakePhoneFiles();
      clock = FakeClock();
      now = DateTime.utc(2026, 12, 22, 12);
      container = ProviderContainer(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          phoneFilesProvider.overrideWithValue(phone),
          monotonicClockProvider.overrideWithValue(clock.call),
          wallClockProvider.overrideWithValue(() => now),
          randomProvider.overrideWithValue(FixedRandom()),
        ],
      );
      container
        ..listen(feedProvider, (_, _) {})
        ..listen(fileSendsProvider, (_, _) {});
      flush();
      if (items != null) {
        api.stream.resync();
        flush();
        api.pendingLists.single.succeed(page(items));
        flush();
      }

      body();

      container.dispose();
      flush();
    });
  }

  void add(List<LocalFile> files) {
    sends().add(files);
    flush();
  }

  /// Answers the upload going now.
  void uploaded([String id = 'u1', int size = 1000]) {
    api.uploads.last.succeed(
      Upload(id: id, size: size, mediaType: 'application/pdf'),
    );
    flush();
  }

  void uploadFails(Exception e) {
    api.uploads.last.fail(e);
    flush();
  }

  /// Answers the send going now.
  void sent(String id, String name, {int size = 1000}) {
    api.sendRequests.last.succeed(file(id, name: name, size: size));
    flush();
  }

  void sendFails(ApiException e) {
    api.sendRequests.last.fail(e);
    flush();
  }

  const lost = ApiException.network('gone');
  final uploadGone = ApiException.fromResponse(
    400,
    '{"title":"Invalid","errors":{"uploadId":["No such upload."]}}',
  );

  group('one file', () {
    test('is uploaded, then sent, and is in the feed', () {
      run(() {
        add([localFile('menu.pdf')]);

        expect((status() as SendUploading).progress, 0);
        expect(
          (api.uploads.single.source as FakeSource).file!.name,
          'menu.pdf',
        );

        api.uploads.single.sent(250);
        expect((status() as SendUploading).progress, 0.25);
        expect(state().isBusy, isTrue);

        uploaded();
        expect(status(), isA<SendFinishing>());
        expect(
          api.sendRequests.single.argument,
          const OutgoingFile(uploadId: 'u1', name: 'menu.pdf'),
        );

        sent('f1', 'menu.pdf');
        expect(state().files, isEmpty);
        expect(state().sent, 1);
        expect(state().isBusy, isFalse);
        expect(feed(), ['f1']);
      });
    });

    test('of an unknown size has no share done', () {
      run(() {
        add([localFile('menu.pdf', size: null)]);
        api.uploads.single.sent(250);

        final uploading = status() as SendUploading;
        expect(uploading.sent, 250);
        expect(uploading.progress, isNull);
      });
    });
  });

  test('several go one after another, in order', () {
    run(() {
      add([localFile('a'), localFile('b')]);
      add([localFile('c')]);

      expect(api.uploads, hasLength(1));
      expect(status(1), isA<SendWaiting>());

      uploaded('u1');
      expect(api.uploads, hasLength(1), reason: 'the first is not sent yet');
      sent('f1', 'a');

      expect(api.uploads, hasLength(2));
      expect(names(), ['b', 'c']);
      uploaded('u2');
      sent('f2', 'b');
      uploaded('u3');
      sent('f3', 'c');

      expect(state().files, isEmpty);
      expect(state().sent, 3);
      expect(feed(), ['f3', 'f2', 'f1']);

      // The count is of this run, not of all
      add([localFile('d')]);
      expect(state().sent, 0);
    });
  });

  group('cancelling', () {
    test('gives the upload up, and the next one goes', () {
      run(() {
        add([localFile('a'), localFile('b')]);

        sends().remove(state().files.first.id);
        flush();

        expect(api.uploads.first.isAborted, isTrue);
        expect(names(), ['b']);

        // The request ends as a broken one, which nobody hears of
        api.uploads.first.fail(lost);
        flush();
        expect(names(), ['b']);
        expect(status(), isA<SendUploading>());
        expect(api.uploads, hasLength(2));
      });
    });

    test('an upload that finished all the same is not sent', () {
      run(() {
        add([localFile('a')]);
        sends().remove(state().files.single.id);
        uploaded();

        expect(api.sendRequests, isEmpty);
        expect(state().files, isEmpty);
        expect(state().sent, 0);
      });
    });

    test('is too late once the item is being sent', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sends().remove(state().files.single.id);

        expect(status(), isA<SendFinishing>());
      });
    });

    test('the files that wait leaves the one going', () {
      run(() {
        add([localFile('a'), localFile('b'), localFile('c')]);
        sends().removeWaiting();

        expect(names(), ['a']);
        expect(status(), isA<SendUploading>());
      });
    });
  });

  group('a failed upload', () {
    test('starts again from the beginning, only when the user says so', () {
      run(() {
        add([localFile('a')]);
        api.uploads.single.sent(900);
        uploadFails(lost);

        expect(failed().message, contains('the connection to Passel broke'));
        expect(failed().retry, SendRetry.startAgain);
        expect(state().isBusy, isFalse);
        pass(const Duration(minutes: 5));
        expect(api.uploads, hasLength(1));

        sends().retry(state().files.single.id);
        flush();

        expect(api.uploads, hasLength(2));
        expect((status() as SendUploading).sent, 0);
        uploaded();
        sent('f1', 'a');
        expect(feed(), ['f1']);
      });
    });

    test('each refusal has its own words', () {
      ApiException problem(int status, String name) =>
          ApiException.fromResponse(status, fixture('problems/$name.json'));

      for (final (error, words, retry) in [
        (problem(413, 'file-too-large'), 'over 100 MB', SendRetry.none),
        (
          problem(409, 'storage-full'),
          'your 1 GB of files is full. Delete files to make room',
          SendRetry.startAgain,
        ),
        (
          problem(507, 'server-storage-full'),
          "Passel's server has no room",
          SendRetry.startAgain,
        ),
        (
          tooManyRequests(17),
          'more than 60 files in a minute. Try again in 17 seconds.',
          SendRetry.startAgain,
        ),
        (
          ApiException.fromResponse(408, ''),
          'stood still for too long',
          SendRetry.startAgain,
        ),
        (const FileTooLargeException(), 'over 100 MB', SendRetry.none),
        (
          const FileChangedException(),
          'the file changed',
          SendRetry.startAgain,
        ),
        (
          const PhoneFileException(PhoneFileProblem.unreadable),
          "can't read this file any more",
          SendRetry.startAgain,
        ),
      ]) {
        run(() {
          add([localFile('a')]);
          uploadFails(error);

          expect(failed().message, contains(words));
          expect(failed().retry, retry);
          expect(api.sendRequests, isEmpty);
        });
      }
    });

    test('a full account right after a broken upload says to wait', () {
      run(() {
        final full = ApiException.fromResponse(
          409,
          fixture('problems/storage-full.json'),
        );
        add([localFile('a')]);
        uploadFails(lost);
        sends().retry(state().files.single.id);
        flush();
        uploadFails(full);

        expect(failed().message, contains('wait two minutes'));

        // Only the upload just before it can still count
        sends().retry(state().files.single.id);
        flush();
        uploadFails(full);
        expect(failed().message, isNot(contains('wait two minutes')));
      });
    });

    test('a sign-in the network was refused for says so', () {
      run(() {
        add([localFile('a')]);
        uploadFails(tooManyRequests(20).asUnsent());

        expect(
          failed().message,
          contains('too many requests from this network. Try again in 20'),
        );
      });
    });
  });

  test('an error nobody foresaw fails the file, and the next one goes', () {
    run(() {
      add([localFile('a'), localFile('b')]);
      uploadFails(const FormatException('surprise'));

      expect(failed().message, contains('something went wrong'));
      expect(failed().retry, SendRetry.startAgain);
      expect(status(1), isA<SendUploading>());

      uploaded();
      api.sendRequests.last.fail(const FormatException('surprise'));
      flush();
      expect(failed(1).message, contains('may have arrived'));
      expect(failed(1).retry, SendRetry.sendAgain);
      expect(state().isBusy, isFalse);

      add([localFile('c')]);
      expect(status(2), isA<SendUploading>());
    });
  });

  group('the files behind a failed one', () {
    test('go on when only that one is at fault', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        uploadFails(const PhoneFileException(PhoneFileProblem.unreadable));

        expect(names(), ['a', 'b']);
        expect(status(0), isA<SendFailed>());
        expect(status(1), isA<SendUploading>());
      });
    });

    test('fail with it, untried, when they would meet the same', () {
      for (final error in [
        lost,
        tooManyRequests(17),
        ApiException.fromResponse(
          507,
          fixture('problems/server-storage-full.json'),
        ),
        ApiException.fromResponse(503, ''),
      ]) {
        run(() {
          add([localFile('a'), localFile('b'), localFile('c')]);
          uploadFails(error);

          expect(api.uploads, hasLength(1));
          expect(
            state().files.map((f) => f.status),
            everyElement(isA<SendFailed>()),
          );
          expect(failed(2).retry, SendRetry.startAgain);
        });
      }
    });

    test('all go again at once, in order', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        uploadFails(lost);
        sends().retryAll();
        flush();

        expect(names(), ['a', 'b']);
        expect(status(0), isA<SendUploading>());
        expect(status(1), isA<SendWaiting>());
      });
    });
  });

  group('a send that failed after its upload', () {
    test('goes again alone when it was refused', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(tooManyRequests(9));

        expect(
          failed().message,
          contains('more than 60 sends in a minute. Try again in 9 seconds.'),
        );
        expect(failed().retry, SendRetry.sendAgain);

        sends().retry(state().files.single.id);
        flush();
        expect(api.uploads, hasLength(1), reason: 'the upload is still there');
        expect(api.sendRequests.last.argument, api.sendRequests.first.argument);
        sent('f1', 'a');
        expect(feed(), ['f1']);
      });
    });

    test('and never answered may have arrived, and says so', () {
      for (final error in [lost, ApiException.fromResponse(502, '')]) {
        run(() {
          add([localFile('a'), localFile('b')]);
          uploaded();
          sendFails(error);

          expect(failed().message, contains('may have arrived'));
          expect(failed().retry, SendRetry.sendAgain);
          expect(failed(1).message, contains('could not be reached'));
        });
      }
    });

    test('and never answered still may have arrived when a retry fails', () {
      for (final (error, wait) in [
        (const ApiException.network('gone').asUnsent(), ''),
        (tooManyRequests(9), ' in 9 seconds'),
        (tooManyRequests(9).asUnsent(), ' in 9 seconds'),
      ]) {
        run(() {
          add([localFile('a')]);
          uploaded();
          sendFails(lost);
          sends().retry(state().files.single.id);
          flush();
          sendFails(error);

          expect(
            failed().message,
            'This file may have arrived already. Try again$wait: '
            "it won't be sent twice.",
          );
          expect(failed().retry, SendRetry.sendAgain);
        });
      }
    });

    test('and never answered says so too when one before it fails', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        uploaded();
        sendFails(lost);

        // The one in doubt waits behind the other, which fails for both
        sends().retry(state().files.last.id);
        flush();
        sends().retry(state().files.first.id);
        flush();
        uploadFails(lost);

        final doubtful = state().files.firstWhere((f) => f.file.name == 'a');
        expect(
          (doubtful.status as SendFailed).message,
          contains('may have arrived'),
        );
        expect(doubtful.goesWithAll, isTrue);
      });
    });

    test('and did arrive is done when the API says the upload is used', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);
        pass(const Duration(minutes: 50));

        sends().retry(state().files.single.id);
        flush();
        expect(api.uploads, hasLength(1));
        sendFails(uploadGone);

        expect(state().files, isEmpty);
        expect(state().sent, 1);
      });
    });

    test('and did not arrive is sent once more', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);
        sends().retry(state().files.single.id);
        flush();
        sent('f1', 'a');

        expect(feed(), ['f1']);
        expect(state().files, isEmpty);
      });
    });

    test('is never uploaded again on its own once the hour is over', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        uploaded();
        sendFails(lost);
        pass(const Duration(minutes: 56));

        final id = state().files.first.id;
        sends().retry(id);
        flush();
        sendFails(uploadGone);

        // The API may have deleted the upload unsent, or sent it: only the user can tell
        final doubtful = state().files.firstWhere((f) => f.id == id);
        final status = doubtful.status as SendFailed;
        expect(status.message, contains('Look for it in the feed'));
        expect(status.retry, SendRetry.startAgain);
        expect(doubtful.goesWithAll, isFalse);
        expect(api.uploads, hasLength(1));

        // Trying all again leaves it out
        sends().retryAll();
        flush();
        expect(api.uploads, hasLength(2));
        expect((api.uploads.last.source as FakeSource).file!.name, 'b');
        expect(
          state().files.firstWhere((f) => f.id == id).status,
          isA<SendFailed>(),
        );
        uploaded('u2');
        sent('f2', 'b');

        // The user looked, and it isn't there
        sends().retry(id);
        flush();
        expect(api.uploads, hasLength(3));
        uploaded('u3');
        sent('f3', 'a');
        expect(state().files, isEmpty);
      });
    });

    test('counts the time the phone slept', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);
        // The app's own clock stands still in deep sleep
        now = now.add(const Duration(hours: 2));

        sends().retry(state().files.single.id);
        flush();
        sendFails(uploadGone);

        expect(failed().message, contains('Look for it in the feed'));
      });
    });

    test('with an upload that expired unsent is uploaded again', () {
      run(() {
        add([localFile('a')]);
        uploaded('u1');
        sendFails(tooManyRequests(9));
        pass(const Duration(hours: 2));

        sends().retry(state().files.single.id);
        flush();
        sendFails(uploadGone);

        // A 429 stored nothing, so this can't make a second copy
        expect(api.uploads, hasLength(2));
        uploaded('u2');
        expect(
          api.sendRequests.last.argument,
          const OutgoingFile(uploadId: 'u2', name: 'a'),
        );
        sent('f1', 'a');
        expect(state().files, isEmpty);
      });
    });

    test('and gone at once is not uploaded over and over', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(uploadGone);

        expect(failed().message, contains('no longer has the upload'));
        expect(failed().retry, SendRetry.startAgain);
        expect(api.uploads, hasLength(1));
      });
    });

    test('for its name says what the API says', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        uploaded();
        sendFails(
          ApiException.fromResponse(
            400,
            '{"title":"Invalid","errors":{"name":["The name is too long."]}}',
          ),
        );

        expect(failed().message, 'Not sent: The name is too long.');
        expect(status(1), isA<SendUploading>(), reason: 'its own fault alone');
      });
    });
  });

  group('a file like one whose send had no answer, new in the feed', () {
    test('has the API asked, whether the feed heard before or after', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);
        expect(status(), isA<SendFailed>());

        api.stream.created(file('f1', name: 'a', size: 1000));
        flush();
        expect(api.sendRequests, hasLength(2));
        expect(api.sendRequests.last.argument, api.sendRequests.first.argument);
        sendFails(uploadGone);
        expect(state().files, isEmpty);
        expect(state().sent, 1);
        expect(feed(), ['f1']);

        // And with the event ahead of the lost answer
        add([localFile('b')]);
        uploaded('u2');
        api.stream.created(file('f2', name: 'b', size: 1000));
        flush();
        expect(status(), isA<SendFinishing>());
        sendFails(lost);
        expect(api.sendRequests, hasLength(4));
        sendFails(uploadGone);
        expect(state().files, isEmpty);
        expect(api.uploads, hasLength(2));
      });
    });

    test('may be another device\'s, and then this one is still sent', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);

        api.stream.created(file('theirs', name: 'a', size: 1000));
        flush();
        sent('f1', 'a');
        expect(state().files, isEmpty);
        expect(feed(), ['f1', 'theirs']);
      });
    });

    test('is a reason to ask only once', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);
        api.stream.created(file('f1', name: 'a', size: 1000));
        flush();
        sendFails(lost);

        expect(failed().message, contains('may have arrived'));
        api.stream.created(note('n1'));
        flush();
        expect(api.sendRequests, hasLength(2));
      });
    });

    test('is no reason once the API may have deleted the upload', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);
        pass(const Duration(minutes: 56));

        api.stream.created(file('f1', name: 'a', size: 1000));
        flush();
        expect(api.sendRequests, hasLength(1));
        expect(status(), isA<SendFailed>());
      });
    });

    test('goes by its size as the API counted it, and its name', () {
      run(() {
        add([localFile('a', size: null)]);
        uploaded('u1', 5);
        sendFails(lost);

        api.stream.created(file('f1', name: 'a', size: 6));
        api.stream.created(file('f2', name: 'b', size: 5));
        api.stream.created(note('n1'));
        flush();
        expect(status(), isA<SendFailed>());

        api.stream.created(file('f3', name: 'a', size: 5));
        flush();
        expect(status(), isA<SendFinishing>());
      });
    });

    test('is not the same file sent before', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);

        // The older one is still there, below
        api.stream.created(note('n1'));
        flush();
        expect(status(), isA<SendFailed>());
      }, items: [file('old', name: 'a', size: 1000)]);
    });

    test('is left to the user when the feed had not loaded', () {
      run(() {
        add([localFile('a')]);
        uploaded();
        sendFails(lost);

        api.stream.resync();
        flush();
        api.pendingLists.single.succeed(
          page([file('old', name: 'a', size: 1000)]),
        );
        flush();
        expect(status(), isA<SendFailed>());
      }, items: null);
    });
  });

  group('Android cutting the app off', () {
    const stopped =
        "Not sent: Android stopped the upload while Passel wasn't on the "
        'screen. Start again, and keep Passel open.';

    test('is why an upload broke, when it did not move again', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        api.uploads.single.sent(10);
        sends().mayBeCutOff(true);
        // What was already on its way when the app was left
        api.uploads.single.sent(20);
        uploadFails(lost);

        expect(failed().message, stopped);
        expect(failed(1).message, 'Not sent: an upload before it stopped.');
      });
    });

    test('is not why when it moved after the user came back', () {
      run(() {
        add([localFile('a')]);
        sends()
          ..mayBeCutOff(true)
          ..mayBeCutOff(false);
        api.uploads.single.sent(20);
        uploadFails(lost);

        expect(failed().message, contains('the connection to Passel broke'));
      });
    });

    test('is not why the API refused', () {
      run(() {
        add([localFile('a')]);
        sends().mayBeCutOff(true);
        uploadFails(
          ApiException.fromResponse(409, fixture('problems/storage-full.json')),
        );

        expect(failed().message, contains('1 GB'));
      });
    });

    test('is why for one that began while the app was away', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        sends().mayBeCutOff(true);
        uploaded();
        sent('f1', 'a');
        uploadFails(lost);

        expect(failed().message, stopped);
      });
    });

    test('gives up the upload, and the files that wait', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        final upload = api.uploads.single;
        sends().cutOff();
        flush();
        expect(upload.isAborted, isTrue);
        uploadFails(lost);

        expect(failed().message, stopped);
        expect(
          failed(1).message,
          'Not sent: Android stopped Passel before its turn came. Try again, '
          'and keep Passel open.',
        );
        expect(state().isBusy, isFalse);

        // Both can go again
        sends().retryAll();
        flush();
        expect(names(), ['a', 'b']);
        expect(api.uploads, hasLength(2));
      });
    });

    test('leaves a send that is out alone, since it may arrive', () {
      run(() {
        add([localFile('a'), localFile('b')]);
        uploaded();
        sends().cutOff();
        flush();

        expect(status(), isA<SendFinishing>());
        expect(status(1), isA<SendFailed>());
        sent('f1', 'a');
        expect(names(), ['b']);
        expect(api.uploads, hasLength(1), reason: 'b waits for the user');
      });
    });
  });

  test('the end of a session gives up what is going and forgets the rest', () {
    fakeAsync((a) {
      async = a;
      api = FakePasselApi();
      final session = NotifierProvider<_Session, int?>(_Session.new);
      container = ProviderContainer(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          phoneFilesProvider.overrideWithValue(FakePhoneFiles()),
          randomProvider.overrideWithValue(FixedRandom()),
          sessionProvider.overrideWith((ref) => ref.watch(session)),
        ],
      );
      container.listen(fileSendsProvider, (_, _) {});
      flush();
      add([localFile('a'), localFile('b')]);
      final upload = api.uploads.single;

      container.read(session.notifier).session = null;
      flush();
      expect(state().files, isEmpty);
      flush();
      expect(upload.isAborted, isTrue);

      // Its late answer sends nothing under the next account
      container.read(session.notifier).session = 2;
      flush();
      upload.succeed(const Upload(id: 'u1', size: 1, mediaType: 'a/b'));
      flush();
      expect(api.sendRequests, isEmpty);
      expect(state().files, isEmpty);

      add([localFile('c')]);
      expect(names(), ['c']);
      expect(api.uploads, hasLength(2));

      container.dispose();
      flush();
    });
  });
}

final class _Session extends Notifier<int?> {
  @override
  int? build() => 1;

  set session(int? value) => state = value;
}
