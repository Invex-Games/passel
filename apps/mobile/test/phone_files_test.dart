import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/uploads.dart';
import 'package:passel/files/phone_files.dart';

/// The Dart side of the channel to PhoneFiles.kt, against a stand-in for the Kotlin side.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const files = PlatformPhoneFiles();

  late List<MethodCall> calls;

  /// Answers each call with what [answer] gives for it.
  void platform(Object? Function(MethodCall call) answer) {
    calls = [];
    messenger.setMockMethodCallHandler(filesChannel, (call) async {
      calls.add(call);
      return answer(call);
    });
  }

  Never refuse(String code) => throw PlatformException(code: code);

  Matcher problem(PhoneFileProblem problem) => throwsA(
    isA<PhoneFileException>().having((e) => e.problem, 'problem', problem),
  );

  tearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));

  group('picking', () {
    test('answers with the file, under a name the API takes', () async {
      platform(
        (_) => {
          'uri': 'content://com.example/1',
          'name': 'Pictures/a\tb.jpg',
          'size': 12,
          'type': 'image/jpeg',
          'extension': 'jpg',
        },
      );

      final file = (await files.pick())!;

      expect(calls.single.method, 'pick');
      expect(file.uri, 'content://com.example/1');
      expect(file.name, 'a_b.jpg');
      expect(file.size, 12);
      expect(file.mediaType, 'image/jpeg');
    });

    test('a file the other app says nothing of is still one', () async {
      platform(
        (_) => {
          'uri': 'content://com.example/1',
          'name': null,
          'size': -1,
          'type': null,
          'extension': null,
        },
      );

      final file = (await files.pick())!;

      expect(file.name, 'file');
      expect(file.size, isNull);
      expect(file.isTooLarge, isFalse);
    });

    test('is null when the user picks nothing', () async {
      platform((_) => null);
      expect(await files.pick(), isNull);
    });

    test('says when there is no picker, or it is open already', () async {
      platform((_) => refuse('no-app'));
      await expectLater(files.pick(), problem(PhoneFileProblem.noApp));

      platform((_) => refuse('busy'));
      await expectLater(files.pick(), problem(PhoneFileProblem.busy));
    });
  });

  test('a file is too large only past 100 MB', () {
    LocalFile sized(int size) =>
        LocalFile(uri: 'content://a', name: 'a', size: size);

    expect(sized(maxFileSize).isTooLarge, isFalse);
    expect(sized(maxFileSize + 1).isTooLarge, isTrue);
  });

  group('reading a file to send', () {
    const file = LocalFile(uri: 'content://com.example/1', name: 'a');

    test('goes a part at a time, and closes', () async {
      final parts = [
        Uint8List.fromList([1, 2]),
        Uint8List.fromList([3]),
        null,
      ];
      platform(
        (call) => switch (call.method) {
          'open' => {'handle': 7, 'length': 3},
          'read' => parts.removeAt(0),
          _ => null,
        },
      );

      final reader = await files.source(file).open();
      expect(reader.length, 3);
      expect(await reader.read(), [1, 2]);
      expect(await reader.read(), [3]);
      expect(await reader.read(), isNull);
      await reader.close();

      expect(calls.first.arguments, {'uri': 'content://com.example/1'});
      expect(calls[1].arguments, {'handle': 7, 'most': 256 * 1024});
      expect(calls.last.method, 'close');
      expect(calls.last.arguments, {'handle': 7});
    });

    test('says when it can not be read, and closing never throws', () async {
      platform(
        (call) => call.method == 'open'
            ? {'handle': 7, 'length': null}
            : refuse('unreadable'),
      );

      final reader = await files.source(file).open();
      expect(reader.length, isNull);
      await expectLater(reader.read(), problem(PhoneFileProblem.unreadable));
      await reader.close();
    });
  });

  group('writing a received file', () {
    test('goes where the user chooses', () async {
      platform((call) => call.method == 'save' ? 3 : null);

      final writer = (await files.save('menu.pdf'))!;
      await writer.write(Uint8List.fromList([1, 2]));
      await writer.finish();

      expect(calls.map((c) => c.method), ['save', 'write', 'finish']);
      expect(calls.map((c) => c.arguments), [
        {'name': 'menu.pdf'},
        {
          'handle': 3,
          'bytes': [1, 2],
        },
        {'handle': 3},
      ]);
    });

    test('is null when the user chooses nowhere', () async {
      platform((_) => null);
      expect(await files.save('menu.pdf'), isNull);
    });

    test('says when there is no space or no way to write', () async {
      platform((call) => call.method == 'save' ? 3 : refuse('no-space'));
      final writer = (await files.save('menu.pdf'))!;
      await expectLater(
        writer.write(Uint8List(1)),
        problem(PhoneFileProblem.noSpace),
      );
      // Giving it up can't fail again
      await writer.discard();

      platform(
        (call) => call.method == 'copyToOpen' ? 4 : refuse('unwritable'),
      );
      final copy = await files.copyToOpen('f1', 'menu.pdf');
      expect(calls.single.arguments, {'id': 'f1', 'name': 'menu.pdf'});
      await expectLater(copy.finish(), problem(PhoneFileProblem.unwritable));
    });
  });

  test('opening says whether there is a copy, and an app for it', () async {
    for (final (answer, result) in [
      ('opened', ViewResult.opened),
      ('missing', ViewResult.missing),
      ('no-app', ViewResult.noApp),
      ('android-app', ViewResult.androidApp),
    ]) {
      platform((_) => answer);
      expect(await files.view('f1', 'a.pdf', 'application/pdf'), result);
      expect(calls.single.arguments, {
        'id': 'f1',
        'name': 'a.pdf',
        'mediaType': 'application/pdf',
      });
    }
  });

  test('one copy goes by starting it again and giving that up', () async {
    platform((call) => call.method == 'copyToOpen' ? 5 : null);

    await files.forgetCopy('f1');

    expect(calls.map((c) => c.method), ['copyToOpen', 'discard']);
    expect(calls.first.arguments, containsPair('id', 'f1'));
    expect(calls.last.arguments, {'handle': 5});

    platform((_) => refuse('unwritable'));
    await files.forgetCopy('f1');
  });

  test('what the user can do nothing about fails quietly', () async {
    platform((_) => refuse('unwritable'));

    await files.forgetOpened();
    await files.keepScreenOn(true);
    await files.moveToBack();

    expect(calls.map((c) => c.method), [
      'forgetOpened',
      'keepScreenOn',
      'moveToBack',
    ]);
    expect(calls[1].arguments, {'on': true});
  });

  test('an error says nothing of which file', () {
    expect(
      '${const PhoneFileException(PhoneFileProblem.unreadable)}',
      'PhoneFileException(unreadable)',
    );
  });

  test('without the platform, no app does it', () async {
    await expectLater(files.pick(), problem(PhoneFileProblem.noApp));
    await files.forgetOpened();
  });
}
