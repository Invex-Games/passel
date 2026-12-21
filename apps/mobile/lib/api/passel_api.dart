import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../auth/credentials.dart';
import 'api_exception.dart';
import 'devices.dart';
import 'http_send.dart';
import 'items.dart';
import 'outgoing.dart';

/// The parts of the Passel API the app uses (docs/api/openapi.yaml). Every method throws an
/// [ApiException] when the request fails.
abstract interface class PasselApi {
  /// One page of the feed, newest first: the first page when [cursor] is null.
  Future<ItemPage> listItems({String? cursor});

  /// Sends a note or a link, and answers with the stored item.
  Future<Item> send(Outgoing outgoing);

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
  }) : _client = client,
       _baseUri = baseUri,
       _credentials = credentials;

  /// How long the event stream may take to answer. The request is aborted after it, so a server
  /// that accepts the connection but never answers doesn't leave it open.
  final Duration openTimeout;

  /// How long a list, send or delete request may take, headers and body together. The request is
  /// aborted after it. A send that timed out isn't retried: it may still have been stored, as a
  /// deletion may have gone through.
  final Duration requestTimeout;

  final http.Client _client;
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
  Future<Stream<List<int>>> openEvents({String? lastEventId}) async {
    final authorization = await _credentials.authorization();

    try {
      return await _openOnce(authorization, lastEventId);
    } on ApiException catch (e) {
      if (!e.isUnauthorized) rethrow;

      final renewed = await _credentials.renew(authorization);
      if (renewed == null) rethrow;

      return _openOnce(renewed, lastEventId);
    }
  }

  Future<Stream<List<int>>> _openOnce(
    String authorization,
    String? lastEventId,
  ) async {
    final abort = Completer<void>();
    final request =
        http.AbortableRequest(
            'GET',
            _uri('/api/events'),
            abortTrigger: abort.future,
          )
          ..headers.addAll({
            'Authorization': authorization,
            'Accept': 'text/event-stream',
            'Cache-Control': 'no-store',
            if (lastEventId != null && lastEventId.isNotEmpty)
              'Last-Event-ID': lastEventId,
          });

    void cancel() {
      if (!abort.isCompleted) abort.complete();
    }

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
          timedOut ? 'The event stream did not answer in time' : e.message,
        );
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
    // or the app closing) doesn't hold its connection open.
    late final StreamController<List<int>> controller;
    StreamSubscription<List<int>>? subscription;

    controller = StreamController<List<int>>(
      onListen: () {
        subscription = response.stream.listen(
          controller.add,
          onError: (Object e, StackTrace s) => controller.addError(
            e is http.ClientException ? ApiException.network(e.message) : e,
            s,
          ),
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
