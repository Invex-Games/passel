import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../api/items.dart';
import '../api/outgoing.dart';
import '../api/passel_api.dart';
import '../api/sse.dart';
import '../providers.dart';
import 'feed_state.dart';

/// The feed, kept live from the event stream, following docs/api/README.md ("Live events"):
///
/// - It never fetches the list on its own. It opens the stream, and fetches the first page when
///   `resync` arrives, holding back the events that arrive meanwhile and applying them after.
/// - Events win over older responses: a resync abandons an older-page fetch, a send's response
///   across a resync doesn't add its item, and ids deleted while a response was in flight stay
///   deleted.
/// - Items are upserted by id and never sorted; new ones go on top.
/// - It reconnects after the `retry:` delay plus up to 50% jitter, doubling after each failed
///   attempt up to 60 seconds, sends `Last-Event-ID`, treats 45 seconds without a byte as a dead
///   stream, and stops on a 401. The API client has already refreshed the access token and retried
///   once by then, so a 401 here means signed out. A stream closed because its access token expired
///   is a normal close: the next attempt asks for a fresh token.
/// - A 429, from the stream or the first page, or from refreshing the access token for either, is
///   never a sign-out. The stream's next attempt waits at least its `Retry-After`, even past the
///   60-second cap, with the jitter on top, and the first page is fetched again no sooner either.
/// - It belongs to one session: signing out or in again builds a new feed, and the old one's stream
///   is cancelled. The server ends it too, once the sign-out reaches it.
final class FeedController extends Notifier<FeedState> {
  /// A stream that sends no bytes for this long is dead.
  static const silenceLimit = Duration(seconds: 45);

  /// The reconnection delay until the server sends a `retry:`.
  static const defaultRetry = Duration(seconds: 3);

  /// The longest wait between reconnection attempts before jitter. As docs/api/README.md says, the
  /// doubled wait stops at 60 seconds and the up to 50% jitter comes on top, so that clients that
  /// lost the server together don't all come back at once.
  static const maxReconnectDelay = Duration(seconds: 60);

  /// How many times an older-page fetch is tried before the feed shows it as failed.
  static const olderPageAttempts = 3;

  /// How long a request may take before the feed treats it as failed. A stream gets as long to
  /// answer as it may stay silent.
  static const requestTimeout = Duration(seconds: 30);

  /// The shortest reconnection delay, whatever `retry:` asks for, so a failing server isn't
  /// hammered.
  static const minRetry = Duration(milliseconds: 500);

  late PasselApi _api;
  late Random _random;
  bool _disposed = false;

  // The stream
  int _connection = 0;
  StreamSubscription<SseMessage>? _subscription;
  Timer? _silenceTimer;
  Timer? _reconnectTimer;
  bool _waitIsTheServers = false; // the reconnect wait is a 429's Retry-After
  Duration _retry = defaultRetry;
  int _failedAttempts = 0;
  String _lastEventId = '';

  // Resyncing
  int _generation = 0;
  bool _resyncing = false;
  List<_Change> _held = [];
  Timer? _resyncRetryTimer;

  // Ids deleted while each send or older-page fetch was in flight
  final List<Set<String>> _deletedWhileInFlight = [];

  @override
  FeedState build() {
    final session = ref.watch(sessionProvider);
    // A rebuild for a new session may reuse this notifier, after _dispose has run: everything starts
    // again, and the counters only move on, so a late callback from before stays stale
    _disposed = false;
    _subscription = null;
    _retry = defaultRetry;
    _failedAttempts = 0;
    _lastEventId = '';
    _generation++;
    _resyncing = false;
    _held = [];
    _deletedWhileInFlight.clear();

    _api = ref.read(passelApiProvider);
    _random = ref.read(randomProvider);
    ref.onDispose(_dispose);

    if (session == null) {
      // Nothing to do without a session: every method stops on _disposed
      _disposed = true;
      return const FeedState(stream: StreamStatus.signedOut);
    }

    scheduleMicrotask(_connect);

    return const FeedState();
  }

  /// Fetches the next, older page, if there is one, nothing else is fetching and the feed isn't
  /// signed out.
  Future<void> loadOlder() async {
    final cursor = state.nextCursor;

    if (_disposed ||
        state.stream == StreamStatus.signedOut ||
        cursor == null ||
        state.loadingOlder ||
        _resyncing ||
        !state.firstPageLoaded) {
      return;
    }

    final generation = _generation;
    final deleted = <String>{};
    _deletedWhileInFlight.add(deleted);
    state = state.copyWith(loadingOlder: true, olderError: () => null);

    try {
      for (var attempt = 0; ; attempt++) {
        try {
          final page = await _api
              .listItems(cursor: cursor)
              .timeout(requestTimeout);

          // A resync abandoned this fetch
          if (_disposed || generation != _generation) return;

          final items = List.of(state.items);

          for (final item in page.items) {
            if (deleted.contains(item.id)) continue;
            final index = items.indexWhere((i) => i.id == item.id);
            if (index >= 0) {
              items[index] = item;
            } else {
              items.add(item);
            }
          }

          state = state.copyWith(
            items: items,
            nextCursor: () => page.nextCursor,
            loadingOlder: false,
          );

          return;
        } on Object catch (e) {
          if (_disposed || generation != _generation) return;

          final error = e is ApiException ? e : ApiException.network('$e');

          if (error.isUnauthorized) {
            _signedOut();
            return;
          }

          if (!error.isTransient || attempt + 1 >= olderPageAttempts) {
            state = state.copyWith(
              loadingOlder: false,
              olderError: () => error.message,
            );
            return;
          }
        }

        await Future<void>.delayed(_backoff(attempt));

        if (_disposed || generation != _generation) return;
      }
    } finally {
      _deletedWhileInFlight.remove(deleted);
    }
  }

