import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../api/devices.dart';
import '../api/passel_api.dart';
import '../providers.dart';
import 'deleted_items.dart';
import 'messaging.dart';
import 'notifications.dart';
import 'push_message.dart';
import 'push_store.dart';

/// Where this installation's device and its pushes stand.
final class PushState {
  const PushState({
    this.deviceId,
    this.noDevice = false,
    this.registered = false,
    this.notificationsEnabled,
    this.promptAnswered = true,
  });

  /// This installation's device, once it has described itself to the API.
  final String? deviceId;

  /// The session has no device: the development scheme signs in none.
  final bool noDevice;

  /// Whether the API has this installation's FCM token, so new items are pushed to it.
  final bool registered;

  /// Whether the app may show notifications, or null until it knows.
  final bool? notificationsEnabled;

  /// Whether the user has answered the feed's prompt to turn notifications on.
  final bool promptAnswered;

  /// Whether the feed asks the user to turn notifications on: pushes reach this device but can't be
  /// shown, and the user hasn't said no yet.
  bool get showPrompt =>
      registered && notificationsEnabled == false && !promptAnswered;

  PushState copyWith({
    String? Function()? deviceId,
    bool? noDevice,
    bool? registered,
    bool? Function()? notificationsEnabled,
    bool? promptAnswered,
  }) => PushState(
    deviceId: deviceId == null ? this.deviceId : deviceId(),
    noDevice: noDevice ?? this.noDevice,
    registered: registered ?? this.registered,
    notificationsEnabled: notificationsEnabled == null
        ? this.notificationsEnabled
        : notificationsEnabled(),
    promptAnswered: promptAnswered ?? this.promptAnswered,
  );
}

/// This installation's device and its pushes, following docs/api/README.md ("Devices and push") and
/// decision 0018. It follows the session, however the session starts or ends, so a sign-out from
/// another device, a refused refresh or a deleted account end it as signing out here does:
///
/// - **At each session's start** the device describes itself (`PUT /api/devices/current`) and keeps
///   the id it is given, then sets its FCM token, and sets it again each time FCM rotates it. A 403
///   means the session has no device, as under the development scheme, and nothing more is sent.
///   Any other failure is tried again with backoff, and at once when the app comes back to the
///   foreground.
/// - **A push in the foreground** that is for this device makes the feed reconnect if its stream is
///   down; a live stream brings the change by itself. One that an item was deleted also takes the
///   item's notification away (item_notifications.dart). In the background,
///   lib/push/background.dart acts on the push instead.
/// - **At the session's end** the stored device id is forgotten at once, so a late push for it is
///   dropped, then the list of deleted items, and FCM's token is deleted here, so the next session
///   gets a new one. The API has already deleted its copy: every way of signing out does.
/// - **The token is never logged.**
final class PushRegistration extends Notifier<PushState> {
  /// The first wait before a failed registration is tried again; it doubles up to [maxRetry].
  static const firstRetry = Duration(seconds: 30);
  static const maxRetry = Duration(minutes: 30);

  /// The name sent when Android gives none.
  static const fallbackName = 'Android phone';

  late PasselApi _api;
  late PushMessaging _messaging;
  late LocalNotifications _notifications;
  late PushStore _store;
  late DeletedItems _deletedItems;
  late DeviceNames _names;
  late Random _random;

  // Changes at every session's start and end, so the result of work begun before is dropped
  int _epoch = 0;
  int? _session;
  bool _pending = false;
  int _failures = 0;
  Timer? _retryTimer;
  StreamSubscription<String>? _refreshes;
  StreamSubscription<Map<String, Object?>>? _messages;

  // The writes to the stored device id and the list of deleted items, one at a time. Each writes the
  // device id that is current when it runs, so a session's late write can't land over the next one's
  Future<void> _storeQueue = Future.value();

  // Whether this run has had a session, or has already forgotten an earlier run's device
  bool _startSettled = false;

  // The last session's token deletion, which the next session's token waits for
  Future<void> _forgotten = Future.value();

  // This session's newest FCM token, and the last one the API took. Uploads go one at a time, each
  // sending the newest, so an older token never lands after a newer one
  String? _latestToken;
  String? _sentToken;
  Future<void> _uploads = Future.value();

