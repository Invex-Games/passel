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
///   `resync` arrives, holding back the items that arrive meanwhile and adding them after.
/// - Events win over older responses: a resync abandons an older-page fetch, and a send's response
///   across a resync doesn't add its item.
/// - A deleted item leaves at once, during a resync too, and no response still on its way brings it
///   back: ids are never used again.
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

  /// How many times a deletion is tried before it has failed.
  static const deleteAttempts = 3;

  /// How long a request may take before the feed treats it as failed. A stream gets as long to
  /// answer as it may stay silent.
  static const requestTimeout = Duration(seconds: 30);

  /// The shortest reconnection delay, whatever `retry:` asks for, so a failing server isn't
  /// hammered.
  static const minRetry = Duration(milliseconds: 500);

  late PasselApi _api;
  late Random _random;
  bool _disposed = false;
  int _epoch = 0; // of the session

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
  List<Item> _held = []; // the items that arrived meanwhile, in order
  Timer? _resyncRetryTimer;

  // The items put on top as they arrived, since the last first page. Two of them may be the other way
  // round than in the API's order, which a page's items are in
  Set<String> _arrived = {};

  // The ids among the deleted ones that only a first page without them told of
  final Set<String> _presumed = {};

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
    _arrived = {};
    _presumed.clear();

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
    state = state.copyWith(loadingOlder: true, olderError: () => null);

    for (var attempt = 0; ; attempt++) {
      try {
        final page = await _api
            .listItems(cursor: cursor)
            .timeout(requestTimeout);

        // A resync abandoned this fetch
        if (_disposed || generation != _generation) return;

        final items = List.of(state.items);
        final deletedIds = _deletedBeside(page);

        for (final item in page.items) {
          if (deletedIds.contains(item.id)) continue;
          // One put on top as it arrived goes where the API has it
          if (_arrived.remove(item.id)) {
            items.removeWhere((i) => i.id == item.id);
          }
          final index = items.indexWhere((i) => i.id == item.id);
          if (index >= 0) {
            items[index] = item;
          } else {
            items.add(item);
          }
        }

        state = state.copyWith(
          items: items,
          deletedIds: deletedIds,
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
  }

  /// Sends a note, a link or an uploaded file. Never retried on its own: a failed send may still
  /// have been stored, so the caller shows it as failed and lets the user send it again. A send
  /// refused with 429 wasn't stored, and its [ApiException.retryAfter] says when it may be sent
  /// again. Throws an [ApiException].
  Future<Item> send(Outgoing outgoing) async {
    final generation = _generation;

    try {
      final item = await _api.send(outgoing).timeout(requestTimeout);

      // Across a resync, the item comes with the resync's page or as `item-created` instead
      if (!_disposed && generation == _generation) _itemCreated(item);

      return item;
    } on ApiException catch (e) {
      // A send from an earlier session, failing after a new one began, leaves the new one alone
      if (e.isUnauthorized && !_disposed && generation == _generation) {
        _signedOut();
      }
      rethrow;
    } on Object catch (e) {
      throw ApiException.network('$e');
    }
  }

  /// Deletes the item [id] from every device, trying again after a server fault or no answer. The
  /// item leaves once the API confirms, whatever the stream does, or before that when the stream
  /// says it is gone, which counts as done however the request ends. Throws an [ApiException] when
  /// it failed: the item stays, and deleting it again is safe.
  Future<void> delete(String id) async {
    final epoch = _epoch;

    for (var attempt = 0; ; attempt++) {
      if (_disposed || epoch != _epoch) {
        throw const ApiException.network('The session ended');
      }
      if (state.deletedIds.contains(id)) return _askedDeleted(id);

      try {
        await _api.deleteItem(id).timeout(requestTimeout);
        if (epoch == _epoch) _itemDeleted(id);
        return;
      } on Object catch (e) {
        final error = e is ApiException ? e : ApiException.network('$e');

        if (_disposed || epoch != _epoch) throw error;
        if (state.deletedIds.contains(id)) return _askedDeleted(id);
        if (error.isUnauthorized) _signedOut();
        if (!error.isTransient || attempt + 1 >= deleteAttempts) throw error;
      }

      await Future<void>.delayed(_backoff(attempt));
    }
  }

  /// A deletion the user asked for here found the item [id] among the deleted ones. When only a first
  /// page without it told of that, its notification goes now: neither an answer nor the event may
  /// still come, and the API never pushes a deletion to the device that made it.
  void _askedDeleted(String id) {
    if (_presumed.contains(id)) {
      unawaited(ref.read(itemNotificationsProvider)?.itemDeleted(id));
    }
  }

  /// The item [id] is gone, as its `item-deleted` event or the API's answer to a deletion says.
  /// Whichever comes second changes nothing.
  void _itemDeleted(String id) {
    final wasPresumed = _presumed.remove(id);
    if (_disposed) return;

    final known = state.deletedIds.contains(id);
    if (known && !wasPresumed) return;

    // Its notification goes too, if this phone showed one. An item only presumed deleted keeps it
    // until now, since a later page can bring that one back
    unawaited(ref.read(itemNotificationsProvider)?.itemDeleted(id));
    if (known) return;

    state = state.copyWith(
      items: [
        for (final item in state.items)
          if (item.id != id) item,
      ],
      deletedIds: {...state.deletedIds, id},
    );
  }

  /// Opens the stream again after a 401, when the user asks to.
  void reconnect() {
    if (_disposed || state.stream != StreamStatus.signedOut) return;

    _failedAttempts = 0;
    state = state.copyWith(stream: StreamStatus.connecting);
    _connect();
  }

  /// A push said an item was sent or deleted, or the user opened the app, which took the new items'
  /// notifications away: a stream waiting to reconnect opens now, without its backoff. A live stream brings the change by itself, and one that is opening, signed out, or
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
        if (item != null) _itemCreated(item);

      case 'item-deleted':
        if (_tryDecode(data) case {'id': final String id}) _itemDeleted(id);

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

    final missed = _missedDeletions(page);
    final deletedIds = {..._deletedBeside(page), ...missed};
    _presumed.addAll(missed);
    var items = page.items;
    for (final item in _held) {
      items = _withItem(items, item);
    }
    _arrived = {
      for (final item in items.take(items.length - page.items.length)) item.id,
    };

    _held = [];
    _resyncing = false;

    state = state.copyWith(
      items: [
        for (final item in items)
          if (!deletedIds.contains(item.id)) item,
      ],
      deletedIds: deletedIds,
      nextCursor: () => page.nextCursor,
      firstPageLoaded: true,
      loadingOlder: false,
      olderError: () => null,
    );
  }

  /// The items that [page], a new first page, shows were deleted while no stream was open to say so.
  /// It has no gaps, so an item it lacks is gone when the list has it above one that the page still
  /// has. One further down may only be on an older page, unless this page is the last.
  ///
  /// The one it is above must have come from a page itself: between two that arrived on their own,
  /// sent from two devices at once, the list's order says nothing. That leaves an item the API was
  /// still storing when it answered with that page, which [_deletedBeside] puts right.
  Set<String> _missedDeletions(ItemPage page) {
    final onPage = {for (final item in page.items) item.id};
    final reach = page.nextCursor == null
        ? state.items.length
        : state.items.lastIndexWhere(
                (item) =>
                    onPage.contains(item.id) && !_arrived.contains(item.id),
              ) +
              1;

    return state.items
        .take(reach)
        .map((item) => item.id)
        .where((id) => !onPage.contains(id))
        .toSet();
  }

  /// The deleted ids, without those only presumed deleted that [page], fetched since, still has.
  Set<String> _deletedBeside(ItemPage page) {
    final back = {
      for (final item in page.items)
        if (_presumed.remove(item.id)) item.id,
    };
    return back.isEmpty ? state.deletedIds : state.deletedIds.difference(back);
  }

  /// `item-created`, or a send's response.
  void _itemCreated(Item item) {
    if (_resyncing) {
      _held.add(item);
    } else if (!state.deletedIds.contains(item.id)) {
      final items = _withItem(state.items, item);
      if (items.length > state.items.length) _arrived.add(item.id);
      state = state.copyWith(items: items);
    }
  }

  /// [items] with [item] in the place of the one with the same id, or on top.
  static List<Item> _withItem(List<Item> items, Item item) {
    final index = items.indexWhere((i) => i.id == item.id);

    return index >= 0 ? (List.of(items)..[index] = item) : [item, ...items];
  }

  /// The wait before retrying a failed `GET`: 1 second, doubling to at most 30, plus up to 50%.
  Duration _backoff(int attempt) {
    final base = Duration(seconds: min(30, 1 << min(attempt, 5)));
    return base + base * (_random.nextDouble() * 0.5);
  }

  void _dispose() {
    _disposed = true;
    _epoch++;
    _connection++;
    _subscription?.cancel();
    _silenceTimer?.cancel();
    _reconnectTimer?.cancel();
    _resyncRetryTimer?.cancel();
  }
}
