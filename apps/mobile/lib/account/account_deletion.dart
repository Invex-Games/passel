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
/// - **A 401** after an attempt that may have gone through (no response, or a server fault) is the
///   retry of a deletion that did: the account and its tokens are gone. A 401 on the first attempt
///   is only a sign-out, since the session may have ended some other way, and the refused refresh
///   behind it has already shown the sign-in page.
/// - **Any other failure** keeps the session and the stored tokens, for the user to try again.
///
/// Only a Google session can be deleted: the development scheme's user id is its name, not the
/// API's id, and it has no signed-out state to come back to.
final class AccountDeletion {
  AccountDeletion(this._ref);

  final Ref _ref;

  bool _running = false;

  // The session whose last attempt may have deleted the account without the app hearing so
  int? _uncertainSession;

  /// Whether the signed-in session can delete its account.
  bool get available => _ref.read(authProvider.notifier).canSignOut;

  /// Deletes the account. Null when it is done; otherwise why it isn't, for the user to read before
  /// trying again. Does nothing, and answers null, while a deletion runs or when nobody is signed in.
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
    try {
      await _ref.read(passelApiProvider).deleteAccount(userId);
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        if (_uncertainSession == session) {
          await _deleted(session);
          return null;
        }
        return 'Signed out of Passel before the account was deleted. Sign in '
            'again to delete it.';
      }

      if (e.status == 400) {
        return 'Passel did not delete anything: this device is signed in to '
            'a different account from the one Passel expected. Sign out, sign '
            'in again, and try again.';
      }

      _uncertainSession = session;
      return e.status == null
          ? 'The deletion did not finish: Passel could not be reached. Check '
                'the connection and try again.'
          : 'The deletion did not finish: ${_sentence(e.message)} Try again.';
    }

    await _deleted(session);
    return null;
  }

  Future<void> _deleted(int session) {
    _uncertainSession = null;
    return _ref.read(authProvider.notifier).accountDeleted(session: session);
  }
}

String _sentence(String text) =>
    RegExp(r'[.!?]$').hasMatch(text) ? text : '$text.';

final accountDeletionProvider = Provider<AccountDeletion>(AccountDeletion.new);
