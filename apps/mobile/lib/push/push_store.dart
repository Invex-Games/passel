import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// What push keeps between runs: this installation's device id, which the background isolate checks
/// each push against, and whether the user has answered the feed's notification prompt. Each method
/// may throw.
abstract interface class PushStore {
  Future<String?> deviceId();

  Future<void> setDeviceId(String? id);

  Future<bool> promptAnswered();

  Future<void> setPromptAnswered();
}

/// The platform's secure storage, beside the session (lib/auth/token_store.dart), and like it left
/// out of backups and device-to-device transfer: a device id is one installation's.
final class SecurePushStore implements PushStore {
  SecurePushStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  static const _deviceKey = 'passel.device';
  static const _promptKey = 'passel.notification-prompt';

  final FlutterSecureStorage _storage;

  @override
  Future<String?> deviceId() async {
    final id = await _storage.read(key: _deviceKey);
    return id == null || id.isEmpty ? null : id;
  }

  @override
  Future<void> setDeviceId(String? id) => id == null
      ? _storage.delete(key: _deviceKey)
      : _storage.write(key: _deviceKey, value: id);

  @override
  Future<bool> promptAnswered() async =>
      await _storage.read(key: _promptKey) == 'answered';

  @override
  Future<void> setPromptAnswered() =>
      _storage.write(key: _promptKey, value: 'answered');
}

/// A store in memory, for tests.
final class MemoryPushStore implements PushStore {
  MemoryPushStore({this.device, this.answered = false});

  String? device;
  bool answered;

  @override
  Future<String?> deviceId() async => device;

  @override
  Future<void> setDeviceId(String? id) async => device = id;

  @override
  Future<bool> promptAnswered() async => answered;

  @override
  Future<void> setPromptAnswered() async => answered = true;
}

/// What this device calls itself: the name the user gave it in Android's settings, or else its
/// maker and model. Null when Android says nothing.
abstract interface class DeviceNames {
  Future<String?> name();
}

/// Asks MainActivity (android/app/src/main/kotlin/link/passel/app/MainActivity.kt).
final class PlatformDeviceNames implements DeviceNames {
  const PlatformDeviceNames();

  static const _channel = MethodChannel('link.passel.app/device');

  @override
  Future<String?> name() async {
    try {
      return await _channel.invokeMethod<String>('name');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
