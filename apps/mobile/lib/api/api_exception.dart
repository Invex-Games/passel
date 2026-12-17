import 'dart:convert';

/// A request that failed: with an HTTP status, or with none when no response arrived.
final class ApiException implements Exception {
  const ApiException({this.status, required this.message});

  /// Reads an error response. Clients branch on the status, and show the problem's `detail`, or its
  /// `title` when there is no `detail`; a validation problem's first message is more useful than its
  /// generic title. A 401's body may be empty.
  factory ApiException.fromResponse(int status, String body) {
    String? message;

    try {
      final json = jsonDecode(body);

      if (json is Map<String, Object?>) {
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

    return ApiException(status: status, message: message ?? _fallback(status));
  }

  /// No response at all: the network failed, or the request was aborted.
  const ApiException.network(String message) : this(message: message);

  final int? status;
  final String message;

  /// The credentials were refused: the client stops retrying and shows that it is signed out.
  bool get isUnauthorized => status == 401;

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
