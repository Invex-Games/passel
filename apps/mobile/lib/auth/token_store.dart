import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'auth_api.dart';

/// What the app keeps between runs once signed in: the installation's refresh token and the user it
/// is for. The access token is kept in memory only.
final class StoredSession {
  const StoredSession({required this.refreshToken, required this.user});

  final String refreshToken;
  final PasselUser user;

  static StoredSession? tryParse(String text) {
    try {
      if (jsonDecode(text)
          case {
            'refreshToken': final String refreshToken,
            'user': final Object? user,
          }
          when refreshToken.isNotEmpty) {
        if (PasselUser.tryParse(user) case final user?) {
          return StoredSession(refreshToken: refreshToken, user: user);
        }
      }
    } on FormatException {
      // Not what the app wrote: as if nothing were stored
    }

    return null;
  }

  String toJsonText() =>
      jsonEncode({'refreshToken': refreshToken, 'user': user.toJson()});

  @override
  String toString() => 'StoredSession(user: ${user.id})';
}

/// Where the session is kept between runs. Each method may throw: the caller treats a failed read as
/// signed out.
abstract interface class TokenStore {
  Future<StoredSession?> read();

  Future<void> write(StoredSession session);

  Future<void> clear();
}

/// The platform's secure storage: on Android, values encrypted with a key in the Android Keystore.
/// The app is left out of Android's backups (`android:allowBackup="false"`), and the store's files out
/// of device-to-device transfer too, which that flag doesn't stop on Android 12 and later
/// (`res/xml/data_extraction_rules.xml`): a copy couldn't be decrypted without this device's Keystore
/// key, and would hold a refresh token another device had used. A store that can't be read anyway
/// signs the user out.
final class SecureTokenStore implements TokenStore {
  SecureTokenStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'passel.session';

  final FlutterSecureStorage _storage;

  @override
  Future<StoredSession?> read() async {
    final text = await _storage.read(key: _key);
    return text == null ? null : StoredSession.tryParse(text);
  }

  @override
  Future<void> write(StoredSession session) =>
      _storage.write(key: _key, value: session.toJsonText());

  @override
  Future<void> clear() => _storage.delete(key: _key);
}

/// A store in memory, for tests and for a build that keeps nothing between runs.
final class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([this.session]);

  StoredSession? session;

  @override
  Future<StoredSession?> read() async => session;

  @override
  Future<void> write(StoredSession session) async => this.session = session;

  @override
  Future<void> clear() async => session = null;
}