  @override
  PushState build() {
    _api = ref.read(passelApiProvider);
    _messaging = ref.read(pushMessagingProvider);
    _notifications = ref.read(localNotificationsProvider);
    _store = ref.read(pushStoreProvider);
    _deletedItems = ref.read(deletedItemsProvider);
    _names = ref.read(deviceNamesProvider);
    _random = ref.read(randomProvider);

    ref.onDispose(() {
      _epoch++;
      _stopListening();
      unawaited(_messages?.cancel());
      _messages = null;
    });

    // From the start, not from when the device has described itself: a phone that was off gets what
    // FCM kept for it as soon as it is back, which may be while the app opens
    _messages = _messaging.foregroundMessages.listen(
      (data) => unawaited(_received(data)),
    );

    ref.listen<int?>(
      sessionProvider,
      (previous, next) => _sessionChanged(next),
      fireImmediately: true,
    );
    ref.listen<bool>(signedOutProvider, (previous, next) {
      if (next) _startedSignedOut();
    }, fireImmediately: true);

    return const PushState();
  }

  /// The app came back to the foreground: tries a failed registration again now, and reads the
  /// notification permission again, which the user may have changed in Android's settings.
  void resumed() {
    if (_session == null) return;
    if (_pending) {
      _retryTimer?.cancel();
      unawaited(_register(_epoch));
    }
    unawaited(_readPermission(_epoch));
  }

  /// Asks for the notification permission, from the feed's prompt or the device list, and answers
  /// whether notifications are now on. The prompt is answered either way.
  Future<bool> requestNotifications() async {
    final epoch = _epoch;
    final bool enabled;

    try {
      // A permission granted earlier is answered true at once, though the app's notifications may
      // be off in Android's settings: what counts is whether they are on now
      enabled =
          await _notifications.requestPermission() &&
          await _notifications.enabled();
    } on Object {
      return false;
    }

    if (epoch == _epoch) {
      state = state.copyWith(
        notificationsEnabled: () => enabled,
        promptAnswered: true,
      );
      unawaited(_store.setPromptAnswered().catchError((Object _) {}));
    }
    return enabled;
  }

  /// "Not now" on the feed's prompt: it isn't shown again.
  void dismissPrompt() {
    state = state.copyWith(promptAnswered: true);
    unawaited(_store.setPromptAnswered().catchError((Object _) {}));
  }

  void _sessionChanged(int? session) {
    if (session == _session) return;

    final hadSession = _session != null;
    _session = session;
    _epoch++;
    _stopListening();
    _pending = false;
    _failures = 0;
    _latestToken = null;
    _sentToken = null;
    state = const PushState();

    // A session that starts from none keeps the stored id, this installation's from an earlier run,
    // so a push still shows while this run's registration waits for the API
    if (session != null) _startSettled = true;
    if (session == null || hadSession) {
      _syncStore();
      _forgetDeletedItems();
    }
    if (hadSession && _messaging.available) {
      _forgotten = _messaging.deleteToken().catchError((Object _) {});
    }
    if (session != null) unawaited(_register(_epoch));
  }

  /// The app started signed out, so no session's end here forgets the device an earlier run left:
  /// one whose session was never stored, or was cleared just before the app stopped. The API may
  /// still push to it, so its id, the list of deleted items and FCM's token go now.
  void _startedSignedOut() {
    if (_startSettled) return;
    _startSettled = true;

    final leftover = _storeQueue.then((_) => _store.deviceId());
    _storeQueue = leftover.then<void>((_) {}, onError: (Object _) {});
    _syncStore();
    _forgetDeletedItems();

    _forgotten = leftover
        .then((id) async {
          if (id != null && _messaging.available) {
            await _messaging.deleteToken();
          }
        })
        .catchError((Object _) {});
  }

  /// Writes the current device id to the store: null between sessions, so the background isolate
  /// drops a late push for an ended one, then the id the API answers.
  void _syncStore() {
    _storeQueue = _storeQueue
        .then(
          (_) => _store.setDeviceId(_session == null ? null : state.deviceId),
          onError: (Object _) {},
        )
        .catchError((Object _) {});
  }

  /// Forgets the items an ended session was told are deleted. After [_syncStore], so that what is
  /// still being added finds no device, or another, and takes itself back (item_notifications.dart).
  void _forgetDeletedItems() {
    _storeQueue = _storeQueue
        .then((_) => _deletedItems.clear())
        .catchError((Object _) {});
  }

