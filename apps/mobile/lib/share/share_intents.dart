import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The channel to `MainActivity`, which holds the text of the last `ACTION_SEND` of `text/plain`
/// until Dart takes it.
const shareChannel = MethodChannel('link.passel.app/share');

/// The text other apps share to Passel, in order: what the app was started with, then each share
/// while it runs. The stream buffers until it is listened to, so a share that starts the app waits
/// for the feed to be on screen.
Stream<String> platformShares({MethodChannel channel = shareChannel}) {
  final controller = StreamController<String>();

  Future<void> take() async {
    try {
      final text = await channel.invokeMethod<String>('takeShare');
      if (text != null && text.isNotEmpty) controller.add(text);
    } on MissingPluginException {
      // Not on Android, or in a test with no handler: nothing is ever shared
    }
  }

  // "shared" only says there's more: Dart takes it, so a share is read once however it arrives
  channel.setMethodCallHandler((call) async {
    if (call.method == 'shared') await take();
  });

  take();

  return controller.stream;
}

/// The shares to open the send sheet with; tests replace it.
final sharesProvider = Provider<Stream<String>>((ref) => platformShares());
