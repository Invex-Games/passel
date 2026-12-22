import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:passel/files/transfer_service.dart';

/// The channel to `Transfers.kt`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  const notice = (
    title: 'Sending a file',
    percent: 40,
    failed: "Couldn't finish sending a file",
  );

  void answer(Object? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(transfersChannel, (call) async {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(() => calls = []);
  tearDown(() => messenger.setMockMethodCallHandler(transfersChannel, null));

  test('hands Android what to show, and hears whether it may go on', () async {
    answer((_) => true);
    final service = PlatformTransferService();
    expect(await service.keep(notice), isTrue);
    expect(calls.single.method, 'keep');
    expect(calls.single.arguments, {
      'title': 'Sending a file',
      'percent': 40,
      'failed': "Couldn't finish sending a file",
    });

    answer((_) => false);
    expect(await service.keep(notice), isFalse);
  });

  test('says when it is over, and what failed', () async {
    answer((_) => null);
    final service = PlatformTransferService();
    await service.stop();
    await service.tellFailed('Title');
    await service.forgetFailed();

    expect(calls.map((c) => c.method), ['stop', 'tellFailed', 'forgetFailed']);
    expect(calls[1].arguments, {'title': 'Title'});
  });

  test('may not go on when Android fails, or is not there', () async {
    answer((_) => throw PlatformException(code: 'error'));
    expect(await PlatformTransferService().keep(notice), isFalse);

    messenger.setMockMethodCallHandler(transfersChannel, null);
    expect(await PlatformTransferService().keep(notice), isFalse);
    await PlatformTransferService().stop();
  });

  test('hears that Android has ended it', () async {
    final service = PlatformTransferService();
    final stopped = service.stopped.first;
    await messenger.handlePlatformMessage(
      transfersChannel.name,
      transfersChannel.codec.encodeMethodCall(const MethodCall('stopped')),
      (_) {},
    );
    await stopped;
  });
}
