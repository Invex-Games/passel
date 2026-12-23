import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'api/passel_api.dart';
import 'auth/auth_api.dart';
import 'auth/auth_controller.dart';
import 'auth/auth_state.dart';
import 'auth/google_id_tokens.dart';
import 'auth/token_store.dart';
import 'feed/feed_controller.dart';
import 'feed/feed_state.dart';
import 'feed/item_deletions.dart';
import 'files/background_transfers.dart';
import 'files/file_downloads.dart';
import 'files/file_sends.dart';
import 'files/thumbnails.dart';
import 'push/deleted_items.dart';
import 'push/item_notifications.dart';
import 'push/messaging.dart';
import 'push/notifications.dart';
import 'push/push_registration.dart';
import 'push/push_store.dart';

/// The API's origin, a build value: `--dart-define=PASSEL_API_URL=http://10.0.2.2:5080`. The default
/// is the emulator's address for the host, on the API's fixed port under Aspire (5080).
const apiUrl = String.fromEnvironment(
  'PASSEL_API_URL',
  defaultValue: 'http://10.0.2.2:5080',
);

/// The development user, a build value: `--dart-define=PASSEL_DEV_USER=dev`. With nothing configured,
/// every client is the same user, `dev`. Used only under [SignInMode.dev].
const devUser = String.fromEnvironment('PASSEL_DEV_USER', defaultValue: 'dev');

/// The development device, a build value: `--dart-define=PASSEL_DEV_DEVICE=android`, sent as
/// `Authorization: Dev <user> <device>` so the debug build is a device of its own, which can set a
/// push token and be pushed to (docs/api/README.md, "Under the development scheme"). Empty sends
/// `Dev <user>` alone, with no device. Used only under [SignInMode.dev].
const devDevice = String.fromEnvironment(
  'PASSEL_DEV_DEVICE',
  defaultValue: 'android',
);

/// The Google client id that ID tokens are issued for, a build value:
/// `--dart-define=PASSEL_GOOGLE_SERVER_CLIENT_ID=<the web client's id>`. Google's Android sign-in calls
/// it the server client id; it is the `GOOGLE_WEB_CLIENT_ID` repository variable (decision 0014).
const googleServerClientId = String.fromEnvironment(
  'PASSEL_GOOGLE_SERVER_CLIENT_ID',
);

/// Google sign-in when the build has a client id. Without one, a debug or profile build keeps the
/// development scheme and a release build can't sign in: it never falls back to `Dev`.
SignInMode signInModeFor({
  required String serverClientId,
  required bool release,
}) => serverClientId.isNotEmpty
    ? SignInMode.google
    : release
    ? SignInMode.notConfigured
    : SignInMode.dev;

final signInModeProvider = Provider<SignInMode>(
  (ref) => signInModeFor(
    serverClientId: googleServerClientId,
    release: kReleaseMode,
  ),
);

final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

final authApiProvider = Provider<AuthApi>(
  (ref) => HttpAuthApi(
    client: ref.watch(httpClientProvider),
    baseUri: Uri.parse(apiUrl),
  ),
);

final tokenStoreProvider = Provider<TokenStore>((ref) => SecureTokenStore());

final googleIdTokensProvider = Provider<GoogleIdTokens>(
  (ref) => PlatformGoogleIdTokens(serverClientId: googleServerClientId),
);

final _appClock = Stopwatch()..start();

/// The time since the app started, which the wall clock's changes don't move: access tokens expire
/// by it. Tests replace it.
final monotonicClockProvider = Provider<Duration Function()>(
  (ref) =>
      () => _appClock.elapsed,
);

/// The date and time. Unlike [monotonicClockProvider] it moves on while the phone sleeps, but the
/// user or the network can change it. Tests replace it.
final wallClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The randomness for sign-in nonces.
final secureRandomProvider = Provider<Random>((ref) => Random.secure());

final authProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

final passelApiProvider = Provider<PasselApi>(
  (ref) => HttpPasselApi(
    client: ref.watch(httpClientProvider),
    baseUri: Uri.parse(apiUrl),
    credentials: ref.watch(authProvider.notifier),
  ),
);

/// The session the feed belongs to: null when signed out. The feed starts again when it changes.
final sessionProvider = Provider<int?>(
  (ref) => switch (ref.watch(authProvider)) {
    AuthSignedIn(:final session) => session,
    _ => null,
  },
);

/// Whether the app knows it is signed out: false while the stored session is still being read, when
/// [sessionProvider] is null too.
final signedOutProvider = Provider<bool>(
  (ref) => switch (ref.watch(authProvider)) {
    AuthStarting() || AuthSignedIn() => false,
    _ => true,
  },
);

/// The randomness for reconnection jitter and backoff; tests replace it with a seeded one.
final randomProvider = Provider<Random>((ref) => Random());

final feedProvider = NotifierProvider<FeedController, FeedState>(
  FeedController.new,
);

/// The items being deleted, and those that couldn't be, by their id.
final itemDeletionsProvider =
    NotifierProvider<ItemDeletions, Map<String, ItemDeletion>>(
      ItemDeletions.new,
    );

/// The files on their way from this phone.
final fileSendsProvider = NotifierProvider<FileSends, FileSendsState>(
  FileSends.new,
);

/// The received files being saved or opened, by their item's id.
final fileDownloadsProvider =
    NotifierProvider<FileDownloads, Map<String, DownloadStatus>>(
      FileDownloads.new,
    );

/// Lets the files on their way go on in the background, for as long as the app runs. True while Android
/// doesn't, so that they need Passel to stay open.
final backgroundTransfersProvider = NotifierProvider<BackgroundTransfers, bool>(
  BackgroundTransfers.new,
);

/// The small pictures of the image files in the feed, by their item's id.
final thumbnailsProvider = NotifierProvider<Thumbnails, Map<String, Uint8List>>(
  Thumbnails.new,
);

/// Whether a file is on its way, either way: Back doesn't close the app then.
final transferringProvider = Provider<bool>(
  (ref) =>
      ref.watch(fileSendsProvider.select((sends) => sends.isBusy)) ||
      ref.watch(
        fileDownloadsProvider.select(
          (downloads) => downloads.values.any((d) => d is Downloading),
        ),
      ),
);

/// FCM, when the build has the Firebase options and Firebase started: `main` puts it in place. No
/// push otherwise, and in tests.
final pushMessagingProvider = Provider<PushMessaging>(
  (ref) => const NoPushMessaging(),
);

/// The app's notifications: only with push, since nothing else shows one.
final localNotificationsProvider = Provider<LocalNotifications>(
  (ref) => ref.watch(pushMessagingProvider).available
      ? PlatformLocalNotifications()
      : const NoLocalNotifications(),
);

final pushStoreProvider = Provider<PushStore>((ref) => SecurePushStore());

final deletedItemsProvider = Provider<DeletedItems>(
  (ref) => FileDeletedItems(),
);

/// The notifications of new items, which go when their items do or the app opens. Null without push:
/// there are none.
final itemNotificationsProvider = Provider<ItemNotifications?>(
  (ref) => ref.watch(pushMessagingProvider).available
      ? ItemNotifications(
          store: ref.watch(pushStoreProvider),
          deletedItems: ref.watch(deletedItemsProvider),
          notifications: ref.watch(localNotificationsProvider),
        )
      : null,
);

final deviceNamesProvider = Provider<DeviceNames>(
  (ref) => const PlatformDeviceNames(),
);

/// This installation's device and its pushes, for as long as the app runs.
final pushProvider = NotifierProvider<PushRegistration, PushState>(
  PushRegistration.new,
);
