import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/files/file_downloads.dart';
import 'package:passel/files/phone_files.dart';
import 'package:passel/providers.dart';

import 'support/fake_files.dart';
import 'support/fake_passel_api.dart';

/// Saving and opening received files, against a fake of the contract and of Android's files.
void main() {
  late FakePasselApi api;
  late FakePhoneFiles phone;
  late ProviderContainer container;

  FileDownloads downloads() => container.read(fileDownloadsProvider.notifier);
  DownloadStatus? status(FileItem item) =>
      container.read(fileDownloadsProvider)[item.id];
  String failure(FileItem item) => (status(item) as DownloadFailed).message;

  final session = NotifierProvider<_Session, int?>(_Session.new);

  setUp(() {
    api = FakePasselApi();
    phone = FakePhoneFiles();
    container = ProviderContainer(
      overrides: [
        passelApiProvider.overrideWithValue(api),
        phoneFilesProvider.overrideWithValue(phone),
        sessionProvider.overrideWith((ref) => ref.watch(session)),
      ],
    );
    container.listen(fileDownloadsProvider, (_, _) {});
  });

  tearDown(() => container.dispose());

  final menu = file('f1', name: 'menu: today?.pdf', size: 5);

  /// Answers the last download with a body the test writes to.
  Future<StreamController<List<int>>> body() async {
    final controller = StreamController<List<int>>();
    addTearDown(controller.close);
    api.downloads.last.succeed(controller.stream);
    await pumpEventQueue();
    return controller;
  }

  group('saving', () {
    test('writes the bytes where the user chose, and says so', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();

      // The colon and the question mark aren't Android's
      expect(phone.saveNames, ['menu_ today_.pdf']);
      expect(api.downloads.single.argument, 'f1');
      expect((status(menu) as Downloading).progress, 0);

      final bytes = await body();
      bytes
        ..add([1, 2])
        ..add([3, 4, 5]);
      await bytes.close();

      expect(await saved, isTrue);
      expect(phone.writers.single.bytes, [1, 2, 3, 4, 5]);
      expect(phone.writers.single.isFinished, isTrue);
      expect(phone.writers.single.isDiscarded, isFalse);
      expect(status(menu), isNull);
    });

    test('writes a large file a part at a time, with how far it is', () async {
      final large = file('f2', name: 'film.mp4', size: 1000 * 1000);
      unawaited(downloads().save(large));
      await pumpEventQueue();
      final bytes = await body();

      for (var i = 0; i < 5; i++) {
        bytes.add(List.filled(100 * 1000, i));
      }
      await pumpEventQueue();
      expect((status(large) as Downloading).progress, 0.3);
      expect(phone.writers.single.writes, [300 * 1000]);
    });

    test('an empty file is one too', () async {
      final empty = file('f3', size: 0);
      final saved = downloads().save(empty);
      await pumpEventQueue();
      await (await body()).close();

      expect(await saved, isTrue);
      expect(phone.writers.single.isFinished, isTrue);
    });

    test('does nothing when the user chooses nowhere', () async {
      phone.saveAnswers.add(null);

      expect(await downloads().save(menu), isFalse);
      expect(api.downloads, isEmpty);
      expect(status(menu), isNull);
    });

    test('is asked for once at a time', () async {
      unawaited(downloads().save(menu));
      expect(await downloads().save(menu), isFalse);
      await downloads().open(menu);
      await pumpEventQueue();

      expect(phone.saveNames, hasLength(1));
      expect(phone.views, isEmpty);
    });
  });

  group('a file that does not arrive whole leaves nothing', () {
    const stopped =
        "Not saved: Android stopped the download while Passel wasn't on the "
        'screen. Try again, and keep Passel open.';

    test('when the connection breaks', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes
        ..add([1, 2])
        ..addError(const ApiException.network('gone'));

      expect(await saved, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(phone.writers.single.isFinished, isFalse);
      expect(
        failure(menu),
        'Not saved: the connection to Passel broke. Try again.',
      );
    });

    test('when it ends early', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2]);
      await bytes.close();

      expect(await saved, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(status(menu), isA<DownloadFailed>());
    });

    test('when the user cancels, and it can be saved again', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2]);
      await pumpEventQueue();

      downloads().cancel(menu.id);
      expect(status(menu), isNull);
      expect(bytes.hasListener, isFalse, reason: 'the request is given up');
      expect(await saved, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);

      final again = downloads().save(menu);
      await pumpEventQueue();
      final whole = await body();
      whole.add([1, 2, 3, 4, 5]);
      await whole.close();
      expect(await again, isTrue);
    });

    test('when the user cancels before the first byte', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      downloads().cancel(menu.id);

      var givenUp = false;
      final bytes = StreamController<List<int>>(onCancel: () => givenUp = true);
      api.downloads.single.succeed(bytes.stream);
      expect(await saved, isFalse);
      expect(givenUp, isTrue);
      expect(phone.writers.single.isDiscarded, isTrue);
    });

    test('when there is no space, or the place can not be written', () async {
      for (final (problem, words) in [
        (PhoneFileProblem.noSpace, 'Not saved: there is no space for it.'),
        (
          PhoneFileProblem.unwritable,
          'Not saved: Android could not write it there. Try another place.',
        ),
      ]) {
        phone.writeProblem = problem;
        final saved = downloads().save(menu);
        await pumpEventQueue();
        final bytes = await body();
        bytes.add([1, 2, 3, 4, 5]);
        unawaited(bytes.close());

        expect(await saved, isFalse);
        expect(phone.writers.last.isDiscarded, isTrue);
        expect(failure(menu), words);
      }
    });

    test('when the last step fails, with every byte there', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2, 3, 4, 5]);
      await pumpEventQueue();

      // Such as a file to replace, which there turns out to be no room for
      phone.writers.single.problem = PhoneFileProblem.noSpace;
      await bytes.close();

      expect(await saved, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(failure(menu), 'Not saved: there is no space for it.');
    });

    test('when it was refused', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      api.downloads.last.fail(ApiException.fromResponse(503, ''));

      expect(await saved, isFalse);
      expect(phone.writers.last.isDiscarded, isTrue);
      expect(failure(menu), 'Not saved: Passel had a problem (503)');
    });

    test('when Android cut the app off, which it says', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      downloads().mayBeCutOff(true);
      bytes.addError(const ApiException.network('gone'));

      expect(await saved, isFalse);
      expect(failure(menu), stopped);
    });

    test('when the connection breaks, though the app is away', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      downloads().appShown(false);
      bytes.addError(const ApiException.network('gone'));

      expect(await saved, isFalse);
      expect(
        failure(menu),
        'Not saved: the connection to Passel broke. Try again.',
      );
    });

    test('when Android is about to cut the app off', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2]);
      await pumpEventQueue();
      downloads().cutOff();

      expect(await saved, isFalse);
      expect(bytes.hasListener, isFalse, reason: 'the request is given up');
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(failure(menu), stopped);
    });

    test('when Android is about to, before the first byte', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      downloads().cutOff();

      var isGivenUp = false;
      final bytes = StreamController<List<int>>(
        onCancel: () => isGivenUp = true,
      );
      api.downloads.single.succeed(bytes.stream);
      expect(await saved, isFalse);
      expect(isGivenUp, isTrue);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(failure(menu), stopped);
    });
  });

  group('opening', () {
    test('fetches a copy once, then opens it in another app', () async {
      final opened = downloads().open(menu);
      await pumpEventQueue();
      expect((status(menu) as Downloading).purpose, DownloadPurpose.open);
      final bytes = await body();
      bytes.add([1, 2, 3, 4, 5]);
      await bytes.close();
      await opened;

      const view = ('f1', 'menu_ today_.pdf', 'application/pdf');
      expect(phone.views, [view, view]);
      expect(phone.copies['f1']!.bytes, [1, 2, 3, 4, 5]);
      expect(status(menu), isNull);

      // The copy is still here
      await downloads().open(menu);
      expect(api.downloads, hasLength(1));
      expect(phone.views, hasLength(3));
    });

    test('says when no app opens such a file', () async {
      phone
        ..hasViewer = false
        ..copies['f1'] = (FakeWriter()..isFinished = true);

      await downloads().open(menu);

      expect(failure(menu), startsWith('No app on this phone opens'));
    });

    test('a web page is opened as text, and saved as it is', () async {
      final page = file('f1', name: 'page.html', size: 5);
      final opened = downloads().open(page);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2, 3, 4, 5]);
      await bytes.close();
      await opened;

      expect(phone.views.map((v) => v.$2), everyElement('page.html.txt'));
      unawaited(downloads().save(page));
      expect(phone.saveNames, ['page.html']);
    });

    test('an Android app is not even fetched, and says why', () async {
      final app = file('f1', name: 'game.apk');
      await downloads().open(app);

      expect(failure(app), startsWith("Passel can't install apps. Save it"));
      expect(api.downloads, isEmpty);
    });

    test('does not open once the user has left the app', () async {
      final opened = downloads().open(menu);
      await pumpEventQueue();
      final bytes = await body();
      downloads().appShown(false);
      bytes.add([1, 2, 3, 4, 5]);
      await bytes.close();
      await opened;

      expect(phone.views, hasLength(1), reason: 'only the look for a copy');
      expect(status(menu), isNull);
    });

    test('says when the phone is full', () async {
      phone.writeProblem = PhoneFileProblem.noSpace;
      final opened = downloads().open(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2, 3, 4, 5]);
      unawaited(bytes.close());
      await opened;

      expect(failure(menu), 'Not opened: this phone is short of space.');
    });
  });

  group('a file whose item is deleted', () {
    const notSaved = 'Not saved: "menu: today?.pdf" was deleted.';
    const notOpened = 'Not opened: "menu: today?.pdf" was deleted.';

    setUp(() async {
      container.listen(feedProvider, (_, _) {});
      await pumpEventQueue();
      api.stream.resync();
      await pumpEventQueue();
      api.listRequests.single.succeed(page([menu, file('f2', size: 5)]));
      await pumpEventQueue();
    });

    Future<void> deleted(String id) async {
      api.stream.deleted(id);
      await pumpEventQueue();
    }

    /// Opens [item], whole, in another app.
    Future<void> opened(FileItem item) async {
      final opened = downloads().open(item);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2, 3, 4, 5]);
      await bytes.close();
      await opened;
    }

    test('stops being saved, and says so', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2]);
      await deleted('f1');

      expect(await saved, isFalse);
      expect(bytes.hasListener, isFalse, reason: 'the request is given up');
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(failure(menu), notSaved);
      expect(container.read(transferringProvider), isFalse);
    });

    test('stops before its first byte too', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      await deleted('f1');
      await body();

      expect(await saved, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(failure(menu), notSaved);
    });

    test('is not fetched once the user has chosen where to save it', () async {
      phone.choosing = Completer();
      final saved = downloads().save(menu);
      await pumpEventQueue();
      await deleted('f1');
      phone.choosing!.complete();

      expect(await saved, isFalse);
      expect(api.downloads, isEmpty);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(failure(menu), notSaved);
    });

    test('stays when it was saved whole just before', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final finishing = phone.writers.single.finishing = Completer();
      final bytes = await body();
      bytes.add([1, 2, 3, 4, 5]);
      await bytes.close();
      await deleted('f1');
      finishing.complete();

      expect(await saved, isTrue);
      expect(phone.writers.single.isDiscarded, isFalse);
      expect(status(menu), isNull);
    });

    test('is not opened, and leaves no copy', () async {
      for (final isFinishing in [false, true]) {
        final item = isFinishing ? file('f2', name: menu.name, size: 5) : menu;
        final opened = downloads().open(item);
        await pumpEventQueue();
        final bytes = await body();
        final finishing = phone.writers.last.finishing = Completer();
        bytes.add([1, 2, 3, 4, 5]);
        if (isFinishing) await bytes.close();
        await deleted(item.id);
        finishing.complete();
        await opened;

        expect(failure(item), notOpened);
        expect(phone.views, hasLength(isFinishing ? 2 : 1));
        // One given up is deleted by giving it up, and one just finished by its item
        expect(phone.writers.last.isDiscarded, !isFinishing);
        expect(phone.forgottenCopies, isFinishing ? ['f2'] : isEmpty);
      }
    });

    test('takes its copy with it, and no other', () async {
      await opened(menu);
      await deleted('f2');
      await deleted('a note');
      expect(phone.copies.keys, ['f1']);
      expect(phone.forgottenCopies, isEmpty);

      await deleted('f1');
      expect(phone.copies, isEmpty);
      expect(phone.forgottenCopies, ['f1']);
      expect(status(menu), isNull, reason: 'it had been opened');
    });

    test('leaves the copy that took the place of its own', () async {
      await opened(menu);
      await opened(file('f2', size: 5));
      await deleted('f1');

      expect(phone.copies.keys, ['f2']);
      expect(phone.forgottenCopies, isEmpty);
    });

    test('says nothing once the user has cancelled it', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      await body();
      downloads().cancel('f1');
      await deleted('f1');

      expect(await saved, isFalse);
      expect(status(menu), isNull);
    });

    test('goes on being saved when a resync only leaves it for an older '
        'page', () async {
      // Sent just before the note, and arrived just after it
      final late = file('f3', size: 5);
      api.stream
        ..created(note('a'))
        ..created(late);
      await pumpEventQueue();
      final saved = downloads().save(late);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2]);

      api.stream.resync();
      await pumpEventQueue();
      api.pendingLists.single.succeed(page([note('b'), note('a')], 'c1'));
      await pumpEventQueue();
      expect(container.read(feedProvider).items.map((i) => i.id), ['b', 'a']);

      bytes.add([3, 4, 5]);
      await bytes.close();
      expect(await saved, isTrue);
      expect(phone.writers.single.isFinished, isTrue);
      expect(status(late), isNull);
    });

    test('keeps its card when only the API knew it was gone, as the server may '
        'have lost the bytes alone', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      await api.stream.close();
      api.downloads.single.fail(ApiException.fromResponse(404, ''));

      expect(await saved, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(failure(menu), 'Not saved: Passel no longer has this file.');
      expect(container.read(feedProvider).items.map((i) => i.id), ['f1', 'f2']);
    });
  });

  group('the end of a session', () {
    test('stops downloads and deletes the copies', () async {
      final saved = downloads().save(menu);
      await pumpEventQueue();
      final bytes = await body();
      bytes.add([1, 2]);
      await pumpEventQueue();
      expect(phone.forgotten, 0);

      container.read(session.notifier).session = null;
      container.read(fileDownloadsProvider);
      await pumpEventQueue();

      expect(await saved, isFalse);
      expect(bytes.hasListener, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(phone.forgotten, 1);
      expect(container.read(fileDownloadsProvider), isEmpty);
    });

    test('drops what the user was still choosing a place for', () async {
      phone.choosing = Completer();
      final saved = downloads().save(menu);
      await pumpEventQueue();

      container.read(session.notifier).session = 2;
      container.read(fileDownloadsProvider);
      await pumpEventQueue();
      phone.choosing!.complete();

      expect(await saved, isFalse);
      expect(phone.writers.single.isDiscarded, isTrue);
      expect(api.downloads, isEmpty);
    });

    test('deletes a copy that was finished as it ended', () async {
      final opened = downloads().open(menu);
      await pumpEventQueue();
      final bytes = await body();

      container.read(session.notifier).session = null;
      container.read(fileDownloadsProvider);
      bytes.add([1, 2, 3, 4, 5]);
      await opened;
      await pumpEventQueue();

      expect(phone.copies, isEmpty);
      expect(phone.writers.single.isDiscarded, isTrue);
    });

    test('deletes the copies again when one was just being finished', () async {
      for (final (work, forgotten) in [
        (downloads().open, 2),
        // What is saved is the user's own, and stays
        (downloads().save, 1),
      ]) {
        phone.forgotten = 0;
        final done = work(menu);
        await pumpEventQueue();
        final finishing = phone.writers.last.finishing = Completer();
        final bytes = await body();
        bytes.add([1, 2, 3, 4, 5]);
        await bytes.close();
        await pumpEventQueue();

        final ended = container.read(session.notifier);
        ended.session = (container.read(session) ?? 0) + 1;
        container.read(fileDownloadsProvider);
        await pumpEventQueue();
        expect(phone.forgotten, 1);

        finishing.complete();
        await done;
        expect(phone.forgotten, forgotten);
        expect(phone.writers.last.isDiscarded, isFalse);
      }
    });
  });
}

final class _Session extends Notifier<int?> {
  @override
  int? build() => 1;

  set session(int? value) => state = value;
}
