import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:passel/api/api_exception.dart';
import 'package:passel/api/devices.dart';
import 'package:passel/api/items.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/api/passel_api.dart';
import 'package:passel/api/uploads.dart';

/// A fake of the API that follows the contract, driven step by step by a test: every request waits
/// until the test answers it, and every event stream is a controller the test writes frames to.
final class FakePasselApi implements PasselApi {
  /// The `GET /api/items` requests, in order, answered or not.
  final List<PendingRequest<ItemPage>> listRequests = [];

  /// The `POST /api/items` requests, in order.
  final List<PendingRequest<Item>> sendRequests = [];

  /// The event streams opened, in order.
  final List<FakeEventStream> streams = [];

  /// The `Last-Event-ID` of each attempt to open a stream, null when none was sent.
  final List<String?> lastEventIds = [];

  /// Failures for the next attempts to open a stream, in order. Once empty, streams open.
  final List<ApiException> openFailures = [];

  /// When set, answers every attempt to open a stream in place of the fake.
  Future<Stream<List<int>>> Function()? openOverride;

  List<PendingRequest<ItemPage>> get pendingLists =>
      listRequests.where((r) => !r.isAnswered).toList();

  FakeEventStream get stream => streams.last;

  @override
  Future<ItemPage> listItems({String? cursor}) {
    final request = PendingRequest<ItemPage>(cursor);
    listRequests.add(request);
    return request.future;
  }

  @override
  Future<Item> send(Outgoing outgoing) {
    final request = PendingRequest<Item>(outgoing);
    sendRequests.add(request);
    return request.future;
  }

  /// The `POST /api/uploads` requests, in order.
  final List<PendingUpload> uploads = [];

  @override
  Future<Upload> upload(
    UploadSource source, {
    void Function(int sent)? onProgress,
    Future<void>? abort,
  }) {
    final upload = PendingUpload(source, onProgress);
    abort?.then((_) => upload.isAborted = true);
    uploads.add(upload);
    return upload.future;
  }

  /// The `GET /api/items/{id}/file` requests, in order, each with the item's id. A test answers one
  /// with a stream of the bytes.
  final List<PendingRequest<Stream<List<int>>>> downloads = [];

  @override
  Future<Stream<List<int>>> download(String id) {
    final request = PendingRequest<Stream<List<int>>>(id);
    downloads.add(request);
    return request.future;
  }

  /// The `GET /api/items/{id}/thumbnail` requests, in order.
  final List<PendingThumbnail> thumbnails = [];

  /// The ids of the thumbnails on their way: neither answered nor given up.
  List<String> get pendingThumbnails => [
    for (final t in thumbnails)
      if (!t.isAnswered && !t.isAborted) t.id,
  ];

  @override
  Future<Uint8List> thumbnail(String id, {Future<void>? abort}) {
    final request = PendingThumbnail(id);
    abort?.then((_) => request.isAborted = true);
    thumbnails.add(request);
    return request.future;
  }

  /// The `DELETE /api/items/{id}` requests, in order, each with the item's id.
  final List<PendingRequest<void>> deleteItemRequests = [];

  @override
  Future<void> deleteItem(String id) {
    final request = PendingRequest<void>(id);
    deleteItemRequests.add(request);
    return request.future;
  }

  /// The `DELETE /api/me` requests, in order, each with the user id it names. Each is in flight
  /// from the start, as a request the server has yet to answer.
  final List<PendingRequest<void>> deleteRequests = [];

  @override
  Future<void> deleteAccount(String userId, {void Function(bool)? inFlight}) {
    inFlight?.call(true);
    final request = PendingRequest<void>(userId);
    deleteRequests.add(request);
    return request.future;
  }

  /// The `GET /api/devices` requests, in order.
  final List<PendingRequest<List<Device>>> deviceListRequests = [];

  /// The `PUT /api/devices/current` requests, each with its body as a map.
  final List<PendingRequest<Device>> describeRequests = [];

  /// The `PUT /api/devices/current/push` requests, each with its token.
  final List<PendingRequest<void>> pushTokenRequests = [];

  /// The `DELETE /api/devices/current/push` requests.
  final List<PendingRequest<void>> clearPushRequests = [];

  /// The `DELETE /api/devices/{id}` requests, each with its id.
  final List<PendingRequest<void>> signOutDeviceRequests = [];

  @override
  Future<List<Device>> listDevices() {
    final request = PendingRequest<List<Device>>(null);
    deviceListRequests.add(request);
    return request.future;
  }

  @override
  Future<Device> describeDevice({required String name, required String kind}) {
    final request = PendingRequest<Device>({'name': name, 'kind': kind});
    describeRequests.add(request);
    return request.future;
  }

  @override
  Future<void> setPushToken(String token) {
    final request = PendingRequest<void>(token);
    pushTokenRequests.add(request);
    return request.future;
  }

