import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The channel to `MainActivity`, which holds the text and subject of the last `ACTION_SEND` of
/// `text/plain` until Dart takes them.
const shareChannel = MethodChannel('link.passel.app/share');

/// What another app shared: its text, and the subject it sent with it, if any, such as the title of
/// a page Chrome shares. The subject is as the app sent it: `Outgoing.fromText` decides whether it
/// becomes a link's title.
final class Share {
  const Share(this.text, {this.subject});

  final String text;
  final String? subject;

  @override
  bool operator ==(Object other) =>
      other is Share && other.text == text && other.subject == subject;

  @override
  int get hashCode => Object.hash(text, subject);

  @override
  String toString() => 'Share($text, subject: $subject)';
}

/// What other apps share to Passel, in order: what the app was started with, then each share while
/// it runs. The stream buffers until it is listened to, so a share that starts the app waits for the
/// feed to be on screen.
Stream<Share> platformShares({MethodChannel channel = shareChannel}) {
  final controller = StreamController<Share>();

  Future<void> take() async {
    try {
      final share = await channel.invokeMapMethod<String, String?>('takeShare');
      final text = share?['text'];
      if (text != null && text.isNotEmpty) {
        controller.add(Share(text, subject: share?['subject']));
      }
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
final sharesProvider = Provider<Stream<Share>>((ref) => platformShares());
