import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The channel to `Transfers.kt`.
const transfersChannel = MethodChannel('link.passel.app/transfers');

/// What Android's notification says of the files on their way. It never says which files they are.
typedef TransferNotice = ({
  String title,

  /// How far they are, from 0 to 100, or null when that can't be told.
  int? percent,

  /// What to say if the app is closed before they are done.
  String failed,
});

/// What the app needs of Android to go on with a file once the user has left it.
abstract interface class TransferService {
  /// Keeps the app running, and on the network, with [notice] on show, until [stop]. To be called again
  /// while anything moves, or the phone may sleep in between. Answers whether Android lets it.
  Future<bool> keep(TransferNotice notice);

  /// Nothing is on its way any more.
  Future<void> stop();

  /// Tells the user that something didn't get through, in the place of what was told before.
  Future<void> tellFailed(String title);

  /// Takes back what [tellFailed] said.
  Future<void> forgetFailed();

  /// Android has ended what [keep] started, for example because its time is up.
  Stream<void> get stopped;
}

/// [TransferService] over the platform channel.
final class PlatformTransferService implements TransferService {
  PlatformTransferService([this._channel = transfersChannel]) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'stopped') _stopped.add(null);
    });
  }

  final MethodChannel _channel;
  final _stopped = StreamController<void>.broadcast();

  @override
  Stream<void> get stopped => _stopped.stream;

  @override
  Future<bool> keep(TransferNotice notice) async =>
      await _call<bool>('keep', {
        'title': notice.title,
        'percent': notice.percent,
        'failed': notice.failed,
      }) ??
      false;

  @override
  Future<void> stop() => _call<void>('stop');

  @override
  Future<void> tellFailed(String title) =>
      _call<void>('tellFailed', {'title': title});

  @override
  Future<void> forgetFailed() => _call<void>('forgetFailed');

  /// Null when Android can't do it: the transfer goes on all the same while the app is open.
  Future<T?> _call<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      // Not on Android, or in a test with no handler
      return null;
    }
  }
}

/// Android's service; tests replace it.
final transferServiceProvider = Provider<TransferService>(
  (ref) => PlatformTransferService(),
);
