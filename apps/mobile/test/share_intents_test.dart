import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/share/share_intents.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(shareChannel, null));

  // MainActivity's side: hands over each pending share once
  List<String?> pendingIn(List<String?> pending) {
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
    final pending = pendingIn(['https://example.com/first']);
    final shares = <String>[];
    platformShares().listen(shares.add);
    await pumpEventQueue();

    expect(shares, ['https://example.com/first']);

    pending.add('Second');
    await platformSays('shared');
    await pumpEventQueue();

    expect(shares, ['https://example.com/first', 'Second']);
  });

  test('a start with nothing shared adds nothing', () async {
    pendingIn([]);
    final shares = <String>[];
    platformShares().listen(shares.add);
    await pumpEventQueue();

    expect(shares, isEmpty);
  });

  test('keeps a share that arrives before anything listens', () async {
    pendingIn(['Early']);
    final stream = platformShares();
    await pumpEventQueue();

    expect(await stream.first, 'Early');
  });

  test('shares nothing where the platform has no channel', () async {
    final shares = <String>[];
    final errors = <Object>[];
    platformShares().listen(shares.add, onError: errors.add);
    await pumpEventQueue();

    expect(shares, isEmpty);
    expect(errors, isEmpty);
  });
}
