import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/api/uploads.dart';
import 'package:passel/files/background_transfers.dart';
import 'package:passel/files/file_downloads.dart';
import 'package:passel/files/file_sends.dart';
import 'package:passel/files/phone_files.dart';
import 'package:passel/files/transfer_service.dart';
import 'package:passel/providers.dart';

import 'support/fake_files.dart';
import 'support/fake_passel_api.dart';
import 'support/fake_transfers.dart';

/// Files going on once the user has left the app, against a fake of Android's foreground service.
void main() {
  late FakePasselApi api;
  late FakePhoneFiles phone;
  late FakeTransferService service;
  late ProviderContainer container;
  late ProviderSubscription<bool> held;
  late FakeAsync async;

  final session = NotifierProvider<_Session, int?>(_Session.new);

  BackgroundTransfers background() =>
      container.read(backgroundTransfersProvider.notifier);
  bool needsPasselOpen() => container.read(backgroundTransfersProvider);
  FileSends sends() => container.read(fileSendsProvider.notifier);
  FileDownloads downloads() => container.read(fileDownloadsProvider.notifier);
  String failedSend([int index = 0]) =>
      (container.read(fileSendsProvider).files[index].status as SendFailed)
          .message;
  String failedDownload(String id) =>
      (container.read(fileDownloadsProvider)[id]! as DownloadFailed).message;

  void flush() => async.flushMicrotasks();

  /// Runs [body] in fake time, with a feed that holds [items].
  void run(void Function() body, {List<Item> items = const []}) {
    fakeAsync((a) {
      async = a;
      api = FakePasselApi();
      phone = FakePhoneFiles();
      service = FakeTransferService();
      container = ProviderContainer(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          phoneFilesProvider.overrideWithValue(phone),
          transferServiceProvider.overrideWithValue(service),
          randomProvider.overrideWithValue(FixedRandom()),
          sessionProvider.overrideWith((ref) => ref.watch(session)),
        ],
      );
      // As the app holds it, with nothing listening to the files themselves
      container.listen(feedProvider, (_, _) {});
      held = container.listen(backgroundTransfersProvider, (_, _) {});
      flush();
      api.stream.resync();
      flush();
      api.pendingLists.single.succeed(page(items));
      flush();

      body();

      container.dispose();
      flush();
    });
  }

  void add(List<LocalFile> files) {
    sends().add(files);
    flush();
  }

  void uploaded() {
    api.uploads.last.succeed(
      const Upload(id: 'u1', size: 1000, mediaType: 'application/pdf'),
    );
    flush();
  }

  void sent(String id, String name) {
    api.sendRequests.last.succeed(file(id, name: name, size: 1000));
    flush();
  }

  void uploadFails([ApiException e = const ApiException.network('gone')]) {
    api.uploads.last.fail(e);
    flush();
  }

  /// Answers the last download with a body the test writes to.
  StreamController<List<int>> body() {
    final controller = StreamController<List<int>>();
    api.downloads.last.succeed(controller.stream);
    flush();
    return controller;
  }

  void leave() {
    background().appShown(false);
    downloads().appShown(false);
    flush();
  }

  void comeBack() {
    background().appShown(true);
    downloads().appShown(true);
    flush();
  }

  final menu = file('f1', name: 'menu.pdf', size: 1000);

  group("Android's service", () {
    test('runs from the first file until the last is sent', () {
      run(() {
        expect(service.notices, isEmpty);

        add([localFile('a.pdf'), localFile('b.pdf')]);
        expect(service.isRunning, isTrue);
        expect(service.notices.last.title, 'Sending file 1 of 2');
        leave();

        uploaded();
        sent('f1', 'a.pdf');
        async.elapse(BackgroundTransfers.pace);
        expect(service.isRunning, isTrue);
        expect(service.stops, 0, reason: 'one run for the whole queue');
        expect(service.notices.last.title, 'Sending file 2 of 2');

        uploaded();
        sent('f2', 'b.pdf');
        expect(service.isRunning, isFalse);
        expect(service.stops, 1);
        expect(service.failed, isNull, reason: 'a success needs no telling');

        // Nothing goes on by itself afterwards
        final asked = service.notices.length;
        async.elapse(const Duration(minutes: 5));
        expect(service.notices, hasLength(asked));
      });
    });

    test('runs for a file being saved, and for one being opened', () {
      run(() {
        unawaited(downloads().save(menu));
        flush();
        expect(service.notices.last.title, 'Saving a file');
        final bytes = body();
        leave();
        bytes.add(List.filled(1000, 1));
        unawaited(bytes.close());
        flush();
        expect(phone.writers.single.isFinished, isTrue);
        expect(service.isRunning, isFalse);

        comeBack();
        unawaited(downloads().open(menu));
        flush();
        expect(service.notices.last.title, 'Fetching a file');
        downloads().cancel(menu.id);
        flush();
        expect(service.isRunning, isFalse);
        expect(service.stops, 2);
      }, items: [menu]);
    });

    test('runs until both ways are done', () {
      run(() {
        add([localFile('a.pdf')]);
        unawaited(downloads().save(menu));
        flush();
        async.elapse(BackgroundTransfers.pace);
        expect(service.notices.last.title, 'Sending and fetching files');

        uploaded();
        sent('f2', 'a.pdf');
        expect(service.isRunning, isTrue);

        downloads().cancel(menu.id);
        flush();
        expect(service.isRunning, isFalse);
      }, items: [menu]);
    });

    test('never runs for anything else', () {
      run(() {
        api.stream.created(menu);
        flush();
        leave();
        api.stream.created(note('n1'));
        unawaited(api.stream.close());
        async.elapse(const Duration(minutes: 5));
        comeBack();

        // Nor for a file that has failed
        add([localFile('a.pdf')]);
        uploadFails();
        expect(service.isRunning, isFalse);
        final asked = service.notices.length;
        leave();
        comeBack();
        expect(service.notices, hasLength(asked));
      });
    });

    test('stops when the user cancels', () {
      run(() {
        add([localFile('a.pdf')]);
        sends().remove(container.read(fileSendsProvider).files.single.id);
        flush();
        expect(service.isRunning, isFalse);
        expect(service.failed, isNull);
      });
    });

    test('stops when the session ends, and nothing is told', () {
      run(() {
        add([localFile('a.pdf'), localFile('b.pdf')]);
        unawaited(downloads().save(menu));
        flush();
        leave();
        final upload = api.uploads.single;

        container.read(session.notifier).session = null;
        async.elapse(Duration.zero);
        expect(upload.isAborted, isTrue);
        expect(service.isRunning, isFalse);
        expect(service.tells, 0);
      }, items: [menu]);
    });

    test('stops then too while another page covers the feed', () {
      run(() {
        add([localFile('a.pdf')]);
        held.pause();

        container.read(session.notifier).session = null;
        async.elapse(Duration.zero);
        expect(service.isRunning, isFalse);
        expect(api.uploads.single.isAborted, isTrue);
      });
    });

    test('takes back what it told when the session ends', () {
      run(() {
        add([localFile('a.pdf')]);
        leave();
        uploadFails();
        expect(service.failed, isNotNull);

        container.read(session.notifier).session = null;
        async.elapse(Duration.zero);
        expect(service.failed, isNull);
      });
    });

    test('stays off when the file was gone before Android answered', () {
      run(() {
        service.answering = Completer<void>();
        add([localFile('a.pdf')]);
        sends().remove(container.read(fileSendsProvider).files.single.id);
        flush();
        expect(service.stops, 1);

        service
          ..isAllowed = false
          ..answering!.complete();
        flush();
        expect(needsPasselOpen(), isFalse);
        expect(phone.screenOn, isEmpty);
      });
    });

    test(
      'runs for the next file, whatever Android says of one that has gone',
      () {
        run(() {
          final first = service.answering = Completer<void>();
          add([localFile('a.pdf')]);
          sends().remove(container.read(fileSendsProvider).files.single.id);
          final second = service.answering = Completer<void>();
          add([localFile('b.pdf')]);

          service.isAllowed = false;
          first.complete();
          flush();
          expect(needsPasselOpen(), isFalse);

          service.isAllowed = true;
          second.complete();
          flush();
          expect(needsPasselOpen(), isFalse);
          expect(phone.screenOn, isEmpty);
        });
      },
    );
  });

  group('the notification', () {
    test('says how far the file is', () {
      run(() {
        add([localFile('a.pdf')]);
        expect(service.notices.last.title, 'Sending a file');

        api.uploads.single.sent(256);
        flush();
        expect(service.notices.last.percent, 25);

        async.elapse(BackgroundTransfers.pace);
        uploaded();
        expect(service.notices.last.percent, isNull);
      });
    });

    test('says what the files are for only when it is one thing', () {
      run(() {
        final other = file('f2', name: 'photo.jpg', size: 1000);
        unawaited(downloads().save(menu));
        flush();
        expect(service.notices.last.title, 'Saving a file');

        unawaited(downloads().open(other));
        flush();
        async.elapse(BackgroundTransfers.pace);
        expect(service.notices.last.title, 'Fetching 2 files');

        add([localFile('a.pdf')]);
        async.elapse(BackgroundTransfers.pace);
        expect(service.notices.last.title, 'Sending and fetching files');
        expect(service.notices.last.failed, "Couldn't finish 3 files");
      }, items: [menu]);
    });

    test('says nothing of a size nobody knows', () {
      run(() {
        add([localFile('a.pdf', size: null)]);
        api.uploads.single.sent(256);
        flush();
        expect(service.notices.last.percent, isNull);
      });
    });

    test('hears of a fast file once a second, and of the last of it', () {
      run(() {
        add([localFile('a.pdf')]);
        final asked = service.notices.length;
        for (var i = 1; i <= 50; i++) {
          api.uploads.single.sent(i * 10);
          flush();
        }
        expect(service.notices, hasLength(asked + 1));

        async.elapse(BackgroundTransfers.pace);
        expect(service.notices, hasLength(asked + 2));
        expect(service.notices.last.percent, 50);
      });
    });

    test('hears of a slow file too, which keeps the phone awake', () {
      run(() {
        add([localFile('a.pdf', size: maxFileSize)]);
        final asked = service.notices.length;
        for (var i = 1; i <= 3; i++) {
          api.uploads.single.sent(i);
          async.elapse(BackgroundTransfers.pace);
        }
        expect(service.notices, hasLength(asked + 3));
        expect(service.notices.last.percent, 0);
      });
    });

    test('never names a file', () {
      run(() {
        add([localFile('secret.pdf'), localFile('secret2.pdf')]);
        unawaited(downloads().save(file('f1', name: 'secret3.pdf')));
        flush();
        leave();
        uploadFails();

        expect(service.failed, isNotNull);
        for (final (:title, percent: _, :failed) in service.notices) {
          expect('$title $failed ${service.failed}', isNot(contains('secret')));
        }
      }, items: [menu]);
    });
  });

  group('while Android lets it', () {
    test('a file needs nothing of the user', () {
      run(() {
        add([localFile('a.pdf')]);
        expect(needsPasselOpen(), isFalse);
        expect(phone.screenOn, isEmpty);
      });
    });

    test('an upload that breaks with the app away has lost its connection', () {
      run(() {
        add([localFile('a.pdf')]);
        leave();
        uploadFails();
        expect(
          failedSend(),
          'Not sent: the connection to Passel broke. Start again.',
        );
      });
    });

    test('so has a download', () {
      run(() {
        unawaited(downloads().save(menu));
        flush();
        final bytes = body();
        leave();
        bytes.addError(const ApiException.network('gone'));
        flush();
        expect(
          failedDownload('f1'),
          'Not saved: the connection to Passel broke. Try again.',
        );
      }, items: [menu]);
    });

    test('a deletion on another device stops a save', () {
      run(() {
        unawaited(downloads().save(menu));
        flush();
        final bytes = body();
        leave();

        api.stream.deleted('f1');
        flush();
        expect(bytes.hasListener, isFalse);
        expect(phone.writers.single.isDiscarded, isTrue);
        expect(service.isRunning, isFalse);
      }, items: [menu]);
    });
  });

  group("when Android doesn't let it", () {
    test('a file needs Passel open, and the screen stays on', () {
      run(() {
        service.isAllowed = false;
        add([localFile('a.pdf')]);
        expect(needsPasselOpen(), isTrue);
        expect(phone.screenOn, [true]);

        uploaded();
        sent('f1', 'a.pdf');
        expect(needsPasselOpen(), isFalse);
        expect(phone.screenOn, [true, false]);
      });
    });

    test('one that breaks with the app away says that Android stopped it', () {
      run(() {
        service.isAllowed = false;
        add([localFile('a.pdf')]);
        unawaited(downloads().save(menu));
        flush();
        final bytes = body();
        leave();
        uploadFails();
        bytes.addError(const ApiException.network('gone'));
        flush();

        expect(failedSend(), contains('Android stopped the upload'));
        expect(failedDownload('f1'), contains('Android stopped the download'));
        expect(service.failed, "Couldn't finish 2 files");
      }, items: [menu]);
    });

    test('it is asked again when the user comes back', () {
      run(() {
        service.isAllowed = false;
        add([localFile('a.pdf')]);
        // Not for each part of the file
        api.uploads.single.sent(100);
        async.elapse(BackgroundTransfers.pace);
        expect(service.notices, hasLength(1));

        leave();
        service.isAllowed = true;
        comeBack();
        expect(service.isRunning, isTrue);
        expect(needsPasselOpen(), isFalse);
        expect(phone.screenOn, [true, false]);
      });
    });
  });

  group('when Android ends it', () {
    test('with the app away, everything on its way fails and says why', () {
      run(() {
        add([localFile('a.pdf'), localFile('b.pdf')]);
        unawaited(downloads().save(menu));
        flush();
        final bytes = body();
        leave();

        service.end();
        flush();
        expect(api.uploads.single.isAborted, isTrue);
        uploadFails(const ApiException.network('Given up'));

        expect(failedSend(), contains('Android stopped the upload'));
        expect(failedSend(1), contains('Android stopped Passel'));
        expect(failedDownload('f1'), contains('Android stopped the download'));
        expect(bytes.hasListener, isFalse);
        expect(phone.writers.single.isDiscarded, isTrue);
        expect(service.failed, "Couldn't finish 3 files");
        expect(service.isRunning, isFalse);
        expect(needsPasselOpen(), isFalse, reason: 'nothing is on its way');
      }, items: [menu]);
    });

    test('with the app on the screen, the file goes on', () {
      run(() {
        add([localFile('a.pdf')]);
        service.end();
        flush();

        expect(api.uploads.single.isAborted, isFalse);
        expect(needsPasselOpen(), isTrue);
        expect(phone.screenOn, [true]);
        uploaded();
        sent('f1', 'a.pdf');
        expect(service.failed, isNull);
      });
    });

    test('with the app on the screen, it may start again at once', () {
      run(() {
        add([localFile('a.pdf')]);
        // Android hears how far the file is just after it has ended the service
        final again = service.answering = Completer<void>();
        api.uploads.single.sent(100);
        flush();
        service.end();
        flush();
        expect(needsPasselOpen(), isTrue);

        again.complete();
        flush();
        expect(service.isRunning, isTrue);
        expect(needsPasselOpen(), isFalse);
        expect(phone.screenOn, [true, false]);
      });
    });
  });

  group('a failure', () {
    test('is told while the app is away, until the user is back', () {
      run(() {
        add([localFile('a.pdf')]);
        leave();
        uploadFails();
        expect(service.failed, "Couldn't finish sending a file");

        comeBack();
        expect(service.failed, isNull);

        // It isn't told a second time
        leave();
        expect(service.failed, isNull);
        expect(service.tells, 1);
      });
    });

    test('is not told while the app is on the screen, nor afterwards', () {
      run(() {
        add([localFile('a.pdf')]);
        uploadFails();
        add([localFile('b.pdf')]);
        leave();
        expect(service.tells, 0);

        uploadFails();
        expect(service.failed, "Couldn't finish sending a file");
      });
    });

    test('is told together with the ones before', () {
      run(() {
        add([localFile('a.pdf'), localFile('b.pdf')]);
        leave();
        uploadFails(ApiException.fromResponse(413, ''));
        expect(service.failed, "Couldn't finish sending a file");
        expect(
          service.notices.last.failed,
          "Couldn't finish sending 2 files",
          reason: 'what is said if the app is closed now',
        );

        uploadFails();
        expect(service.failed, "Couldn't finish sending 2 files");
      });
    });

    test('is taken back once it turns out to have arrived', () {
      run(() {
        add([localFile('a.pdf')]);
        leave();
        uploaded();
        api.sendRequests.last.fail(const ApiException.network('gone'));
        flush();
        expect(service.failed, "Couldn't finish sending a file");

        // It turns up in the feed, so the send is repeated, and refused as sent already
        api.stream.created(file('f1', name: 'a.pdf', size: 1000));
        flush();
        expect(service.failed, isNull);
        expect(service.isRunning, isTrue);
        api.sendRequests.last.fail(
          ApiException.fromResponse(
            400,
            '{"title":"Invalid","errors":{"uploadId":["No such upload."]}}',
          ),
        );
        flush();
        expect(service.failed, isNull);
        expect(service.isRunning, isFalse);
      });
    });
  });
}

final class _Session extends Notifier<int?> {
  @override
  int? build() => 1;

  set session(int? value) => state = value;
}