  /// Sends a note, a link or an uploaded file. Never retried on its own: a failed send may still
  /// have been stored, so the caller shows it as failed and lets the user send it again. A send
  /// refused with 429 wasn't stored, and its [ApiException.retryAfter] says when it may be sent
  /// again. Throws an [ApiException].
  Future<Item> send(Outgoing outgoing) async {
    final generation = _generation;
    final deleted = <String>{};
    _deletedWhileInFlight.add(deleted);

    try {
      final item = await _api.send(outgoing).timeout(requestTimeout);

      // Across a resync, the item comes with the resync's page or as `item-created` instead
      if (!_disposed &&
          generation == _generation &&
          !deleted.contains(item.id)) {
        _applyOrHold(_Created(item));
      }

      return item;
    } on ApiException catch (e) {
      // A send from an earlier session, failing after a new one began, leaves the new one alone
      if (e.isUnauthorized && !_disposed && generation == _generation) {
        _signedOut();
      }
      rethrow;
    } on Object catch (e) {
      throw ApiException.network('$e');
    } finally {
      _deletedWhileInFlight.remove(deleted);
    }
  }

  /// Opens the stream again after a 401, when the user asks to.
  void reconnect() {
    if (_disposed || state.stream != StreamStatus.signedOut) return;

    _failedAttempts = 0;
    state = state.copyWith(stream: StreamStatus.connecting);
    _connect();
  }

  /// A push said something new was sent: a stream waiting to reconnect opens now, without its
  /// backoff. A live stream brings the item by itself, and one that is opening, signed out, or
  /// waiting out a 429's `Retry-After`, is left as it is.
  void refresh() {
    if (_disposed || _reconnectTimer?.isActive != true || _waitIsTheServers) {
      return;
    }

    _failedAttempts = 0;
    _connect();
  }

  // ---- The stream ------------------------------------------------------------------------------

  Future<void> _connect() async {
    if (_disposed) return;

    final connection = ++_connection;
    _reconnectTimer?.cancel();

    final Stream<List<int>> body;

    final opening = _api.openEvents(
      lastEventId: _lastEventId.isEmpty ? null : _lastEventId,
    );

    try {
      body = await opening.timeout(silenceLimit);
    } on Object catch (e) {
      if (e is TimeoutException) {
        // A stream that opens after all is given up at once
        unawaited(
          opening.then(
            (late) => late.listen(null).cancel(),
            onError: (Object _) {},
          ),
        );
      }

      if (_disposed || connection != _connection) return;

      if (e is ApiException && e.isUnauthorized) {
        _signedOut();
        return;
      }

      _failedAttempts++;
      _scheduleReconnect(atLeast: e is ApiException ? e.retryAfter : null);
      return;
    }

    if (_disposed || connection != _connection) {
      unawaited(body.listen(null).cancel());
      return;
    }

    _failedAttempts = 0;
    state = state.copyWith(stream: StreamStatus.live);
    _resetSilenceTimer(connection);

    _subscription = body
        .map((chunk) {
          _resetSilenceTimer(connection);
          return chunk;
        })
        .transform(SseParser(lastEventId: _lastEventId))
        .listen(
          _onMessage,
          onError: (Object _) => _streamEnded(connection),
          onDone: () => _streamEnded(connection),
          cancelOnError: true,
        );
  }

  void _resetSilenceTimer(int connection) {
    _silenceTimer?.cancel();
    _silenceTimer = Timer(silenceLimit, () {
      if (connection != _connection) return;
      _subscription?.cancel();
      _streamEnded(connection);
    });
  }

  void _streamEnded(int connection) {
    if (_disposed || connection != _connection) return;

    _silenceTimer?.cancel();
    _subscription = null;
    // Any later callback from the old stream is stale
    _connection++;

    state = state.copyWith(stream: StreamStatus.reconnecting);
    _scheduleReconnect();
  }

