import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../api/retry_after.dart';
import '../providers.dart';
import 'auth_api.dart';
import 'auth_state.dart';
import 'credentials.dart';
import 'google_id_tokens.dart';
import 'token_store.dart';

/// Signing in with Google and keeping Passel's tokens, as docs/api/README.md ("Google sign-in")
/// says, and the [Credentials] every other request uses:
///
/// - **Sign-in** asks Google for an ID token with a new nonce, exchanges it at `POST /api/auth/google`,
///   and stores the refresh token in secure storage. A 403 "Passel is full" shows [AuthFull].
/// - **The access token** is kept in memory only. It is refreshed when it has less than
///   [refreshMargin] left, or after a 401, and the request retried once.
/// - **One refresh at a time:** a rotated refresh token sent again signs the installation out, so
///   every caller waits on the refresh already running, and the new refresh token is stored before
///   the new access token is used. A refresh for an access token that was already replaced isn't
///   repeated.
/// - **Signed out** only by a 401 from refresh, never by a network failure, a server fault or a 429.
/// - **A refresh refused with 429** keeps the refresh token. Until its `Retry-After` has passed, no
///   refresh is sent: a caller keeps the access token while it lasts, as it may after an early
///   refresh, and is otherwise refused at once with a 429 carrying the wait that is left, so a send
///   doesn't sit past its own timeout waiting on it. The first caller after the wait sends the
///   next refresh, through the same single flight; the feed's stream, which reconnects no sooner than
///   `Retry-After`, is that caller when nothing else is.
/// - **A sign-in refused with 429** shows the sign-in page again with the wait.
/// - **Signing out** clears the tokens here first, then tells the API, best effort.
/// - **A deleted account** ([accountDeleted], once `AccountDeletion` has had the API delete it)
///   clears the tokens here and shows [AuthAccountDeleted].
///
/// [SignInMode.dev] keeps the development scheme, `Authorization: Dev <user>`, with nothing to sign in
/// to.
final class AuthController extends Notifier<AuthState> implements Credentials {
  /// How long before its expiry an access token is replaced.
  static const refreshMargin = Duration(seconds: 60);

  late SignInMode _mode;
  late AuthApi _api;
  late TokenStore _store;
  late GoogleIdTokens _google;
  late Duration Function() _now;
  late Random _random;

  // Changes at every sign-in and sign-out, so the result of a request started before is dropped
  int _epoch = 0;
  int _sessions = 0;

  // The session whose deletion is being sent, and the session whose earlier attempt may have gone
  // through without the app hearing so: either way, the account may be gone
  int? _deletionInFlight;
  int? _deletionDoubted;

  // The last session whose deletion was shown, so its late answer doesn't show it again
  int? _deletionShown;

  String? _refreshToken;
  String? _accessToken;
  Duration _accessExpiresAt = Duration.zero;
  Future<String?>? _refreshing;

  // When a refresh refused with 429 may be sent again, by [_now]; null when it may now
  Duration? _refreshAllowedAt;

  // The access tokens this session was given, newest last, so a 401 for a token from before a
  // sign-out isn't retried with the next session's
  final List<String> _sessionTokens = [];
  static const _sessionTokensKept = 8;

  // The store's reads and writes, one at a time in the order they were asked for, so a sign-out's
  // clear can't land after the next sign-in's write
  Future<void> _storeQueue = Future.value();