  /// Registers this session's device, from the start; a step already done is only repeated, which
  /// the API takes as nothing new.
  Future<void> _register(int epoch) async {
    _pending = false;

    try {
      final name = deviceName(await _names.name()) ?? fallbackName;
      if (epoch != _epoch) return;

      final Device device;

      try {
        device = await _api.describeDevice(name: name, kind: 'android');
      } on ApiException catch (e) {
        if (e.status == 403 && epoch == _epoch) {
          // No device of its own to push to
          state = state.copyWith(noDevice: true);
          return;
        }
        rethrow;
      }

      if (epoch != _epoch) return;

      state = state.copyWith(deviceId: () => device.id);
      _syncStore();
      unawaited(_readPermission(epoch));

      if (!_messaging.available) return;

      // The API pushes to this device once it has the token, so its id is stored first: a push that
      // finds another id, or none, is dropped, and a deletion isn't remembered
      await _storeQueue;

      // After the last session's token is deleted, or this one's could be
      await _forgotten;
      if (epoch != _epoch) return;

      // Before the token is asked for, so a rotation while it is fetched or sent isn't missed
      _refreshes ??= _messaging.tokenRefreshes.listen((token) {
        if (epoch != _epoch) return;
        _latestToken = token;
        unawaited(_sendRotated(epoch));
      });

      // A failure, such as FCM out of reach, is tried again with the rest. No token at all (no
      // Google Play services) leaves push off, and nothing more is sent
      final before = _latestToken;
      final token = await _messaging.token();
      if (epoch != _epoch) return;
      if (_latestToken == before) _latestToken = token;
      if (_latestToken == null) return;

      // Sent on every start of the app, so a device the API made again, with no token, gets it back
      await _upload(epoch);
      if (epoch != _epoch) return;

      _failures = 0;
      await _registered(epoch);
    } on Object catch (e) {
      if (epoch != _epoch) return;
      // A 401 means signed out, which ends the session; anything else is tried again
      if (e is ApiException && e.isUnauthorized) return;
      _retryLater(epoch, e is ApiException ? e.retryAfter : null);
    }
  }

  /// The API has this session's token: push reaches the phone, and the feed's prompt shows unless
  /// the user answered it in an earlier run.
  Future<void> _registered(int epoch) async {
    if (state.registered) return;
    state = state.copyWith(registered: true);

    final answered = await _store.promptAnswered().catchError(
      (Object _) => false,
    );
    if (epoch == _epoch) state = state.copyWith(promptAnswered: answered);
  }

  /// Sends the newest token, after any upload already under way.
  Future<void> _upload(int epoch) {
    final upload = _uploads.then((_) async {
      final token = _latestToken;
      if (epoch != _epoch || token == null || token == _sentToken) return;
      await _api.setPushToken(token);
      if (epoch == _epoch) _sentToken = token;
    });
    _uploads = upload.catchError((Object _) {});
    return upload;
  }

  Future<void> _sendRotated(int epoch) async {
    try {
      await _upload(epoch);
      if (epoch == _epoch && _sentToken != null) await _registered(epoch);
    } on Object catch (e) {
      if (epoch != _epoch) return;
      if (e is ApiException && (e.isUnauthorized || e.status == 403)) return;
      // The whole registration again, which sets the newest token
      _retryLater(epoch, e is ApiException ? e.retryAfter : null);
    }
  }

  void _retryLater(int epoch, Duration? atLeast) {
    _pending = true;
    var wait = firstRetry * (1 << min(_failures, 10));
    if (wait > maxRetry) wait = maxRetry;
    if (atLeast != null && atLeast > wait) wait = atLeast;
    _failures++;

    _retryTimer?.cancel();
    _retryTimer = Timer(wait + wait * (_random.nextDouble() * 0.5), () {
      if (epoch == _epoch && _pending) unawaited(_register(epoch));
    });
  }

  /// A push in the foreground. Until the API has answered with this session's device, the push is
  /// checked against the stored one, as in the background. That one is read after the writes still
  /// to come, so an ended session's device, not forgotten yet, isn't taken for this one's.
  Future<void> _received(Map<String, Object?> data) async {
    final session = _session;
    final deviceId =
        state.deviceId ??
        await _storeQueue
            .then((_) => _store.deviceId())
            .catchError((Object _) => null);

    // The push was for a session that ended meanwhile. One that began from none is the stored
    // session, read again as the app starts, and the push is its own
    if (!ref.mounted || (session != null && session != _session)) return;

    final push = pushFor(data, deviceId);
    if (push == null) return;

    // The live stream may have told already, and doing it again changes nothing
    if (push is ItemDeletedPush) {
      unawaited(ref.read(itemNotificationsProvider)?.itemDeleted(push.itemId));
    }

    // For a deletion too: a stream that is down has missed it, and the item is still in the feed
    if (_session != null) ref.read(feedProvider.notifier).refresh();
  }

  Future<void> _readPermission(int epoch) async {
    if (!_messaging.available) return;

    try {
      final enabled = await _notifications.enabled();
      if (epoch == _epoch) {
        state = state.copyWith(notificationsEnabled: () => enabled);
      }
    } on Object {
      // Unknown: the prompt stays hidden
    }
  }

  void _stopListening() {
    _retryTimer?.cancel();
    _retryTimer = null;
    unawaited(_refreshes?.cancel());
    _refreshes = null;
  }
}
