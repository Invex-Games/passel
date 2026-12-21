import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../auth/auth_state.dart';
import '../providers.dart';

/// Deleting the signed-in user's account, as docs/api/README.md ("Deleting") says, once the user has
/// confirmed it:
///
/// - **The id** sent is the signed-in user's, as the sign-in gave it and the account page shows it,
///   never one asked for again with the same token, which would always match. A 400 means it isn't
///   the caller's account, and nothing was deleted.
/// - **A 204** clears the tokens and shows "Account deleted" ([AuthAccountDeleted]).
/// - **While a request is on its way, and after one had no answer or a server fault,** the account
///   may be gone (`AuthController.deletionInFlight` and `deletionDoubted`). A refresh the API
///   refuses meanwhile, from a retry or from the feed reconnecting to its ended stream, whichever
///   comes first, means the account is gone, and shows "Account deleted". An answer that nothing
///   was deleted (a 400, or a 401 the refresh got past) clears the doubt. A failure to get the
///   credentials before anything was sent ([ApiException.unsent]) adds none.
/// - **A 401** has already been through a refresh: a refused one has shown the deleted page or the
///   sign-in page. One the refresh got past leaves the session as it was, and nothing deleted.
/// - **Any other failure** keeps the session and the stored tokens, for the user to try again.
///
/// Only a Google session can be deleted: the development scheme's user id is its name, not the
/// API's id, and it has no signed-out state to come back to.
final class AccountDeletion {
  AccountDeletion(this._ref);

  final Ref _ref;

  bool _running = false;

  /// Whether the signed-in session can delete its account.
  bool get available => _ref.read(authProvider.notifier).canSignOut;

  /// Deletes the account. Null when it is done, or when the session has ended meanwhile; otherwise
  /// why it isn't, for the user to read before trying again. Does nothing, and answers null, while
  /// a deletion runs or when nobody is signed in.
  Future<String?> delete() async {
    if (_running || !available) return null;
    if (_ref.read(authProvider) case AuthSignedIn(
      :final user,
      :final session,
    )) {
      _running = true;
      try {
        return await _delete(user.id, session);
      } finally {
        _running = false;
      }
    }
    return null;
  }

  Future<String?> _delete(String userId, int session) async {
    final auth = _ref.read(authProvider.notifier);

    try {
      await _ref
          .read(passelApiProvider)
          .deleteAccount(
            userId,
            inFlight: (inFlight) =>
                auth.deletionInFlight(session: session, inFlight: inFlight),
          );
    } on ApiException catch (e) {
      auth.deletionInFlight(session: session, inFlight: false);

      if (e.isUnauthorized) {
        // A refused refresh has already shown the deleted page or the sign-in page
        if (!_current(session)) return null;

        auth.deletionDoubted(session: session, doubted: false);
        return 'Passel did not accept this device\'s sign-in, so nothing was '
            'deleted. Sign out, sign in again, and try again.';
      }

      if (e.status == 400) {
        auth.deletionDoubted(session: session, doubted: false);
        return 'Passel did not delete anything: this device is signed in to '
            'a different account from the one Passel expected. Sign out, sign '
            'in again, and try again.';
      }

      // Sent, with no answer or a server fault: it may have deleted the account. Any other answer
      // (a 404, a 413, a 415) deleted nothing, and leaves an earlier attempt's doubt as it was
      if (!e.unsent && e.isTransient) {
        auth.deletionDoubted(session: session, doubted: true);
      }

      return e.status == null
          ? 'The deletion did not finish: Passel could not be reached. Check '
                'the connection and try again.'
          : 'The deletion did not finish: ${_sentence(e.message)} Try again.';
    }

    await auth.accountDeleted(session: session);
    return null;
  }

  bool _current(int session) => switch (_ref.read(authProvider)) {
    AuthSignedIn(session: final current) => current == session,
    _ => false,
  };
}

String _sentence(String text) =>
    RegExp(r'[.!?]$').hasMatch(text) ? text : '$text.';

final accountDeletionProvider = Provider<AccountDeletion>(AccountDeletion.new);
