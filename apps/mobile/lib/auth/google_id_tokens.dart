import 'package:google_sign_in/google_sign_in.dart';

/// Asks Google for an ID token for Passel.
abstract interface class GoogleIdTokens {
  /// Shows Google's account picker and answers with an ID token whose `nonce` claim is [nonce], or
  /// null when the user cancelled. Throws a [GoogleSignInFailure] otherwise.
  Future<String?> idToken({required String nonce});

  /// Forgets the account chosen, so the next sign-in asks again. Never throws.
  Future<void> signOut();
}

/// Why Google gave no ID token, other than the user cancelling.
final class GoogleSignInFailure implements Exception {
  const GoogleSignInFailure(this.message);

  final String message;

  @override
  String toString() => 'GoogleSignInFailure($message)';
}

/// Google's sign-in through Android's Credential Manager (`google_sign_in`). The server client id is
/// the web client's, which Google's Android sign-in asks for as the token's audience
/// (docs/api/README.md, "Google sign-in"); the Android client is matched by the package name and the
/// signing key's SHA-1, so no `google-services.json` is needed.
final class PlatformGoogleIdTokens implements GoogleIdTokens {
  PlatformGoogleIdTokens({required this.serverClientId});

  final String serverClientId;

  // The scopes the API asks for: the token's verified email is how the owner lets someone past the
  // signup cap. Credential Manager's ID token carries them already; the hint is for other platforms.
  static const _scopes = ['openid', 'profile', 'email'];

  @override
  Future<String?> idToken({required String nonce}) async {
    final google = GoogleSignIn.instance;

    try {
      // The nonce is set at initialize. On Android, initialize only keeps its parameters for the next
      // request, so calling it before each sign-in gives each its own nonce.
      await google.initialize(serverClientId: serverClientId, nonce: nonce);
      final account = await google.authenticate(scopeHint: _scopes);
      final idToken = account.authentication.idToken;

      if (idToken == null || idToken.isEmpty) {
        throw const GoogleSignInFailure('Google sent no ID token');
      }

      return idToken;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;

      throw GoogleSignInFailure(switch (e.code) {
        GoogleSignInExceptionCode.clientConfigurationError ||
        GoogleSignInExceptionCode.providerConfigurationError =>
          'Google sign-in is not set up for this build of Passel',
        GoogleSignInExceptionCode.uiUnavailable =>
          'Google sign-in could not open',
        _ => 'Google sign-in did not finish',
      });
    } on GoogleSignInFailure {
      rethrow;
    } on Object {
      // A platform error outside the package's own codes, such as no Google Play services
      throw const GoogleSignInFailure('Google sign-in did not finish');
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await GoogleSignIn.instance.signOut();
    } on Object {
      // Nothing to forget, or no Google on this device: signing out of Passel goes on regardless
    }
  }
}
