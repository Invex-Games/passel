import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

/// FCM as the app uses it. A build without the Firebase options, and a test, use [NoPushMessaging].
abstract interface class PushMessaging {
  /// Whether pushes can reach this installation at all.
  bool get available;

  /// This installation's FCM registration token, or null when FCM gives none (no Google Play
  /// services, for example). May throw.
  Future<String?> token();

  /// Each new token FCM gives this installation after [token]'s.
  Stream<String> get tokenRefreshes;

  /// The `data` of each push that arrives while the app is in the foreground. In the background a
  /// push goes to lib/push/background.dart instead.
  Stream<Map<String, Object?>> get foregroundMessages;

  /// Forgets this installation's token, so the next [token] is a new one. May throw.
  Future<void> deleteToken();
}

/// No push: what a build without the Firebase options has.
final class NoPushMessaging implements PushMessaging {
  const NoPushMessaging();

  @override
  bool get available => false;

  @override
  Future<String?> token() async => null;

  @override
  Stream<String> get tokenRefreshes => const Stream.empty();

  @override
  Stream<Map<String, Object?>> get foregroundMessages => const Stream.empty();

  @override
  Future<void> deleteToken() async {}
}

/// FCM through firebase_messaging, once [startFirebase] has started Firebase.
///
/// It uses FCM registration tokens, which firebase_messaging 17 marks deprecated in favour of
/// registration by Firebase installation id: the API sends to registration tokens, as its contract
/// says (docs/api/README.md, "Push tokens"), so moving is a change on both sides.
final class FirebasePushMessaging implements PushMessaging {
  const FirebasePushMessaging();

  @override
  bool get available => true;

  @override
  // ignore: deprecated_member_use
  Future<String?> token() => FirebaseMessaging.instance.getToken();

  @override
  Stream<String> get tokenRefreshes =>
      // ignore: deprecated_member_use
      FirebaseMessaging.instance.onTokenRefresh;

  @override
  Stream<Map<String, Object?>> get foregroundMessages =>
      FirebaseMessaging.onMessage.map((message) => message.data);

  @override
  // ignore: deprecated_member_use
  Future<void> deleteToken() => FirebaseMessaging.instance.deleteToken();
}

/// Starts Firebase from the string resources the build wrote (android/app/build.gradle.kts). False
/// when it can't, which leaves push off for this run.
Future<bool> startFirebase() async {
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    return true;
  } on Object {
    return false;
  }
}
