import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../api/items.dart';
import '../api/passel_api.dart';
import '../api/retry_after.dart';
import '../providers.dart';

/// The small pictures of the image files in the feed, by their item's id, as the WebP images the API
/// sends (docs/api/README.md, "Thumbnails").
///
/// - A card asks for its picture with [shown] once it is on the screen, and gives it up with [hidden]
///   when it leaves. The API makes a picture all the same, so nothing is lost.
/// - [atOnce] are asked for at a time, those shown first before the others.
/// - After a 404 there is none, and the item isn't asked for again while the app is open. A 429
///   holds everything back for its `Retry-After`. After any other failure the item is asked for
///   again when its card is next shown, never on its own.
/// - The pictures are in memory only, [memoryLimit] bytes of them, and for no longer than their item
///   is in the feed. So one goes when its item is deleted, from here or another device, or is
///   missing from a new first page, and all of them go with the session.
final class Thumbnails extends Notifier<Map<String, Uint8List>> {
  Thumbnails({this.memoryLimit = 16 * 1024 * 1024});

  /// How many are asked for at a time.
  static const atOnce = 4;

  /// How many bytes of pictures are kept, but for those on the screen. Most take well under 100 KB.
  final int memoryLimit;

  late PasselApi _api;
  bool _appIsShown = true;
  bool _isAskingSoon = false;

  // The items whose cards are on the screen, in the order they came, and those among them whose
  // picture failed to arrive since
  final Set<String> _onScreen = {};
  final Set<String> _failed = {};

  // The requests on their way, each with what gives it up
  final Map<String, Completer<void>> _asked = {};

  // The 429s being waited out
  final Set<Timer> _waits = {};

  // The items with a picture, the one shown last at the end
  final Set<String> _lastShown = {};

  // The items there is no picture of. Their ids are never used again, so this outlives a session
  final Set<String> _without = {};

  @override
  Map<String, Uint8List> build() {
    _api = ref.read(passelApiProvider);

    // The container's own listeners: a provider's are paused while no card listens to it, and the
    // pictures must go with their session and their items then too
    final session = ref.container.listen(sessionProvider, (_, _) {
      _giveUpAll();
      state = const {};
    });
    final feed = ref.container.listen(
      feedProvider.select((feed) => feed.items),
      (_, items) => _keepOnly(items),
    );

    ref.onDispose(() {
      session.close();
      feed.close();
      _giveUpAll();
    });

    return const {};
  }

  void _giveUpAll() {
    for (final abort in _asked.values) {
      abort.complete();
    }
    _asked.clear();
    for (final wait in _waits) {
      wait.cancel();
    }
    _waits.clear();
    _onScreen.clear();
    _failed.clear();
    _lastShown.clear();
  }

  /// The card of the image file [id] is on the screen. Saying so again changes nothing.
  void shown(String id) {
    if (!_onScreen.add(id)) return;
    if (_lastShown.remove(id)) _lastShown.add(id);
    _askSoon();
  }

  /// The card of the image file [id] left the screen. Saying so again changes nothing.
  void hidden(String id) {
    if (!_onScreen.remove(id)) return;
    _failed.remove(id);
    _giveUp(id);
    _askSoon();
  }

  /// Whether the app is on the screen, with the screen on. No card is while the app isn't.
  void appShown(bool isShown) {
    _appIsShown = isShown;
    if (isShown) {
      _askSoon();
    } else {
      _failed.clear();
      _asked.keys.toList().forEach(_giveUp);
    }
  }

  void _giveUp(String id) => _asked.remove(id)?.complete();

  /// Asks once every card that comes or goes in this frame has said so.
  void _askSoon() {
    if (_isAskingSoon) return;
    _isAskingSoon = true;
    scheduleMicrotask(() {
      _isAskingSoon = false;
      _askNext();
    });
  }

  void _askNext() {
    if (!_appIsShown || _waits.isNotEmpty) return;

    for (final id in _onScreen) {
      if (_asked.length >= atOnce) return;
      if (_asked.containsKey(id) ||
          _failed.contains(id) ||
          _without.contains(id) ||
          state.containsKey(id)) {
        continue;
      }
      unawaited(_ask(id));
    }
  }

  Future<void> _ask(String id) async {
    final abort = _asked[id] = Completer<void>();
    // Given up, it may have been asked for again since
    bool isWanted() => identical(_asked[id], abort);

    try {
      final picture = await _api.thumbnail(id, abort: abort.future);
      if (isWanted()) _keep(id, picture);
    } on Object catch (e) {
      if (!isWanted()) return;
      switch (e) {
        case ApiException(status: 404):
          _without.add(id);
        case ApiException(isRateLimited: true, :final retryAfter):
          _waitOut(retryAfter ?? minRetryAfter);
        default:
          _failed.add(id);
      }
    } finally {
      if (isWanted()) {
        _asked.remove(id);
        _askSoon();
      }
    }
  }

  /// Asks for nothing until [wait] has passed, and any other wait there is.
  void _waitOut(Duration wait) {
    late final Timer timer;
    timer = Timer(wait, () {
      _waits.remove(timer);
      _askNext();
    });
    _waits.add(timer);
  }

  /// Keeps [picture], and forgets those shown longest ago that there is no room for.
  void _keep(String id, Uint8List picture) {
    final pictures = {...state, id: picture};
    _lastShown.add(id);

    var size = pictures.values.fold(0, (sum, p) => sum + p.length);
    for (final old in _lastShown.toList()) {
      if (size <= memoryLimit) break;
      if (_onScreen.contains(old)) continue;
      size -= pictures.remove(old)!.length;
      _lastShown.remove(old);
    }

    state = pictures;
  }

  /// Forgets the pictures of everything but [items], the feed as it now is.
  void _keepOnly(List<Item> items) {
    final ids = {for (final item in items) item.id};

    _asked.keys.where((id) => !ids.contains(id)).toList().forEach(_giveUp);

    if (state.keys.every(ids.contains)) return;
    _lastShown.retainAll(ids);
    state = {
      for (final MapEntry(:key, :value) in state.entries)
        if (ids.contains(key)) key: value,
    };
  }
}
