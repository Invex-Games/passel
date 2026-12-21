/// What the API client puts in the `Authorization` header (docs/api/README.md, "Authentication").
abstract interface class Credentials {
  /// The header for the next request. Throws an `ApiException`: a 401 when the app is signed out,
  /// or a network failure when it couldn't refresh its access token.
  Future<String> authorization();

  /// A new header after the API refused [rejected] with a 401, to retry the request with once; null
  /// when there is none: the app is signed out, or [rejected] was from a session signed out since,
  /// whose request mustn't be retried as the next one's. Throws as [authorization] does.
  Future<String?> renew(String rejected);
}

/// The development scheme's header: `Dev <user>`, or `Dev <user> <device>` to sign in as that device.
String devAuthorization(String user, [String device = '']) =>
    device.isEmpty ? 'Dev $user' : 'Dev $user $device';

/// The development scheme, `Authorization: Dev <user>` or `Dev <user> <device>`, which only an API in
/// Development takes. There is nothing to renew: a 401 is final.
final class DevCredentials implements Credentials {
  const DevCredentials(this.user, [this.device = '']);

  final String user;

  /// The device to sign in as, or empty for none.
  final String device;

  @override
  Future<String> authorization() async => devAuthorization(user, device);

  @override
  Future<String?> renew(String rejected) async => null;
}
