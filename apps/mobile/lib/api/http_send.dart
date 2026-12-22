import 'dart:async';
import 'dart:io' show IOException;

import 'package:http/http.dart' as http;

import 'api_exception.dart';

/// Sends a request and reads its whole body, aborting it after [timeout]. A failure with no response
/// throws [ApiException.network]; any response, whatever its status, is returned.
Future<http.Response> sendRequest(
  http.Client client,
  String method,
  Uri uri,
  Map<String, String> headers, {
  String? body,
  required Duration timeout,
}) async {
  final abort = Completer<void>();
  var timedOut = false;
  final deadline = Timer(timeout, () {
    timedOut = true;
    if (!abort.isCompleted) abort.complete();
  });

  final request = http.AbortableRequest(method, uri, abortTrigger: abort.future)
    ..headers.addAll(headers);
  if (body != null) request.body = body;

  try {
    return await http.Response.fromStream(await client.send(request));
  } on http.ClientException catch (e) {
    throw ApiException.network(
      timedOut ? 'Passel did not answer in time' : e.message,
    );
  } on IOException {
    // package:http lets a failed TLS handshake through as it is
    throw const ApiException.network('Passel could not be reached');
  } finally {
    deadline.cancel();
  }
}

/// [path] under [base], keeping any path [base] has.
Uri apiUri(Uri base, String path, [Map<String, String>? query]) => base.replace(
  path: '${base.path.replaceAll(RegExp(r'/+$'), '')}$path',
  queryParameters: query,
);
