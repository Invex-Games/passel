import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/share/share_intents.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(shareChannel, null));

  // MainActivity's side: hands over each pending share once
  List<Map<String, String?>> pendingIn(List<Map<String, String?>> pending) {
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

  test('shares nothing where the platform has no channel', () async {
    final shares = <Share>[];
    final errors = <Object>[];
    platformShares().listen(shares.add, onError: errors.add);
    await pumpEventQueue();

    expect(shares, isEmpty);
    expect(errors, isEmpty);
  });
}
