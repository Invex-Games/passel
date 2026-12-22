import 'dart:async';

import 'package:passel/files/transfer_service.dart';

/// Android's foreground service, driven by the test.
final class FakeTransferService implements TransferService {
  /// Whether Android lets it run.
  bool isAllowed = true;

  /// When set, Android's answer waits for it.
  Completer<void>? answering;

  /// What was asked of it, in order.
  final List<TransferNotice> notices = [];
  int stops = 0;
  bool isRunning = false;

  /// What the user is told failed, or null when nothing is.
  String? failed;

  /// How often the user was told.
  int tells = 0;

  final _stopped = StreamController<void>.broadcast(sync: true);

  /// Android ends it.
  void end() {
    isRunning = false;
    _stopped.add(null);
  }

  @override
  Stream<void> get stopped => _stopped.stream;

  @override
  Future<bool> keep(TransferNotice notice) async {
    notices.add(notice);
    await answering?.future;
    return isRunning = isAllowed;
  }

  @override
  Future<void> stop() async {
    stops++;
    isRunning = false;
  }

  @override
  Future<void> tellFailed(String title) async {
    tells++;
    failed = title;
  }

  @override
  Future<void> forgetFailed() async => failed = null;
}
