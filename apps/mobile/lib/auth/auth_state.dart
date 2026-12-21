import 'auth_api.dart';

/// How the app signs in, from the build values (`signInModeProvider` in lib/providers.dart).
enum SignInMode {
  /// The development scheme, `Authorization: Dev <user>`: a debug or profile build with no Google
  /// client id.
  dev,

  /// Google sign-in and Passel's tokens.
  google,

  /// A release build with no Google client id, which can't sign in at all.
  notConfigured,
}

/// Where signing in stands, which decides the screen the app shows.
sealed class AuthState {
  const AuthState();
}

/// Reading the stored session at start.
final class AuthStarting extends AuthState {
  const AuthStarting();
}

/// No session: the sign-in page, with why when there is something to say.
final class AuthSignedOut extends AuthState {
  const AuthSignedOut({this.message});

  final String? message;
}

/// Waiting for Google or for Passel to answer a sign-in.
final class AuthSigningIn extends AuthState {
  const AuthSigningIn();
}

/// The signup cap refused a new account: the "Passel is full" page, with the API's `detail`.
final class AuthFull extends AuthState {
  const AuthFull(this.detail);

  final String detail;
}

/// Signed in. [session] changes at every sign-in, so what belongs to one installation, such as the
/// feed, starts again with the next.
final class AuthSignedIn extends AuthState {
  const AuthSignedIn(this.user, {required this.session});

  final PasselUser user;
  final int session;
}

/// The account was deleted, and its tokens forgotten: the "Account deleted" page, until the user goes
/// on to the sign-in page. Nothing signs in again from here on its own, since the same Google account
/// would create a new, empty account.
final class AuthAccountDeleted extends AuthState {
  const AuthAccountDeleted();
}

/// A release build made without the Google client id.
final class AuthNotConfigured extends AuthState {
  const AuthNotConfigured();
}
