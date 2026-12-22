import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOException;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../auth/credentials.dart';
import 'api_exception.dart';
import 'devices.dart';
import 'http_send.dart';
import 'items.dart';
import 'outgoing.dart';
import 'upload_request.dart';
import 'uploads.dart';

/// The parts of the Passel API the app uses (docs/api/openapi.yaml). Every method throws an
/// [ApiException] when the request fails.
abstract interface class PasselApi {
  /// One page of the feed, newest first: the first page when [cursor] is null.
  Future<ItemPage> listItems({String? cursor});

  /// Sends a note, a link or an uploaded file, and answers with the stored item.
  Future<Item> send(Outgoing outgoing);

  /// Uploads the bytes of a file (`POST /api/uploads`), for a send to name, and answers with the
  /// upload. Its name isn't part of it. [onProgress] hears how many bytes have gone, from 0 again
  /// when the upload starts over with new credentials. [abort] gives it up. Also throws what
  /// [postFile] does.
  Future<Upload> upload(
    UploadSource source, {
    void Function(int sent)? onProgress,
    Future<void>? abort,
  });

  /// Opens the bytes of the file item [id] (`GET /api/items/{id}/file`), and answers once the
  /// response's headers arrive. Cancelling the subscription aborts the request.
  Future<Stream<List<int>>> download(String id);

  /// The small picture of the image file item [id] (`GET /api/items/{id}/thumbnail`), a WebP image. A
  /// 404 means there is none, and there won't be one later. [abort] gives it up, also while the API
  /// is still making it.
  Future<Uint8List> thumbnail(String id, {Future<void>? abort});

  /// Deletes the item [id], and a file's bytes with it (`DELETE /api/items/{id}`). A 404, an item
  /// already gone, is success too.
  Future<void> deleteItem(String id);

  /// Opens the live event stream and answers once the response's headers arrive, with its body. The
  /// stream ends when the server closes it; cancelling the subscription aborts the request.
  /// [lastEventId] goes in the `Last-Event-ID` header.
  Future<Stream<List<int>>> openEvents({String? lastEventId});

  /// Deletes the signed-in user's account, which [userId] must name (`DELETE /api/me`), and answers
  /// once the API has deleted it. A 400 means [userId] isn't the caller's, and nothing was deleted.
  /// [inFlight] hears true as each attempt is sent and false once the API answers it, so a request
  /// that fails with no answer is still in flight: it may have deleted the account.
  Future<void> deleteAccount(String userId, {void Function(bool)? inFlight});

  /// The user's signed-in devices, most recently seen first (`GET /api/devices`).
  Future<List<Device>> listDevices();

  /// Names this device (`PUT /api/devices/current`), and answers with it as the list now shows it.
  /// A 403 means the session has no device: the development scheme signs in none.
  Future<Device> describeDevice({required String name, required String kind});

  /// Sets this device's FCM token (`PUT /api/devices/current/push`). A 403 as for [describeDevice].
  Future<void> setPushToken(String token);

  /// Stops pushes to this device (`DELETE /api/devices/current/push`).
  Future<void> clearPushToken();

  /// Signs the device [id] out (`DELETE /api/devices/{id}`). A 404, a device already signed out,
  /// is success too.
  Future<void> signOutDevice(String id);
}

/// The API over HTTP, with the `Authorization` header from [Credentials]. A request the API answers
/// with 401 is sent once more with [Credentials.renew]'s header, when there is one, so the callers see
/// a 401 only once the app is signed out. A 401 means the API did nothing, so a send is safe to retry.
final class HttpPasselApi implements PasselApi {
  HttpPasselApi({
    required http.Client client,
    required Uri baseUri,
    required Credentials credentials,
    this.openTimeout = const Duration(seconds: 45),
    this.requestTimeout = const Duration(seconds: 30),
    this.downloadStallLimit = const Duration(minutes: 1),
    PostFile postFile = postFile,
  }) : _client = client,
       _postFile = postFile,
       _baseUri = baseUri,
       _credentials = credentials;

  /// How long the event stream, a download or a thumbnail may take to answer. The request is aborted after it,
  /// so a server that accepts the connection but never answers doesn't leave it open.
  final Duration openTimeout;

  /// How long a list, send or delete request may take, headers and body together. The request is
  /// aborted after it. A send that timed out isn't retried: it may still have been stored, as a
  /// deletion may have gone through.
  final Duration requestTimeout;

  /// How long a download or a thumbnail may go without a byte. It then fails; how long the whole of
  /// it takes doesn't matter.
  final Duration downloadStallLimit;

  /// The most bytes a thumbnail may have: as many as its 1,024 by 1,024 pixels take unpacked. A
  /// WebP is far smaller, so more than this is a mistake, and isn't held in memory.
  static const maxThumbnailSize = 1024 * 1024 * 4;

  final http.Client _client;
  final PostFile _postFile;
  final Uri _baseUri;
  final Credentials _credentials;

