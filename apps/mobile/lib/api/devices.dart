/// One of the user's devices: one sign-in of one client (the `Device` schema in
/// docs/api/openapi.yaml, and docs/api/README.md, "Devices and push").
final class Device {
  const Device({
    required this.id,
    required this.name,
    required this.kind,
    required this.signedInAt,
    required this.lastSeenAt,
    required this.current,
    required this.push,
  });

  /// The device's public id, which only signing it out names.
  final String id;

  /// What the device calls itself, or null until it says.
  final String? name;

  /// `android`, `web` or `extension`, or null until it says. A kind the app doesn't know is kept as
  /// it came, so a later client still shows up.
  final String? kind;

  final DateTime signedInAt;

  /// When the device last signed in or refreshed its tokens: up to 15 minutes behind real use.
  final DateTime lastSeenAt;

  /// Whether this is the caller's own device.
  final bool current;

  /// Whether the device has an FCM token, so new items are pushed to it.
  final bool push;

  /// Null when [json] isn't a device the contract describes.
  static Device? tryParse(Object? json) {
    if (json
        case {
          'id': final String id,
          'name': final String? name,
          'kind': final String? kind,
          'signedInAt': final String signedInAt,
          'lastSeenAt': final String lastSeenAt,
          'current': final bool current,
          'push': final bool push,
        }
        when id.isNotEmpty) {
      final signedIn = DateTime.tryParse(signedInAt);
      final lastSeen = DateTime.tryParse(lastSeenAt);
      if (signedIn == null || lastSeen == null) return null;

      return Device(
        id: id,
        name: name,
        kind: kind,
        signedInAt: signedIn,
        lastSeenAt: lastSeen,
        current: current,
        push: push,
      );
    }

    return null;
  }

  /// The devices of a `GET /api/devices` response. Throws a [FormatException] when [json] breaks the
  /// contract.
  static List<Device> listFromJson(Object? json) {
    if (json case {'devices': final List<Object?> devices}) {
      return [
        for (final device in devices)
          tryParse(device) ??
              (throw const FormatException(
                'A device is not in the expected shape',
              )),
      ];
    }

    throw const FormatException('The device list is not in the expected shape');
  }
}

/// The longest device name the API takes.
const maxDeviceNameLength = 64;

/// [raw] as the API takes a device name: control characters and runs of white space as one space,
/// trimmed, and cut to [maxDeviceNameLength] UTF-16 code units. Null when nothing is left.
String? deviceName(String? raw) {
  if (raw == null) return null;

  final cleaned = raw
      .replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) return null;

  // The API counts UTF-16 code units, as Dart does; a cut never splits a surrogate pair
  if (cleaned.length <= maxDeviceNameLength) return cleaned;

  final cut = StringBuffer();
  for (final rune in cleaned.runes) {
    final char = String.fromCharCode(rune);
    if (cut.length + char.length > maxDeviceNameLength) break;
    cut.write(char);
  }
  return cut.toString().trimRight();
}