  @override
  Future<void> clearPushToken() {
    final request = PendingRequest<void>(null);
    clearPushRequests.add(request);
    return request.future;
  }

  @override
  Future<void> signOutDevice(String id) {
    final request = PendingRequest<void>(id);
    signOutDeviceRequests.add(request);
    return request.future;
  }

  @override
  Future<Stream<List<int>>> openEvents({String? lastEventId}) async {
    lastEventIds.add(lastEventId);

    if (openFailures.isNotEmpty) throw openFailures.removeAt(0);
    if (openOverride case final open?) return open();

    final stream = FakeEventStream();
    streams.add(stream);
    return stream._controller.stream;
  }
}

/// One request the test answers with [succeed] or [fail].
base class PendingRequest<T> {
  PendingRequest(this.argument);

  /// The cursor of a list request, or the [Outgoing] of a send.
  final Object? argument;

  final Completer<T> _completer = Completer<T>();
  bool isAnswered = false;

  Future<T> get future => _completer.future;

  void succeed(T value) {
    isAnswered = true;
    _completer.complete(value);
  }

  void fail(Exception error) {
    isAnswered = true;
    _completer.completeError(error);
  }
}

/// An upload on its way: the test says how far it is with [sent], and answers it.
final class PendingUpload extends PendingRequest<Upload> {
  PendingUpload(this.source, this._onProgress) : super(source);

  final UploadSource source;
  final void Function(int sent)? _onProgress;

  /// Whether the app gave it up.
  bool isAborted = false;

  void sent(int bytes) => _onProgress?.call(bytes);
}

/// A thumbnail on its way.
final class PendingThumbnail extends PendingRequest<Uint8List> {
  PendingThumbnail(this.id) : super(id);

  final String id;

  /// Whether the app gave it up.
  bool isAborted = false;
}

/// An open `text/event-stream` response.
final class FakeEventStream {
  FakeEventStream() {
    _controller = StreamController<List<int>>(
      onCancel: () => isCancelled = true,
    );
  }

  late final StreamController<List<int>> _controller;

  /// The response body, as the client reads it.
  Stream<List<int>> get stream => _controller.stream;

  /// Whether the client gave the stream up (aborted the request).
  bool isCancelled = false;

  /// Writes raw bytes of the body.
  void write(String text) => _controller.add(utf8.encode(text));

  void event(String name, Object? data, {String? id}) => write(
    '${id == null ? '' : 'id: $id\n'}event: $name\ndata: ${jsonEncode(data)}\n\n',
  );

  void retry(int milliseconds) => write('retry: $milliseconds\n\n');

  void resync() => event('resync', <String, Object?>{});

  void created(Item item) => event('item-created', toJson(item));

  void deleted(String id) => event('item-deleted', {'id': id});

  void ping() => event('ping', <String, Object?>{});

  /// The server closes the stream.
  Future<void> close() => _controller.close();
}

Map<String, Object?> toJson(Item item) => switch (item) {
  NoteItem(:final id, :final createdAt, :final text) => {
    'kind': 'note',
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'text': text,
  },
  LinkItem(:final id, :final createdAt, :final url, :final title) => {
    'kind': 'link',
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'url': url,
    'title': title,
  },
  FileItem(
    :final id,
    :final createdAt,
    :final name,
    :final size,
    :final mediaType,
  ) =>
    {
      'kind': 'file',
      'id': id,
      'createdAt': createdAt.toIso8601String(),
      'name': name,
      'size': size,
      'mediaType': mediaType,
    },
};

final _epoch = DateTime.utc(2026, 12, 17, 10);

/// A note with a predictable id and time.
NoteItem note(String id, [String? text]) => NoteItem(
  id: id,
  createdAt: _epoch.add(Duration(seconds: id.hashCode % 1000)),
  text: text ?? 'Note $id',
);

/// A file with a predictable time.
FileItem file(
  String id, {
  String name = 'Café menu.pdf',
  int size = 182044,
  String mediaType = 'application/pdf',
}) => FileItem(
  id: id,
  createdAt: _epoch.add(Duration(seconds: id.hashCode % 1000)),
  name: name,
  size: size,
  mediaType: mediaType,
);

/// An image file with a predictable time.
FileItem photo(String id) => file(id, name: '$id.jpg', mediaType: 'image/jpeg');

ItemPage page(List<Item> items, [String? nextCursor]) =>
    ItemPage(items, nextCursor);

/// A [Random] whose doubles are always [value]: 0 for no jitter, just under 1 for the most.
final class FixedRandom implements Random {
  FixedRandom([this.value = 0]);

  final double value;

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => value >= 0.5;

  @override
  int nextInt(int max) => (value * max).floor();
}

const serverError = ApiException(status: 503, message: 'Unavailable');
const unauthorized = ApiException(status: 401, message: 'Signed out');
