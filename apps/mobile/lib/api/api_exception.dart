import 'dart:convert';

/// A request that failed: with an HTTP status, or with none when no response arrived.
final class ApiException implements Exception {
  const ApiException({
    this.status,
    required this.message,
    this.type,
    this.unsent = false,
  });

  /// Reads an error response. Clients branch on the status, and show the problem's `detail`, or its
  /// `title` when there is no `detail`; a validation problem's first message is more useful than its
  /// generic title. A 401's body may be empty. The problem's `type` is kept for the errors a client
  /// must tell apart from others of the same status, such as [fullProblemType].
  factory ApiException.fromResponse(int status, String body) {
    String? message;
    String? type;

    try {
      final json = jsonDecode(body);

      if (json is Map<String, Object?>) {
        if (json['type'] case final String t) type = t;

        final errors = json['errors'];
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
    );
  }

  /// No response at all: the network failed, or the request was aborted.
  const ApiException.network(String message) : this(message: message);

  final int? status;
  final String message;

  /// The problem's `type` URI, when the response had one.
  final String? type;

  /// True when no request that could have taken effect reached the API: getting or renewing the
  /// credentials failed first. A deletion that failed so certainly didn't happen.
  final bool unsent;

  /// The `type` of the signup cap's 403: Passel has room for no more accounts.
  static const fullProblemType = 'https://passel.link/problems/full';

  /// The credentials were refused: the client stops retrying and shows that it is signed out.
  bool get isUnauthorized => status == 401;

  /// A sign-in that would create an account past the signup cap: the client shows "Passel is full".
  /// Recognised by its `type`, the one 403 a client tells apart (docs/api/README.md, "Errors").
  bool get isFull => status == 403 && type == fullProblemType;

  /// Worth retrying a `GET` or a `DELETE`: a server fault, or no response at all.
  bool get isTransient => status == null || status! >= 500;

  static String _fallback(int status) => switch (status) {
    401 => 'Signed out',
    404 => 'Not found',
    413 => 'Too large to send',
    >= 500 => 'Passel had a problem ($status)',
    _ => 'The request failed ($status)',
  };

  @override
  String toString() => 'ApiException(${status ?? 'no response'}: $message)';
}
