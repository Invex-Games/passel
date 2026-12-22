import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/share/share_intents.dart';

/// What `MainActivity` hands over for a share of files.
Map<String, Object?> sharedFiles(List<Object?> files, {int unreadable = 0}) => {
  'files': files,
  'unreadable': unreadable,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(shareChannel, null));

  // MainActivity's side: hands over each pending share once
  List<Map<String, Object?>> pendingIn(List<Map<String, Object?>> pending) {
    messenger.setMockMethodCallHandler(shareChannel, (call) async {
      expect(call.method, 'takeShare');
      return pending.isEmpty ? null : pending.removeAt(0);
    });
    return pending;
  }

  Future<void> platformSays(String method) => messenger.handlePlatformMessage(
    shareChannel.name,
    shareChannel.codec.encodeMethodCall(MethodCall(method)),
    (_) {},
  );

  test('takes the share the app started with, then each one after', () async {
    final pending = pendingIn([
      {'text': 'https://example.com/first', 'subject': 'First page'},
    ]);
    final shares = <Share>[];
    platformShares().listen(shares.add);
    await pumpEventQueue();

    expect(shares, [
      const Share('https://example.com/first', subject: 'First page'),
    ]);

    // A share with no subject has none, whatever the last one had
    pending.add({'text': 'Second', 'subject': null});
    await platformSays('shared');
    await pumpEventQueue();

    expect(shares, [
      const Share('https://example.com/first', subject: 'First page'),
      const Share('Second'),
    ]);
  });

  test('a start with nothing shared adds nothing', () async {
    pendingIn([]);
    final shares = <Share>[];
    platformShares().listen(shares.add);
    await pumpEventQueue();

    expect(shares, isEmpty);
  });

  test('keeps a share that arrives before anything listens', () async {
    pendingIn([
      {'text': 'Early'},
    ]);
    final stream = platformShares();
    await pumpEventQueue();

    expect(await stream.first, const Share('Early'));
  });

  test('takes shared files, in order, each under a name to send', () async {
    pendingIn([
      sharedFiles([
        {
          'uri': 'content://com.example/1',
          'name': 'one.jpg',
          'size': 12,
          'type': 'image/jpeg',
          'extension': 'jpg',
        },
        {
          'uri': 'content://com.example/2',
          'name': null,
          'size': null,
          'type': 'image/png',
          'extension': 'png',
        },
      ], unreadable: 1),
    ]);

    final share = await platformShares().first;

    expect(share.isFiles, isTrue);
    expect(share.files.map((f) => (f.uri, f.name, f.size, f.mediaType)), [
      ('content://com.example/1', 'one.jpg', 12, 'image/jpeg'),
      ('content://com.example/2', 'file.png', null, 'image/png'),
    ]);
    expect(share.unreadable, 1);
    expect('$share', isNot(contains('one')), reason: 'names are never logged');
  });

  test('files that can not be read are still a share, to say so', () async {
    pendingIn([sharedFiles([], unreadable: 2)]);

    final share = await platformShares().first;

    expect(share.isFiles, isTrue);
    expect(share.files, isEmpty);
    expect(share.unreadable, 2);
  });

  test('a share slow to be described never replaces a newer one', () async {
    final slow = Completer<Object?>();
    final answers = <Future<Object?>>[
      slow.future,
      Future.value({'text': 'Newer'}),
      Future.value({'text': 'Newest'}),
    ];
    messenger.setMockMethodCallHandler(
      shareChannel,
      (_) => answers.removeAt(0),
    );
    final shares = <Share>[];
    platformShares().listen(shares.add);
    await platformSays('shared');
    await pumpEventQueue();

    slow.complete(
      sharedFiles([
        {
          'uri': 'content://com.example/1',
          'name': 'old.jpg',
          'size': 12,
          'type': 'image/jpeg',
          'extension': 'jpg',
        },
      ]),
    );
    await pumpEventQueue();
    await platformSays('shared');
    await pumpEventQueue();

    expect(shares, const [Share('Newer'), Share('Newest')]);
  });

  test('shares nothing where the platform has no channel', () async {
    final shares = <Share>[];
    final errors = <Object>[];
    platformShares().listen(shares.add, onError: errors.add);
    await pumpEventQueue();

    expect(shares, isEmpty);
    expect(errors, isEmpty);
  });
}
