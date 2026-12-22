import '../api/items.dart';

/// The state of the live event stream, as the feed shows it.
enum StreamStatus {
  /// Opening the first stream.
  connecting,

  /// A stream is open.
  live,

  /// The stream ended or couldn't open, and the app is waiting to open another.
  reconnecting,

  /// The API refused the credentials. The app stops retrying until the user asks it to.
  signedOut,
}

/// The feed as the app shows it: newest first, in the API's order, never sorted by the app.
final class FeedState {
  const FeedState({
    this.items = const [],
    this.nextCursor,
    this.firstPageLoaded = false,
    this.loadingOlder = false,
    this.olderError,
    this.stream = StreamStatus.connecting,
    this.deletedIds = const {},
  });

  /// The first page and the older pages fetched since, with live changes applied.
  final List<Item> items;

  /// The cursor of the next, older page; null when the feed has no more, or before the first page.
  final String? nextCursor;

  /// Whether a first page has arrived since the app started.
  final bool firstPageLoaded;

  /// Whether an older page is being fetched.
  final bool loadingOlder;

  /// Why the last older-page fetch failed, until the next one starts.
  final String? olderError;

  final StreamStatus stream;

  /// The ids of the items deleted, from here or another device, since the session began, as an event,
  /// the API's answer or a new first page without them tells. One that a later page still has leaves
  /// it again. An item can leave [items] without being deleted: a resync drops the older pages.
  final Set<String> deletedIds;

  bool get hasOlder => nextCursor != null;

  FeedState copyWith({
    List<Item>? items,
    String? Function()? nextCursor,
    bool? firstPageLoaded,
    bool? loadingOlder,
    String? Function()? olderError,
    StreamStatus? stream,
    Set<String>? deletedIds,
  }) => FeedState(
    items: items ?? this.items,
    nextCursor: nextCursor == null ? this.nextCursor : nextCursor(),
    firstPageLoaded: firstPageLoaded ?? this.firstPageLoaded,
    loadingOlder: loadingOlder ?? this.loadingOlder,
    olderError: olderError == null ? this.olderError : olderError(),
    stream: stream ?? this.stream,
    deletedIds: deletedIds ?? this.deletedIds,
  );
}