  Uri _uri(String path, [Map<String, String>? query]) =>
      apiUri(_baseUri, path, query);

  static const _headers = {'Accept': 'application/json'};

  @override
  Future<ItemPage> listItems({String? cursor}) async {
    final response = await _send(
      'GET',
      _uri('/api/items', cursor == null ? null : {'cursor': cursor}),
      _headers,
    );

    return _decode(response, ItemPage.fromJson);
  }

  @override
  Future<Item> send(Outgoing outgoing) async {
    final response = await _send('POST', _uri('/api/items'), {
      ..._headers,
      'Content-Type': 'application/json',
    }, body: jsonEncode(outgoing.toJson()));

    return _decode(
      response,
      (json) =>
          Item.tryParse(json) ??
          (throw const FormatException('The sent item is not a known kind')),
    );
  }

  @override
  Future<Upload> upload(
    UploadSource source, {
    void Function(int sent)? onProgress,
    Future<void>? abort,
  }) async {
    Future<http.Response> attempt(String authorization) {
      onProgress?.call(0);
      return _postFile(
        _uri('/api/uploads'),
        {..._headers, 'Authorization': authorization},
        source,
        onProgress: onProgress,
        abort: abort,
      );
    }

    final authorization = await _beforeSending(_credentials.authorization);
    var response = await attempt(authorization);

    if (response.statusCode == 401) {
      final renewed = await _beforeSending(
        () => _credentials.renew(authorization),
      );
      if (renewed != null) response = await attempt(renewed);
    }

    return _decode(response, Upload.fromJson);
  }

  @override
  Future<Stream<List<int>>> download(String id) async {
    final body = await _openRenewing(
      _uri('/api/items/${Uri.encodeComponent(id)}/file'),
      const {'Accept': '*/*'},
    );

    return _untilStalled(body);
  }

  @override
  Future<Uint8List> thumbnail(String id, {Future<void>? abort}) async {
    final body = await _openRenewing(
      _uri('/api/items/${Uri.encodeComponent(id)}/thumbnail'),
      const {'Accept': 'image/webp'},
      abort: abort,
    );

    final picture = BytesBuilder(copy: false);
    await for (final chunk in _untilStalled(body)) {
      picture.add(chunk);
      if (picture.length > maxThumbnailSize) {
        throw const ApiException.network('The thumbnail is too large');
      }
    }
    return picture.takeBytes();
  }

  /// [body], failing once it has gone [downloadStallLimit] without a byte.
  Stream<List<int>> _untilStalled(Stream<List<int>> body) => body.timeout(
    downloadStallLimit,
    onTimeout: (sink) => sink
      ..addError(const ApiException.network('The download stopped moving'))
      ..close(),
  );

  @override
  Future<void> deleteItem(String id) async {
    final response = await _send(
      'DELETE',
      _uri('/api/items/${Uri.encodeComponent(id)}'),
      _headers,
    );

    // Deleted already, here or from another device
    if (response.statusCode == 404) return;
    _expectSuccess(response);
  }