  Future<T> _stored<T>(Future<T> Function(TokenStore store) op) {
    final result = _storeQueue.then((_) => op(_store));
    _storeQueue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _clearStore() =>
      _stored((store) => store.clear()).catchError((Object _) {});

  @override
  AuthState build() {
    _mode = ref.read(signInModeProvider);
    _api = ref.read(authApiProvider);
    _store = ref.read(tokenStoreProvider);
    _google = ref.read(googleIdTokensProvider);
    _now = ref.read(monotonicClockProvider);
    _random = ref.read(secureRandomProvider);
    ref.onDispose(() => _epoch++);

    switch (_mode) {
      case SignInMode.dev:
        return AuthSignedIn(PasselUser(id: devUser, name: devUser), session: 0);
      case SignInMode.notConfigured:
        return const AuthNotConfigured();
      case SignInMode.google:
        scheduleMicrotask(_restore);
        return const AuthStarting();
    }
  }

  /// Whether there is a Google account to sign out of: false under the development scheme.
  bool get canSignOut => _mode == SignInMode.google;

  Future<void> _restore() async {
    final epoch = _epoch;
    StoredSession? stored;

    try {
      stored = await _stored((store) => store.read());
    } on Object {
      // Unreadable, for example after the Keystore key was lost: signed out, and the next sign-in
      // writes over it
      unawaited(_clearStore());
    }

    if (epoch != _epoch) return;

    if (stored == null) {
      state = const AuthSignedOut();
      return;
    }

    // The access token comes with the first request's refresh
    _refreshToken = stored.refreshToken;
    state = AuthSignedIn(stored.user, session: ++_sessions);
  }

  /// Signs in with Google. Does nothing while a sign-in is already running, or once signed in.
  Future<void> signIn() async {
    if (_mode != SignInMode.google) return;
    if (state is! AuthSignedOut && state is! AuthFull) return;

    final epoch = ++_epoch;
    state = const AuthSigningIn();

    final nonce = _newNonce();
    final String? idToken;

    try {
      idToken = await _google.idToken(nonce: nonce);
    } on Object catch (e) {
      // Any failure leaves the page ready for another try, never stuck on "Signing in"
      if (epoch == _epoch) {
        state = AuthSignedOut(
          message: e is GoogleSignInFailure
              ? e.message
              : 'Google sign-in did not finish',
        );
      }
      return;
    }

    if (epoch != _epoch) return;

    if (idToken == null) {
      // Cancelled
      state = const AuthSignedOut();
      return;
    }

    final PasselTokens tokens;

    try {
      tokens = await _api.signInWithGoogle(idToken: idToken, nonce: nonce);
    } on ApiException catch (e) {
      if (epoch != _epoch) return;

      if (e.isFull) {
        // Nothing was created; Google's choice is forgotten so another account can be tried
        unawaited(_google.signOut());
        state = AuthFull(e.message);
      } else if (e.isRateLimited) {
        state = AuthSignedOut(
          message:
              'Too many sign-ins from this network. Try again in '
              '${describeWait(e.retryAfter ?? minRetryAfter)}.',
        );
      } else {
        state = AuthSignedOut(
          message: e.isUnauthorized
              ? 'Passel did not accept that Google sign-in. Try again.'
              : e.message,
        );
      }
      return;
    }

    if (epoch != _epoch) return;

    try {
      await _stored(
        (store) => store.write(
          StoredSession(refreshToken: tokens.refreshToken, user: tokens.user),
        ),
      );
    } on Object {
      // Kept in memory: this run stays signed in, and the next one asks again
    }

    if (epoch != _epoch) {
      unawaited(_forgetOnServer(tokens.refreshToken));
      return;
    }

    _take(tokens);
    state = AuthSignedIn(tokens.user, session: ++_sessions);
  }

  /// Back from "Passel is full" to the sign-in page.
  void dismissFull() {
    if (state is AuthFull) state = const AuthSignedOut();
  }

  /// Signs this installation out: forgets the tokens here at once, then tells the API, best effort,
  /// and forgets the Google account chosen.
  Future<void> signOut() async {
    if (_mode != SignInMode.google) return;

    final refreshToken = _refreshToken;
    _clear();
    state = const AuthSignedOut();

    await Future.wait([
      _clearStore(),
      if (refreshToken != null) _forgetOnServer(refreshToken),
      _google.signOut(),
    ]);
  }

  /// The API deleted the account of [session]: forgets its tokens here, here only since the API has
  /// already ended them, forgets the Google account chosen, and shows [AuthAccountDeleted]. Applies
  /// even when a refused refresh has already signed the session out, as the account's streams ending
  /// can make happen first, but never to a later session.
  Future<void> accountDeleted({required int session}) async {
    if (_mode != SignInMode.google) return;
    // Already shown, by a refused refresh before the 204, and perhaps dismissed since
    if (session == _deletionShown) return;

    switch (state) {
      case AuthSignedIn(session: final current) when current == session:
        break;
      // Signed out with no session since: this one's, by its ended streams or by the user
      case AuthSignedOut() when session == _sessions:
        break;
      default:
        return;
    }

    _clear();
    _deletionShown = session;
    state = const AuthAccountDeleted();

    await Future.wait([_clearStore(), _google.signOut()]);
  }

  /// A deletion for [session] is on its way to the API ([inFlight] true), or no longer ([inFlight]
  /// false, once the API has answered it). While it is, a refresh the API refuses means the account
  /// is gone, and shows [AuthAccountDeleted] rather than the sign-in page.
  void deletionInFlight({required int session, required bool inFlight}) {
    if (inFlight) {
      if (_isSession(session)) _deletionInFlight = session;
    } else if (_deletionInFlight == session) {
      _deletionInFlight = null;
    }
  }

  /// Whether an earlier deletion for [session] may have deleted the account anyway: it had no
  /// answer, or a server fault ([doubted] true); or the API has since answered that nothing was
  /// deleted ([doubted] false). Until the session ends, a refresh the API refuses after a doubted
  /// deletion means the account is gone, as the contract's retry rule says.
  void deletionDoubted({required int session, required bool doubted}) {
    if (doubted) {
      if (_isSession(session)) _deletionDoubted = session;
    } else if (_deletionDoubted == session) {
      _deletionDoubted = null;
    }
  }

  bool _isSession(int session) => switch (state) {
    AuthSignedIn(session: final current) => current == session,
    _ => false,
  };

  /// From "Account deleted" on to the sign-in page.
  void dismissDeleted() {
    if (state is AuthAccountDeleted) state = const AuthSignedOut();
  }

  // ---- Credentials -----------------------------------------------------------------------------

  @override
  Future<String> authorization() async {
    if (_mode == SignInMode.dev) return devAuthorization(devUser, devDevice);

    if (_accessToken case final token? when _fresh) return 'Bearer $token';

    final String? token;

    try {
      token = await _refresh();
    } on ApiException catch (e) {
      // Refreshed early, inside the margin: the token in hand still works until it expires
      if (e.isRateLimited) {
        if (_accessToken case final current? when _now() < _accessExpiresAt) {
          return 'Bearer $current';
        }
      }
      rethrow;
    }

    if (token == null) throw _signedOut;
    return 'Bearer $token';
  }

  @override
  Future<String?> renew(String rejected) async {
    if (_mode == SignInMode.dev) return null;

    // A request from an earlier session, signed out since: never retried as this one's
    final rejectedToken = rejected.startsWith('Bearer ')
        ? rejected.substring('Bearer '.length)
        : rejected;
    if (!_sessionTokens.contains(rejectedToken)) return null;

    // Another request already replaced the access token that was refused
    if (_accessToken case final token?
        when _fresh && 'Bearer $token' != rejected) {
      return 'Bearer $token';
    }

    final token = await _refresh();
    return token == null ? null : 'Bearer $token';
  }

  static const _signedOut = ApiException(status: 401, message: 'Signed out');

  /// A refresh refused with 429, or held back for one, as the callers see it: [wait] is how long is
  /// left until a refresh may be sent.
  static ApiException _refreshLimited(Duration wait) {
    final atLeast = wait < minRetryAfter ? minRetryAfter : wait;
    return ApiException(
      status: 429,
      message:
          'Too many requests from this network. Try again in '
          '${describeWait(atLeast)}.',
      retryAfter: atLeast,
    );
  }

  bool get _fresh => _now() + refreshMargin < _accessExpiresAt;

  /// The new access token, or null when signed out. Throws an [ApiException] when the refresh failed
  /// for another reason, keeping the refresh token for next time.
  Future<String?> _refresh() {
    if (_refreshing case final running?) return running;

    if (_refreshAllowedAt case final allowedAt?) {
      final left = allowedAt - _now();
      if (left > Duration.zero) {
        return Future.error(_refreshLimited(left));
      }
      _refreshAllowedAt = null;
    }

    final refresh = _runRefresh();
    _refreshing = refresh;
    return refresh.whenComplete(() {
      if (identical(_refreshing, refresh)) _refreshing = null;
    });
  }

  Future<String?> _runRefresh() async {
    final epoch = _epoch;
    final refreshToken = _refreshToken;
    if (refreshToken == null) return null;

    final PasselTokens tokens;

    try {
      tokens = await _api.refresh(refreshToken);
    } on ApiException catch (e) {
      if (epoch != _epoch) return null;

      if (e.isUnauthorized) {
        // After a deletion that may have gone through, the account is gone: its tokens ended with it
        if (state case AuthSignedIn(:final session)
            when session == _deletionInFlight || session == _deletionDoubted) {
          _clear();
          _deletionShown = session;
          state = const AuthAccountDeleted();
          await Future.wait([_clearStore(), _google.signOut()]);
          return null;
        }

        // Expired, reused, signed out elsewhere, or the account is gone
        _clear();
        state = const AuthSignedOut(
          message: 'Signed out of Passel. Sign in again.',
        );
        await _clearStore();
        return null;
      }

      // The refresh token still works; nothing is sent until the API's wait has passed
      if (e.isRateLimited) {
        _refreshAllowedAt = _now() + (e.retryAfter ?? minRetryAfter);
        throw _refreshLimited(e.retryAfter ?? minRetryAfter);
      }

      rethrow;
    }

    if (epoch != _epoch) {
      // Signed out meanwhile: the new refresh token mustn't outlive the sign-out
      unawaited(_forgetOnServer(tokens.refreshToken));
      return null;
    }

    // Stored before the access token is used, so that a crash now doesn't leave the app holding the
    // old one, which the API has already rotated
    try {
      await _stored(
        (store) => store.write(
          StoredSession(refreshToken: tokens.refreshToken, user: tokens.user),
        ),
      );
    } on Object {
      // Kept in memory for this run
    }

    if (epoch != _epoch) {
      // The sign-out's clear was queued after this write, so the store is left to it: a clear here
      // could land after the next sign-in's write
      unawaited(_forgetOnServer(tokens.refreshToken));
      return null;
    }

    _take(tokens);

    if (state case AuthSignedIn(:final user, :final session)
        when user != tokens.user) {
      state = AuthSignedIn(tokens.user, session: session);
    }

    return tokens.accessToken;
  }

  void _take(PasselTokens tokens) {
    _refreshToken = tokens.refreshToken;
    _accessToken = tokens.accessToken;
    _accessExpiresAt = _now() + tokens.expiresIn;
    _sessionTokens.add(tokens.accessToken);
    if (_sessionTokens.length > _sessionTokensKept) _sessionTokens.removeAt(0);
  }

  void _clear() {
    _epoch++;
    _deletionInFlight = null;
    _deletionDoubted = null;
    _refreshToken = null;
    _accessToken = null;
    _accessExpiresAt = Duration.zero;
    _refreshing = null;
    _refreshAllowedAt = null;
    _sessionTokens.clear();
  }

  Future<void> _forgetOnServer(String refreshToken) =>
      _api.signOut(refreshToken).catchError((Object _) {});

  /// 16 random bytes in hex: a new one for every sign-in.
  String _newNonce() =>
      [for (var i = 0; i < 16; i++) _random.nextInt(256)]
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
}
