import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_exception.dart';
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
}

/// The API over HTTP, with the development scheme's `Authorization: Dev <user>`.
final class HttpPasselApi implements PasselApi {
  HttpPasselApi({
    required http.Client client,
    required Uri baseUri,
    required String devUser,
    this.openTimeout = const Duration(seconds: 45),
    this.requestTimeout = const Duration(seconds: 30),
  }) : _client = client,
       _baseUri = baseUri,
       _authorization = 'Dev $devUser';

  /// How long the event stream may take to answer. The request is aborted after it, so a server
  /// that accepts the connection but never answers doesn't leave it open.
  final Duration openTimeout;

  /// How long a list or send request may take, headers and body together. The request is aborted
  /// after it. A send that timed out isn't retried: it may still have been stored.
  final Duration requestTimeout;

  final http.Client _client;
  final Uri _baseUri;
  final String _authorization;

  Uri _uri(String path, [Map<String, String>? query]) => _baseUri.replace(
    path: '${_baseUri.path.replaceAll(RegExp(r'/+$'), '')}$path',
    queryParameters: query,
  );

  Map<String, String> get _headers => {
    'Authorization': _authorization,
    'Accept': 'application/json',
  };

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
  Future<Stream<List<int>>> openEvents({String? lastEventId}) async {
    final abort = Completer<void>();
    final request =
        http.AbortableRequest(
            'GET',
            _uri('/api/events'),
            abortTrigger: abort.future,
          )
          ..headers.addAll({
            'Authorization': _authorization,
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
        throw ApiException.fromResponse(response.statusCode, body);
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
          onDone: controller.close,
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

  /// Sends a request and reads its whole body, aborting it after [requestTimeout].
  Future<http.Response> _send(
    String method,
    Uri uri,
    Map<String, String> headers, {
    String? body,
  }) async {
    final abort = Completer<void>();
    var timedOut = false;
    final deadline = Timer(requestTimeout, () {
      timedOut = true;
      if (!abort.isCompleted) abort.complete();
    });

    final request = http.AbortableRequest(
      method,
      uri,
      abortTrigger: abort.future,
    )..headers.addAll(headers);
    if (body != null) request.body = body;

    try {
      return await http.Response.fromStream(await _client.send(request));
    } on http.ClientException catch (e) {
      throw ApiException.network(
        timedOut ? 'Passel did not answer in time' : e.message,
      );
    } finally {
      deadline.cancel();
    }
  }

  static T _decode<T>(http.Response response, T Function(Object? json) read) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException.fromResponse(response.statusCode, response.body);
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