  @override
  Future<void> deleteAccount(
    String userId, {
    void Function(bool)? inFlight,
  }) async {
    final response = await _send(
      'DELETE',
      _uri('/api/me'),
      {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'userId': userId}),
      inFlight: inFlight,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException.fromResponse(
        response.statusCode,
        response.body,
        headers: response.headers,
      );
    }
  }

  @override
  Future<List<Device>> listDevices() async => _decode(
    await _send('GET', _uri('/api/devices'), _headers),
    Device.listFromJson,
  );

  @override
  Future<Device> describeDevice({
    required String name,
    required String kind,
  }) async {
    final response = await _send('PUT', _uri('/api/devices/current'), {
      ..._headers,
      'Content-Type': 'application/json',
    }, body: jsonEncode({'name': name, 'kind': kind}));

    return _decode(
      response,
      (json) =>
          Device.tryParse(json) ??
          (throw const FormatException(
            'The device is not in the expected shape',
          )),
    );
  }

  @override
  Future<void> setPushToken(String token) async => _expectSuccess(
    await _send('PUT', _uri('/api/devices/current/push'), {
      ..._headers,
      'Content-Type': 'application/json',
    }, body: jsonEncode({'token': token})),
  );

  @override
  Future<void> clearPushToken() async => _expectSuccess(
    await _send('DELETE', _uri('/api/devices/current/push'), _headers),
  );

  @override
  Future<void> signOutDevice(String id) async {
    final response = await _send(
      'DELETE',
      _uri('/api/devices/${Uri.encodeComponent(id)}'),
      _headers,
    );

    // Already signed out, or never this account's: either way it isn't signed in here
    if (response.statusCode == 404) return;
    _expectSuccess(response);
  }

  static void _expectSuccess(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException.fromResponse(
        response.statusCode,
        response.body,
        headers: response.headers,
      );
    }
  }

  @override
  Future<Stream<List<int>>> openEvents({String? lastEventId}) =>
      _openRenewing(_uri('/api/events'), {
        'Accept': 'text/event-stream',
        'Cache-Control': 'no-store',
        if (lastEventId != null && lastEventId.isNotEmpty)
          'Last-Event-ID': lastEventId,
      });

  /// Opens a response to read as it arrives, once more with renewed credentials after a 401. [abort]
  /// gives the request up at any time, before its headers arrive too: nothing is renewed or sent for
  /// it after that.
  Future<Stream<List<int>>> _openRenewing(
    Uri uri,
    Map<String, String> headers, {
    Future<void>? abort,
  }) async {
    var isGivenUp = false;
    unawaited(abort?.then((_) => isGivenUp = true));
    void expectWanted() {
      if (isGivenUp) throw const ApiException.network('It was given up');
    }

    final authorization = await _credentials.authorization();
    expectWanted();

    try {
      return await _openOnce(uri, headers, authorization, abort);
    } on ApiException catch (e) {
      if (!e.isUnauthorized) rethrow;
      expectWanted();

      final renewed = await _credentials.renew(authorization);
      if (renewed == null) rethrow;
      expectWanted();

      return _openOnce(uri, headers, renewed, abort);
    }
  }

  Future<Stream<List<int>>> _openOnce(
    Uri uri,
    Map<String, String> headers,
    String authorization,
    Future<void>? abort,
  ) async {
    final aborted = Completer<void>();
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: aborted.future,
    )..headers.addAll({...headers, 'Authorization': authorization});

    void cancel() {
      if (!aborted.isCompleted) aborted.complete();
    }

    unawaited(abort?.then((_) => cancel()));

    var timedOut = false;
    final deadline = Timer(openTimeout, () {
      timedOut = true;
      cancel();
    });

    final http.StreamedResponse response;

    try {
      try {
        response = await _client.send(request);
      } on http.ClientException catch (e) {
        cancel();
        throw ApiException.network(
          timedOut ? 'Passel did not answer in time' : e.message,
        );
      } on IOException {
        // package:http lets a failed TLS handshake through as it is
        cancel();
        throw const ApiException.network('Passel could not be reached');
      }

      if (response.statusCode != 200) {
        final body = await response.stream.bytesToString().catchError(
          (_) => '',
        );
        cancel();
        throw ApiException.fromResponse(
          response.statusCode,
          body,
          headers: response.headers,
        );
      }
    } finally {
      deadline.cancel();
    }

    // Cancelling the subscription aborts the request, so a stream the app gives up on (a dead one,
    // a cancelled download, or the app closing) doesn't hold its connection open.
    late final StreamController<List<int>> controller;
    StreamSubscription<List<int>>? subscription;

    controller = StreamController<List<int>>(
      onListen: () {
        subscription = response.stream.listen(
          controller.add,
          onError: (Object e, StackTrace s) => controller.addError(switch (e) {
            http.ClientException(:final message) => ApiException.network(
              message,
            ),
            IOException() => const ApiException.network(
              'The connection to Passel broke',
            ),
            _ => e,
          }, s),
          // The close waits for onCancel, which has nothing to cancel once the body has ended
          onDone: () {
            subscription = null;
            controller.close();
          },
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () async {
        cancel();
        await subscription?.cancel();
      },
    );

    return controller.stream;
  }

  /// Sends a request with the credentials, and once more with renewed ones after a 401, reading its
  /// whole body. Each attempt is aborted after [requestTimeout].
  Future<http.Response> _send(
    String method,
    Uri uri,
    Map<String, String> headers, {
    String? body,
    void Function(bool)? inFlight,
  }) async {
    Future<http.Response> attempt(String authorization) async {
      inFlight?.call(true);
      final response = await sendRequest(
        _client,
        method,
        uri,
        {...headers, 'Authorization': authorization},
        body: body,
        timeout: requestTimeout,
      );
      inFlight?.call(false);
      return response;
    }

    final authorization = await _beforeSending(_credentials.authorization);
    final response = await attempt(authorization);
    if (response.statusCode != 401) return response;

    // The first attempt was refused, so a failure to renew leaves nothing done
    final renewed = await _beforeSending(
      () => _credentials.renew(authorization),
    );
    return renewed == null ? response : attempt(renewed);
  }

  /// [credentials]' failure, marked [ApiException.unsent]: no request it was for took effect.
  static Future<T> _beforeSending<T>(Future<T> Function() credentials) async {
    try {
      return await credentials();
    } on ApiException catch (e) {
      throw e.asUnsent();
    }
  }

  static T _decode<T>(http.Response response, T Function(Object? json) read) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException.fromResponse(
        response.statusCode,
        response.body,
        headers: response.headers,
      );
    }

    try {
      return read(jsonDecode(utf8.decode(response.bodyBytes)));
    } on FormatException catch (e) {
      throw ApiException(
        status: response.statusCode,
        message: 'Passel sent a response the app cannot read: ${e.message}',
      );
    }
  }
}
