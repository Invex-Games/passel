import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/api/uploads.dart';
import 'package:passel/app.dart';
import 'package:passel/files/phone_files.dart';
import 'package:passel/files/transfer_service.dart';
import 'package:passel/providers.dart';
import 'package:passel/share/share_intents.dart';
import 'package:passel/ui/file_looks.dart';
import 'package:passel/ui/send_sheet.dart';

import 'support/fake_auth.dart';
import 'support/fake_files.dart';
import 'support/fake_passel_api.dart';
import 'support/fake_transfers.dart';

/// Files on the screen: picking, sharing, sending, saving and opening them.
void main() {
  late FakePasselApi api;
  late FakePhoneFiles phone;
  late FakeTransferService service;
  late StreamController<Share> shares;
  late DateTime now;

  // Lets what was just answered reach the screen, and the animations it starts run to their end.
  // pumpAndSettle would wait forever on the progress indicators.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  /// Shows the feed with [items] in it.
  Future<void> pumpFeed(
    WidgetTester tester, [
    List<Item> items = const [],
    bool isAllowed = true,
  ]) async {
    api = FakePasselApi();
    phone = FakePhoneFiles();
    service = FakeTransferService()..isAllowed = isAllowed;
    shares = StreamController<Share>();
    now = DateTime.utc(2026, 12, 22, 12);
    addTearDown(shares.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          phoneFilesProvider.overrideWithValue(phone),
          transferServiceProvider.overrideWithValue(service),
          sharesProvider.overrideWithValue(shares.stream),
          randomProvider.overrideWithValue(FixedRandom()),
          wallClockProvider.overrideWithValue(() => now),
        ],
        child: const PasselApp(useDynamicColor: false),
      ),
    );
    await tester.pump();
    api.stream.resync();
    await tester.pump();
    api.pendingLists.single.succeed(page(items));
    await tester.pump();
  }

  // Closes the stream and its timers before the test ends
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
  }

  Future<void> share(WidgetTester tester, Share share) async {
    shares.add(share);
    await settle(tester);
  }

  final sendButton = find.widgetWithText(FilledButton, 'Send');
  final sheet = find.byType(SendSheet);

  bool isEnabled(WidgetTester tester, Finder button) =>
      tester.widget<ButtonStyleButton>(button).enabled;

  Future<void> uploaded(
    WidgetTester tester,
    String id, {
    int size = 1000,
  }) async {
    api.uploads.last.succeed(
      Upload(id: id, size: size, mediaType: 'application/pdf'),
    );
    await settle(tester);
  }

  Future<void> sent(WidgetTester tester, String id, String name) async {
    api.sendRequests.last.succeed(file(id, name: name, size: 1000));
    await settle(tester);
  }

  group('picking a file', () {
    testWidgets('shows it before it goes, then how far it is', (tester) async {
      await pumpFeed(tester);
      phone.picks.add(localFile('menu.pdf', size: 4096));

      await openSheet(tester);
      await tester.tap(find.text('File'));
      await settle(tester);

      expect(find.text('Send a file'), findsOneWidget);
      expect(find.text('menu.pdf'), findsOneWidget);
      expect(find.text('PDF, 4 KB'), findsOneWidget);
      expect(find.byIcon(Icons.picture_as_pdf_rounded), findsOneWidget);
      expect(api.uploads, isEmpty);

      await tester.tap(sendButton);
      await settle(tester);

      expect(sheet, findsNothing);
      expect(find.text('0 bytes of 4 KB'), findsOneWidget);
      expect(service.isRunning, isTrue);
      expect(phone.screenOn, isEmpty);

      api.uploads.single.sent(1024);
      await tester.pump();
      expect(find.text('1 KB of 4 KB'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.25,
      );

      await uploaded(tester, 'u1');
      expect(find.text('Finishing'), findsOneWidget);
      expect(find.text('Cancel'), findsNothing);

      await sent(tester, 'f1', 'menu.pdf');
      expect(find.text('Sent'), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(service.isRunning, isFalse);

      await unmount(tester);
    });

    testWidgets('keeps a note typed before it, to send after', (tester) async {
      await pumpFeed(tester);
      phone.picks.add(localFile('menu.pdf'));

      await openSheet(tester);
      await tester.enterText(find.byType(TextField), 'The menu');
      await tester.tap(find.text('File'));
      await settle(tester);
      await tester.tap(sendButton);
      await settle(tester);

      expect(api.uploads, hasLength(1));
      expect(find.text('Send a note'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'The menu',
      );

      await unmount(tester);
    });

    testWidgets('can go back, or pick nothing', (tester) async {
      await pumpFeed(tester);
      phone.picks.addAll([localFile('menu.pdf'), null]);

      await openSheet(tester);
      await tester.tap(find.text('File'));
      await settle(tester);
      await tester.tap(find.text('Back'));
      await settle(tester);
      expect(find.text('Send a note'), findsOneWidget);

      await tester.tap(find.text('File'));
      await settle(tester);
      expect(find.text('Send a note'), findsOneWidget);
      expect(api.uploads, isEmpty);

      await unmount(tester);
    });

    testWidgets('says when the phone has no picker', (tester) async {
      await pumpFeed(tester);
      phone.picks.add(const PhoneFileException(PhoneFileProblem.noApp));

      await openSheet(tester);
      await tester.tap(find.text('File'));
      await settle(tester);

      expect(
        find.text("This phone's file picker did not open."),
        findsOneWidget,
      );
      expect(
        isEnabled(tester, find.widgetWithText(FilledButton, 'File')),
        isTrue,
      );

      await unmount(tester);
    });

    testWidgets('over 100 MB is refused before anything is sent', (
      tester,
    ) async {
      await pumpFeed(tester);
      phone.picks.add(localFile('film.mp4', size: maxFileSize + 1));

      await openSheet(tester);
      await tester.tap(find.text('File'));
      await settle(tester);

      expect(
        find.text('This file is over 100 MB, the most Passel takes.'),
        findsOneWidget,
      );
      expect(isEnabled(tester, sendButton), isFalse);

      await unmount(tester);
    });
  });

  group('sharing files', () {
    testWidgets('sends each, one after another, but those it can not', (
      tester,
    ) async {
      await pumpFeed(tester);
      await share(
        tester,
        Share.files([
          localFile('a.jpg', mediaType: 'image/jpeg'),
          localFile('film.mp4', size: maxFileSize + 1, mediaType: 'video/mp4'),
          localFile('b.jpg', mediaType: 'image/jpeg'),
        ], unreadable: 2),
      );

      expect(find.text('Send 3 files'), findsOneWidget);
      expect(
        find.text(
          "1 of them is over 100 MB, the most Passel takes, and won't be sent.",
        ),
        findsOneWidget,
      );
      expect(
        find.text("Passel can't read 2 more of what was shared."),
        findsOneWidget,
      );
      expect(find.text('Back'), findsNothing);

      await tester.tap(sendButton);
      await settle(tester);

      expect(sheet, findsNothing);
      expect(find.text('a.jpg'), findsOneWidget);
      expect(find.text('1 more file waits'), findsOneWidget);
      expect(find.text('film.mp4'), findsNothing);

      await uploaded(tester, 'u1');
      await sent(tester, 'f1', 'a.jpg');
      expect(find.text('Sent'), findsNothing, reason: 'one still goes');
      expect(find.text('1 more file waits'), findsNothing);
      await uploaded(tester, 'u2');
      await sent(tester, 'f2', 'b.jpg');

      expect(find.text('2 files sent'), findsOneWidget);
      expect(api.sendRequests.map((r) => r.argument), const [
        OutgoingFile(uploadId: 'u1', name: 'a.jpg'),
        OutgoingFile(uploadId: 'u2', name: 'b.jpg'),
      ]);

      await unmount(tester);
    });

    testWidgets('that can not be read at all says so', (tester) async {
      await pumpFeed(tester);
      await share(tester, const Share.files([], unreadable: 1));

      expect(sheet, findsNothing);
      expect(
        find.text("Passel can't read what was shared. Try the Files app."),
        findsOneWidget,
      );

      await unmount(tester);
    });

    testWidgets('still takes text as before', (tester) async {
      await pumpFeed(tester);
      await share(
        tester,
        const Share('https://example.com/page', subject: 'A page'),
      );

      expect(find.text('Send a link'), findsOneWidget);
      expect(find.text('A page'), findsOneWidget);

      await unmount(tester);
    });

    testWidgets('of many keeps the Send button in view', (tester) async {
      await pumpFeed(tester);
      await share(
        tester,
        Share.files([for (var i = 0; i < 30; i++) localFile('photo $i.jpg')]),
      );

      expect(find.text('Send 30 files'), findsOneWidget);
      await tester.tap(sendButton);
      await settle(tester);

      expect(find.text('29 more files wait'), findsOneWidget);

      await unmount(tester);
    });
  });

  group('a file on its way', () {
    Future<void> sendFiles(
      WidgetTester tester,
      List<LocalFile> files, {
      bool isAllowed = true,
    }) async {
      await pumpFeed(tester, const [], isAllowed);
      await share(tester, Share.files(files));
      await tester.tap(sendButton);
      await settle(tester);
    }

    testWidgets('can be cancelled', (tester) async {
      await sendFiles(tester, [localFile('a.pdf')]);

      await tester.tap(find.text('Cancel'));
      await settle(tester);

      expect(api.uploads.single.isAborted, isTrue);
      expect(find.text('a.pdf'), findsNothing);
      expect(find.text('Sent'), findsNothing);
      expect(service.isRunning, isFalse);

      await unmount(tester);
    });

    testWidgets('that failed says why, and starts again', (tester) async {
      await sendFiles(tester, [localFile('a.pdf')]);
      api.uploads.single.fail(const ApiException.network('gone'));
      await settle(tester);

      expect(
        find.text('Not sent: the connection to Passel broke. Start again.'),
        findsOneWidget,
      );
      expect(service.isRunning, isFalse);

      await tester.tap(find.text('Start again'));
      await settle(tester);
      expect(api.uploads, hasLength(2));
      expect(find.text('0 bytes of 1000 bytes'), findsOneWidget);

      await unmount(tester);
    });

    testWidgets('the API will not take can only be removed', (tester) async {
      await sendFiles(tester, [localFile('a.pdf', size: null)]);
      api.uploads.single.fail(
        ApiException.fromResponse(413, fixture('problems/file-too-large.json')),
      );
      await settle(tester);

      expect(
        find.text('Not sent: this file is over 100 MB, the most Passel takes.'),
        findsOneWidget,
      );
      expect(find.text('Start again'), findsNothing);

      await tester.tap(find.text('Remove'));
      await settle(tester);
      expect(find.text('a.pdf'), findsNothing);

      await unmount(tester);
    });

    testWidgets('that failed with others goes again with them', (tester) async {
      await sendFiles(tester, [localFile('a.pdf'), localFile('b.pdf')]);
      api.uploads.single.fail(tooManyRequests(20));
      await settle(tester);

      expect(find.text('2 files need another try'), findsOneWidget);
      await tester.tap(find.text('Try all again'));
      await settle(tester);

      expect(api.uploads, hasLength(2));
      expect(find.text('1 more file waits'), findsOneWidget);

      await unmount(tester);
    });

    testWidgets('only the user can decide about is not tried with all', (
      tester,
    ) async {
      // Room for every card at once
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await sendFiles(tester, [localFile('a.pdf'), localFile('b.pdf')]);
      await uploaded(tester, 'u1');
      api.sendRequests.last.fail(const ApiException.network('gone'));
      await settle(tester);
      await tester.tap(find.text('Start again'));
      await settle(tester);
      await uploaded(tester, 'u2');
      api.sendRequests.last.fail(const ApiException.network('gone'));
      await settle(tester);

      // The API may have deleted the uploads by now, so its refusal no longer says that they arrived
      now = now.add(const Duration(hours: 2));
      await tester.tap(find.text('Try all again'));
      await settle(tester);
      for (var i = 0; i < 2; i++) {
        api.sendRequests.last.fail(
          ApiException.fromResponse(
            400,
            '{"title":"Invalid","errors":{"uploadId":["No such upload."]}}',
          ),
        );
        await settle(tester);
      }

      expect(find.textContaining("can't tell whether"), findsNWidgets(2));
      expect(find.text('Try all again'), findsNothing);

      await unmount(tester);
    });

    testWidgets('keeps Back from closing the app', (tester) async {
      await sendFiles(tester, [localFile('a.pdf')]);

      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(phone.movedToBack, 1);
      expect(find.text('a.pdf'), findsOneWidget);

      await uploaded(tester, 'u1');
      await sent(tester, 'f1', 'a.pdf');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(phone.movedToBack, 1, reason: 'Back is as usual again');

      await unmount(tester);
    });

    void leave(WidgetTester tester) {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    void comeBack(WidgetTester tester) {
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    testWidgets('goes on when the user leaves, and says so', (tester) async {
      await sendFiles(tester, [localFile('a.pdf')]);
      expect(
        find.text(
          'It carries on if you leave Passel, but not if you close it.',
        ),
        findsOneWidget,
      );

      leave(tester);
      await tester.pump(const Duration(minutes: 2));
      expect(service.isRunning, isTrue);
      expect(api.uploads.single.isAborted, isFalse);

      await uploaded(tester, 'u1');
      await sent(tester, 'f1', 'a.pdf');
      expect(service.isRunning, isFalse);
      expect(service.failed, isNull);

      comeBack(tester);
      await settle(tester);
      await unmount(tester);
    });

    testWidgets('that Android stopped says so, here and in a notification', (
      tester,
    ) async {
      await sendFiles(tester, [localFile('a.pdf')], isAllowed: false);
      expect(find.text('Keep Passel open until it has gone.'), findsOneWidget);
      expect(phone.screenOn, [true]);

      leave(tester);
      api.uploads.single.fail(const ApiException.network('gone'));
      await tester.pump();
      expect(service.failed, "Couldn't finish sending a file");

      comeBack(tester);
      await settle(tester);
      expect(service.failed, isNull);
      expect(phone.screenOn, [true, false]);
      expect(
        find.textContaining('Android stopped the upload while Passel'),
        findsOneWidget,
      );

      await unmount(tester);
    });

    testWidgets('lets Android stop with it, whatever page covers the feed', (
      tester,
    ) async {
      await sendFiles(tester, [localFile('a.pdf')]);
      unawaited(
        Navigator.of(tester.element(find.text('a.pdf'))).push(
          MaterialPageRoute<void>(builder: (_) => const Text('Another page')),
        ),
      );
      await settle(tester);
      expect(find.text('Another page'), findsOneWidget);
      expect(find.text('a.pdf'), findsNothing);

      await uploaded(tester, 'u1');
      await sent(tester, 'f1', 'a.pdf');
      expect(service.isRunning, isFalse);

      await unmount(tester);
    });
  });

  group('a received file', () {
    testWidgets('has its name, size and type, and is saved', (tester) async {
      await pumpFeed(tester, [
        file('f1', name: 'menu.pdf', size: 5 * 1024 * 1024),
      ]);

      expect(find.text('menu.pdf'), findsOneWidget);
      expect(find.text('PDF, 5 MB'), findsOneWidget);
      expect(find.byIcon(Icons.picture_as_pdf_rounded), findsOneWidget);

      await tester.tap(find.text('Save'));
      await tester.pump();
      final body = StreamController<List<int>>();
      api.downloads.single.succeed(body.stream);
      await tester.pump();
      body.add(List.filled(1024 * 1024, 1));
      await tester.pump();
      await tester.pump();

      expect(find.text('1 MB of 5 MB'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      expect(service.isRunning, isTrue);

      body.add(List.filled(4 * 1024 * 1024, 1));
      unawaited(body.close());
      await settle(tester);

      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
      expect(phone.writers.single.bytes, hasLength(5 * 1024 * 1024));
      expect(service.isRunning, isFalse);

      await unmount(tester);
    });

    testWidgets('that could not be saved says why', (tester) async {
      await pumpFeed(tester, [file('f1', name: 'menu.pdf')]);

      await tester.tap(find.text('Save'));
      await tester.pump();
      api.downloads.single.fail(const ApiException.network('gone'));
      await settle(tester);

      expect(
        find.text('Not saved: the connection to Passel broke. Try again.'),
        findsOneWidget,
      );
      expect(find.text('Saved'), findsNothing);

      await unmount(tester);
    });

    testWidgets('can be stopped while it is fetched to open', (tester) async {
      await pumpFeed(tester, [file('f1', name: 'menu.pdf')]);

      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      expect(find.text('Open'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await unmount(tester);
    });
  });

  testWidgets('a screen reader is told what each control does, and to what', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpFeed(tester, [file('f1', name: 'menu.pdf', size: 4096)]);

    expect(find.bySemanticsLabel('Save menu.pdf'), findsOneWidget);
    expect(find.bySemanticsLabel('Open menu.pdf'), findsOneWidget);

    phone.picks.add(localFile('photo.jpg', size: 4096));
    await openSheet(tester);
    await tester.tap(find.bySemanticsLabel('Pick a file'));
    await settle(tester);
    await tester.tap(sendButton);
    await settle(tester);
    api.uploads.single.sent(1024);
    await tester.pump();

    expect(
      tester.getSemantics(find.bySemanticsLabel('Sending photo.jpg')),
      matchesSemantics(label: 'Sending photo.jpg', value: '25%, 1 KB of 4 KB'),
    );
    expect(find.bySemanticsLabel('Cancel sending photo.jpg'), findsOneWidget);

    api.uploads.single.fail(const ApiException.network('gone'));
    await settle(tester);
    expect(
      find.bySemanticsLabel('Start sending photo.jpg again'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Remove photo.jpg'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.bySemanticsLabel('Save menu.pdf'),
      100,
    );
    await tester.tap(find.bySemanticsLabel('Save menu.pdf'));
    await tester.pump();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Saving menu.pdf')),
      matchesSemantics(label: 'Saving menu.pdf', value: '0%, 0 bytes of 4 KB'),
    );
    expect(find.bySemanticsLabel('Cancel saving menu.pdf'), findsOneWidget);

    semantics.dispose();
    await unmount(tester);
  });

  testWidgets('everything fits a phone with text at twice its size', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await pumpFeed(tester, [
      file('f1', name: '${'A very long name ' * 12}.pdf'),
    ]);
    await share(
      tester,
      Share.files([
        localFile('${'Another long name ' * 10}.pdf'),
        localFile('film.mp4', size: maxFileSize + 1),
        localFile('b.pdf'),
      ], unreadable: 1),
    );
    await tester.tap(sendButton);
    await settle(tester);
    api.uploads.single.fail(const ApiException.network('gone'));
    await settle(tester);

    // An overflow fails the test by itself
    await tester.scrollUntilVisible(find.text('Save'), 200);
    await tester.pump();

    await unmount(tester);
  });

  group('a size', () {
    test('is said in binary units, short', () {
      for (final (bytes, text) in [
        (0, '0 bytes'),
        (1, '1 byte'),
        (1023, '1023 bytes'),
        (1024, '1 KB'),
        (3500, '3.4 KB'),
        (182044, '178 KB'),
        (1024 * 1024 - 1, '1 MB'),
        (maxFileSize, '100 MB'),
        (1024 * 1024 * 1024, '1 GB'),
      ]) {
        expect(formatSize(bytes), text);
      }
    });
  });

  test('a type looks like what it is, whatever the API could tell', () {
    for (final (type, name, label) in [
      ('image/png', 'a.png', 'Image'),
      ('video/mp4', 'a', 'Video'),
      ('audio/mpeg', 'a.mp3', 'Audio'),
      ('application/pdf', 'a.pdf', 'PDF'),
      ('text/plain', 'a.txt', 'Text'),
      ('application/zip', 'a.zip', 'Archive'),
      ('application/zip', 'Report.DOCX', 'Document'),
      ('application/zip', 'a.xlsx', 'Spreadsheet'),
      ('text/plain', 'a.csv', 'Spreadsheet'),
      ('application/zip', 'a.pptx', 'Presentation'),
      ('application/zip', 'a.apk', 'Android app'),
      ('application/octet-stream', 'a.bin', 'File'),
      (null, 'a', 'File'),
    ]) {
      expect(fileLook(type, name).label, label, reason: '$type $name');
    }
  });
}
