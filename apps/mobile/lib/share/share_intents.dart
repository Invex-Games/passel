import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../files/phone_files.dart';

/// The channel to `MainActivity`, which holds what the last `ACTION_SEND` or `ACTION_SEND_MULTIPLE`
/// carried until Dart takes it.
const shareChannel = MethodChannel('link.passel.app/share');

/// What another app shared: files, or its text, and the subject it sent with that, if any, such as
/// the title of a page Chrome shares. The subject is as the app sent it: `Outgoing.fromText`
/// decides whether it becomes a link's title.
final class Share {
  const Share(this.text, {this.subject}) : files = const [], unreadable = 0;

  /// Files, and how many more were shared that Passel can't read.
  const Share.files(this.files, {this.unreadable = 0})
    : text = '',
      subject = null;

  final String text;
  final String? subject;
  final List<LocalFile> files;
  final int unreadable;

  /// Whether files were shared, rather than text.
  bool get isFiles => files.isNotEmpty || unreadable > 0;

  @override
  bool operator ==(Object other) =>
      other is Share &&
      other.text == text &&
      other.subject == subject &&
      other.unreadable == unreadable &&
      listEquals(other.files, files);

  @override
  int get hashCode =>
      Object.hash(text, subject, unreadable, Object.hashAll(files));

  @override
  String toString() => isFiles
      ? 'Share.files(${files.length}, unreadable: $unreadable)'
      : 'Share($text, subject: $subject)';
}

/// What other apps share to Passel, in order: what the app was started with, then each share while
/// it runs. The stream buffers until it is listened to, so a share that starts the app waits for the
/// feed to be on screen.
Stream<Share> platformShares({MethodChannel channel = shareChannel}) {
  final controller = StreamController<Share>();
  var asked = 0;
  var newest = 0;

  Future<void> take() async {
    final turn = ++asked;
    // An app may be slow to describe the files it shared: a newer share that came first stays
    void add(Share share) {
      if (turn < newest) return;
      newest = turn;
      controller.add(share);
    }

    try {
      final share = await channel.invokeMapMethod<String, Object?>('takeShare');

      switch (share) {
        case {'files': final List<Object?> files, 'unreadable': final int more}:
          final shared = Share.files([
            for (final file in files) ?LocalFile.tryParse(file),
          ], unreadable: more);
          if (shared.isFiles) add(shared);

        case {'text': final String text} when text.isNotEmpty:
          add(Share(text, subject: share['subject'] as String?));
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

/// The share waiting for the send sheet, held for as long as the app runs: the platform's shares are
/// one stream, listened to once, and a share that arrives while the app is signed out waits here
/// until the feed is on screen after sign-in. The newest share replaces one still waiting.
final class ShareInbox extends Notifier<Share?> {
  @override
  Share? build() {
    final subscription = ref.read(sharesProvider).listen((share) {
      state = share;
    });
    ref.onDispose(subscription.cancel);
    return null;
  }

  /// The waiting share, which is then no longer waiting.
  Share? take() {
    final share = state;
    if (share != null) state = null;
    return share;
  }
}

final shareInboxProvider = NotifierProvider<ShareInbox, Share?>(ShareInbox.new);
