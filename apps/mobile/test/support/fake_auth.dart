import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:passel/api/api_exception.dart';
import 'package:passel/auth/auth_api.dart';
import 'package:passel/auth/google_id_tokens.dart';
import 'package:passel/auth/token_store.dart';

import 'fake_passel_api.dart';

/// A shared fixture in docs/api/fixtures, from the package's root, where `flutter test` runs.
String fixture(String path) =>
    File('../../docs/api/fixtures/$path').readAsStringSync();

/// The API's answer to a sign-in past the signup cap, from the shared fixture.
ApiException fullProblem() =>
    ApiException.fromResponse(403, fixture('problems/full.json'));

/// The API's answer to a refresh token it no longer takes, from the shared fixture.
ApiException refusedRefresh() =>
    ApiException.fromResponse(401, fixture('problems/unauthorized.json'));

const user = PasselUser(id: 'Rb4nT8kWq2Lm9Zx3VcP7sYd', name: 'Test User');

/// Tokens numbered [n], so a test can tell which rotation it holds: `access-n` and `refresh-n`.
PasselTokens tokens(
  int n, {
  Duration expiresIn = const Duration(minutes: 15),
}) => PasselTokens(
  accessToken: 'access-$n',
  expiresIn: expiresIn,
  refreshToken: 'refresh-$n',
  user: user,
);

/// The auth endpoints, each request waiting until the test answers it.
final class FakeAuthApi implements AuthApi {
  final List<PendingRequest<PasselTokens>> signIns = [];
  final List<PendingRequest<PasselTokens>> refreshes = [];

  /// The refresh tokens signed out, in order.
  final List<String> signedOut = [];

  /// The nonces sent with each sign-in, in order.
  final List<String> nonces = [];

  @override
  Future<PasselTokens> signInWithGoogle({
    required String idToken,
    required String nonce,
  }) {
    nonces.add(nonce);
    final request = PendingRequest<PasselTokens>(idToken);
    signIns.add(request);
    return request.future;
  }

  @override
  Future<PasselTokens> refresh(String refreshToken) {
    final request = PendingRequest<PasselTokens>(refreshToken);
    refreshes.add(request);
    return request.future;
  }

  @override
  Future<void> signOut(String refreshToken) async =>
      signedOut.add(refreshToken);
}

/// Google's account picker: answers with an ID token for the nonce, or null for a cancel.
final class FakeGoogle implements GoogleIdTokens {
  /// What the next sign-ins answer, in order: a token, null (cancelled) or a [GoogleSignInFailure].
  /// Once empty, each answers `google-id-token`.
  final List<Object?> answers = [];

  final List<String> nonces = [];
  int signOuts = 0;

  @override
  Future<String?> idToken({required String nonce}) async {
    nonces.add(nonce);
    if (answers.isEmpty) return 'google-id-token';

    final answer = answers.removeAt(0);
    if (answer is Exception || answer is Error) throw answer as Object;
    return answer as String?;
  }

  @override
  Future<void> signOut() async => signOuts++;
}

/// A store in memory that records every write, and can fail.
final class RecordingTokenStore implements TokenStore {
  RecordingTokenStore([this.session]);

  StoredSession? session;
  final List<String> written = [];
  Object? readError;

  @override
  Future<StoredSession?> read() async {
    if (readError case final error?) throw error;
    return session;
  }

  @override
  Future<void> write(StoredSession session) async {
    written.add(session.refreshToken);
    this.session = session;
  }

  @override
  Future<void> clear() async => session = null;
}

/// A clock the test moves on.
final class FakeClock {
  Duration now = Duration.zero;

  Duration call() => now;
}

/// [tokens] as the API sends them.
String tokensJson(PasselTokens t) => jsonEncode({
  'accessToken': t.accessToken,
  'expiresIn': t.expiresIn.inSeconds,
  'refreshToken': t.refreshToken,
  'user': t.user.toJson(),
});

/// A store whose writes wait for [gate], when it is set, as a slow Keystore would.
final class GatedTokenStore implements TokenStore {
  GatedTokenStore([this.session]);

  StoredSession? session;
  Completer<void>? gate;

  @override
  Future<StoredSession?> read() async => session;

  @override
  Future<void> write(StoredSession session) async {
    await gate?.future;
    this.session = session;
  }

  @override
  Future<void> clear() async => session = null;
}

/// The API's answer past a rate limit, from the shared fixture, with [retryAfter] in seconds.
ApiException tooManyRequests(int retryAfter) => ApiException.fromResponse(
  429,
  fixture('problems/too-many-requests.json'),
  headers: {'retry-after': '$retryAfter'},
);