  /// Opens the stream again after the backoff, or after [atLeast], a 429's `Retry-After`, when that is
  /// longer.
  void _scheduleReconnect({Duration? atLeast}) {
    if (state.stream != StreamStatus.connecting) {
      state = state.copyWith(stream: StreamStatus.reconnecting);
    }

    // The exponent is capped so the shift can't overflow; the delay is capped at 60 s below
    var wait = _retry * (1 << min(_failedAttempts, 16));
    if (wait > maxReconnectDelay) wait = maxReconnectDelay;
    _waitIsTheServers = atLeast != null && atLeast >= wait;
    if (_waitIsTheServers) wait = atLeast!;

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(
      wait + wait * (_random.nextDouble() * 0.5),
      _connect,
    );
  }

  /// Stops everything until the user asks to [reconnect]: the stream, and any list fetch or retry
  /// in flight, which a new generation abandons.
  void _signedOut() {
    _connection++;
    _generation++;
    _resyncing = false;
    _held = [];
    _subscription?.cancel();
    _subscription = null;
    _silenceTimer?.cancel();
    _reconnectTimer?.cancel();
    _resyncRetryTimer?.cancel();
    if (!_disposed) {
      state = state.copyWith(
        stream: StreamStatus.signedOut,
        loadingOlder: false,
      );
    }
  }

  void _onMessage(SseMessage message) {
    if (_disposed) return;

    switch (message) {
      case SseRetry(:final delay):
        _retry = delay < minRetry ? minRetry : delay;
      case SseLastEventId(:final id):
        _lastEventId = id;
      case SseEvent(:final event, :final data, :final lastEventId):
        _lastEventId = lastEventId;
        _onEvent(event, data);
    }
  }

  void _onEvent(String event, String data) {
    switch (event) {
      case 'resync':
        _startResync();

      case 'item-created':
        final item = Item.tryParse(_tryDecode(data));
        if (item != null) _applyOrHold(_Created(item));

      case 'item-deleted':
        if (_tryDecode(data) case {'id': final String id}) {
          for (final deleted in _deletedWhileInFlight) {
            deleted.add(id);
          }
          _applyOrHold(_Deleted(id));
        }

      default:
      // `ping`, and event names this version doesn't know
    }
  }

  static Object? _tryDecode(String data) {
    try {
      return jsonDecode(data);
    } on FormatException {
      return null;
    }
  }

  // ---- Resyncing -------------------------------------------------------------------------------

  void _startResync() {
    final generation = ++_generation;
    _held = [];
    _resyncing = true;
    _resyncRetryTimer?.cancel();

    // Any older-page fetch in flight is abandoned; older pages are fetched again as the user scrolls
    if (state.loadingOlder || state.olderError != null) {
      state = state.copyWith(loadingOlder: false, olderError: () => null);
    }

    _fetchFirstPage(generation, 0);
  }

  Future<void> _fetchFirstPage(int generation, int attempt) async {
    final ItemPage page;

    try {
      page = await _api.listItems().timeout(requestTimeout);
    } on Object catch (e) {
      if (_disposed || generation != _generation) return;

      if (e is ApiException && e.isUnauthorized) {
        _signedOut();
        return;
      }

      var wait = _backoff(attempt);
      if (e case ApiException(retryAfter: final retryAfter?)
          when retryAfter > wait) {
        wait = retryAfter;
      }

      _resyncRetryTimer = Timer(wait, () {
        if (!_disposed && generation == _generation) {
          _fetchFirstPage(generation, attempt + 1);
        }
      });
      return;
    }

    if (_disposed || generation != _generation) return;

    var items = List.of(page.items);
    for (final change in _held) {
      items = change.applyTo(items);
    }

    _held = [];
    _resyncing = false;

    state = state.copyWith(
      items: items,
      nextCursor: () => page.nextCursor,
      firstPageLoaded: true,
      loadingOlder: false,
      olderError: () => null,
    );
  }

  void _applyOrHold(_Change change) {
    if (_resyncing) {
      _held.add(change);
    } else {
      state = state.copyWith(items: change.applyTo(state.items));
    }
  }

  /// The wait before retrying a failed `GET`: 1 second, doubling to at most 30, plus up to 50%.
  Duration _backoff(int attempt) {
    final base = Duration(seconds: min(30, 1 << min(attempt, 5)));
    return base + base * (_random.nextDouble() * 0.5);
  }

  void _dispose() {
    _disposed = true;
    _connection++;
    _subscription?.cancel();
    _silenceTimer?.cancel();
    _reconnectTimer?.cancel();
    _resyncRetryTimer?.cancel();
  }
}

sealed class _Change {
  List<Item> applyTo(List<Item> items);
}

/// `item-created`, or a send's response: replaces the item with the same id in place, or adds it on
/// top.
final class _Created implements _Change {
  _Created(this.item);

  final Item item;

  @override
  List<Item> applyTo(List<Item> items) {
    final index = items.indexWhere((i) => i.id == item.id);

    return index >= 0 ? (List.of(items)..[index] = item) : [item, ...items];
  }
}

/// `item-deleted`: removes the item with that id, if the list has it.
final class _Deleted implements _Change {
  _Deleted(this.id);

  final String id;

  @override
  List<Item> applyTo(List<Item> items) => items.any((i) => i.id == id)
      ? items.where((i) => i.id != id).toList()
      : items;
}
