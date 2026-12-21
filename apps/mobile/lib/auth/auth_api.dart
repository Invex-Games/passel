import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api/api_exception.dart';
import '../api/http_send.dart';

/// The signed-in user, as the API names them.
final class PasselUser {
  const PasselUser({required this.id, this.name});

  final String id;

  /// The Google profile's name, or null when it has none.
  final String? name;

  Map<String, Object?> toJson() => {'id': id, 'name': name};

  static PasselUser? tryParse(Object? json) => switch (json) {
    {'id': final String id, 'name': final String? name} when id.isNotEmpty =>
      PasselUser(id: id, name: name),
    _ => null,
  };

  @override
  bool operator ==(Object other) =>
      other is PasselUser && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

/// Passel's tokens, from a sign-in or a refresh (the `Tokens` schema in docs/api/openapi.yaml).
final class PasselTokens {
  const PasselTokens({
    required this.accessToken,
    required this.expiresIn,
    required this.refreshToken,
    required this.user,
  });

  final String accessToken;

  /// How long the access token lasts, counted from the response, so the app doesn't depend on its
  /// own clock.
  final Duration expiresIn;

  /// The installation's refresh token, which the next refresh replaces.
  final String refreshToken;

  final PasselUser user;

  /// Throws a [FormatException] when [json] breaks the contract.
  factory PasselTokens.fromJson(Object? json) {
    if (json
        case {
          'accessToken': final String accessToken,
          'expiresIn': final int expiresIn,
          'refreshToken': final String refreshToken,
          'user': final Object? user,
        }
        when accessToken.isNotEmpty &&
            refreshToken.isNotEmpty &&
            expiresIn > 0) {
      if (PasselUser.tryParse(user) case final user?) {
        return PasselTokens(
          accessToken: accessToken,
          expiresIn: Duration(seconds: expiresIn),
          refreshToken: refreshToken,
          user: user,
        );
      }
    }

    throw const FormatException('The tokens are not in the expected shape');
  }

  // The tokens are secret: never in a log
  @override
  String toString() => 'PasselTokens(user: ${user.id}, expiresIn: $expiresIn)';
}

/// The three `/api/auth` endpoints, which need no credentials. Each throws an [ApiException] when the
/// request fails.
abstract interface class AuthApi {
  /// Exchanges a Google ID token, and the nonce given to Google for it, for Passel's tokens. A 403
  /// with [ApiException.isFull] means the signup cap refused a new account.
  Future<PasselTokens> signInWithGoogle({
    required String idToken,
    required String nonce,
  });

  /// Swaps the refresh token for new tokens; the one sent stops working. A 401 means the installation
  /// is signed out.
  Future<PasselTokens> refresh(String refreshToken);

  /// Signs the installation out. The API answers 204 for any refresh token.
  Future<void> signOut(String refreshToken);
}

final class HttpAuthApi implements AuthApi {
  HttpAuthApi({
    required http.Client client,
    required Uri baseUri,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _client = client,
       _baseUri = baseUri;

  final http.Client _client;
  final Uri _baseUri;
  final Duration requestTimeout;

  @override
  Future<PasselTokens> signInWithGoogle({
    required String idToken,
    required String nonce,
  }) async => _tokens(
    await _post('/api/auth/google', {'idToken': idToken, 'nonce': nonce}),
  );

  @override
  Future<PasselTokens> refresh(String refreshToken) async =>
      _tokens(await _post('/api/auth/refresh', {'refreshToken': refreshToken}));

  @override
  Future<void> signOut(String refreshToken) async {
    final response = await _post('/api/auth/sign-out', {
      'refreshToken': refreshToken,
    });

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException.fromResponse(
        response.statusCode,
        response.body,
        headers: response.headers,
      );
    }
  }

  Future<http.Response> _post(String path, Map<String, String> body) =>
      sendRequest(
        _client,
        'POST',
        apiUri(_baseUri, path),
        {'Accept': 'application/json', 'Content-Type': 'application/json'},
        body: jsonEncode(body),
        timeout: requestTimeout,
      );

  static PasselTokens _tokens(http.Response response) {
    if (response.statusCode != 200) {
      throw ApiException.fromResponse(
        response.statusCode,
        response.body,
        headers: response.headers,
      );
    }

    try {
      return PasselTokens.fromJson(jsonDecode(utf8.decode(response.bodyBytes)));
    } on FormatException catch (e) {
      throw ApiException(
        status: response.statusCode,
        message: 'Passel sent a response the app cannot read: ${e.message}',
      );
    }
  }
}
