import 'dart:convert';

import 'retry_after.dart';

/// A request that failed: with an HTTP status, or with none when no response arrived.
final class ApiException implements Exception {
  const ApiException({
    this.status,
    required this.message,
    this.type,
    this.fields = const {},
    this.unsent = false,
    this.retryAfter,
  });

  /// Reads an error response. Clients branch on the status, and show the problem's `detail`, or its
  /// `title` when there is no `detail`; a validation problem's first message is more useful than its
  /// generic title. A 401's body may be empty. The problem's `type` is kept for the errors a client
  /// must tell apart from others of the same status, such as [fullProblemType].
  ///
  /// A 429 keeps its `Retry-After` from [headers] as [retryAfter], and its message is the app's own,
  /// with the wait in it: the problem's `detail` names the header rather than the wait.
  factory ApiException.fromResponse(
    int status,
    String body, {
    Map<String, String> headers = const {},
    DateTime Function() now = DateTime.now,
  }) {
    if (status == 429) {
      final wait = rateLimitWait(headers['retry-after'], now());
      return ApiException(
        status: status,
        message: 'Too many requests. Try again in ${describeWait(wait)}.',
        retryAfter: wait,
      );
    }

    String? message;
    String? type;
    var fields = const <String>{};

    try {
      final json = jsonDecode(body);

      if (json is Map<String, Object?>) {
        if (json['type'] case final String t) type = t;

        final errors = json['errors'];
        if (errors is Map) fields = errors.keys.whereType<String>().toSet();
        final first = errors is Map
            ? errors.values
                  .expand((v) => v is List ? v : const [])
                  .whereType<String>()
                  .firstOrNull
            : null;

        message = switch (json['detail']) {
          final String detail when detail.isNotEmpty => detail,
          _ =>
            first ?? (json['title'] is String ? json['title'] as String : null),
        };
      }
    } on FormatException {
      // Not a problem body: fall back to the status
    }

    return ApiException(
      status: status,
      message: message ?? _fallback(status),
      type: type,
      fields: fields,
    );
  }

  /// No response at all: the network failed, or the request was aborted.
  const ApiException.network(String message) : this(message: message);

  final int? status;
  final String message;

  /// The problem's `type` URI, when the response had one.
  final String? type;

  /// The fields a validation problem names in `errors`, such as `uploadId` for a send that names no
  /// upload waiting to be sent. Empty for any other failure.
  final Set<String> fields;

  /// True when no request that could have taken effect reached the API: getting or renewing the
  /// credentials failed first. A deletion that failed so certainly didn't happen.
  final bool unsent;

  /// How long to wait before trying again, for a 429: its `Retry-After`, held between a second and
  /// ten minutes, or a minute when it has none. Null for any other failure.
  final Duration? retryAfter;

  /// A copy marked [unsent], keeping everything else.
  ApiException asUnsent() => ApiException(
    status: status,
    message: message,
    type: type,
    fields: fields,
    unsent: true,
    retryAfter: retryAfter,
  );

  /// The `type` of the signup cap's 403: Passel has room for no more accounts.
  static const fullProblemType = 'https://passel.link/problems/full';

  /// The `type`s of an upload's refusals (docs/api/README.md, "The limits"): the file is over
  /// 100 MB, the user's files would be over 1 GB, and the server's disk is short of space.
  static const fileTooLargeProblemType =
      'https://passel.link/problems/file-too-large';
  static const storageFullProblemType =
      'https://passel.link/problems/storage-full';
  static const serverStorageFullProblemType =
      'https://passel.link/problems/server-storage-full';

  /// The credentials were refused: the client stops retrying and shows that it is signed out.
  bool get isUnauthorized => status == 401;

  /// A sign-in that would create an account past the signup cap: the client shows "Passel is full".
  /// Recognised by its `type`, the one 403 a client tells apart (docs/api/README.md, "Errors").
  bool get isFull => status == 403 && type == fullProblemType;

  /// An upload over the API's 100 MB.
  bool get isFileTooLarge => status == 413 && type == fileTooLargeProblemType;

  /// An upload that doesn't fit in the user's 1 GB. Deleting files makes room.
  bool get isStorageFull => status == 409 && type == storageFullProblemType;

  /// An upload the server's disk has no room for. Nothing the user does helps, and the app doesn't
  /// send it again on its own.
  bool get isServerStorageFull =>
      status == 507 && type == serverStorageFullProblemType;

  /// A send that names an upload the API doesn't have waiting: sent already, over an hour old, or
  /// never there.
  bool get isUploadGone => status == 400 && fields.contains('uploadId');

  /// Past one of the API's rate limits (docs/api/README.md, "Rate limits"): nothing was read or
  /// changed, and the same request may be sent again after [retryAfter]. Never a sign-out.
  bool get isRateLimited => status == 429;

  /// Worth retrying a `GET` or a `DELETE`: a server fault, or no response at all.
  bool get isTransient => status == null || status! >= 500;

  static String _fallback(int status) => switch (status) {
    401 => 'Signed out',
    404 => 'Not found',
    408 => 'Passel stopped waiting for the rest',
    413 => 'Too large to send',
    >= 500 => 'Passel had a problem ($status)',
    _ => 'The request failed ($status)',
  };

  @override
  String toString() => 'ApiException(${status ?? 'no response'}: $message)';
}
