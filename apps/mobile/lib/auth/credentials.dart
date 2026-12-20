/// What the API client puts in the `Authorization` header (docs/api/README.md, "Authentication").
abstract interface class Credentials {
  /// The header for the next request. Throws an `ApiException`: a 401 when the app is signed out,
  /// or a network failure when it couldn't refresh its access token.
  Future<String> authorization();

  /// A new header after the API refused [rejected] with a 401, to retry the request with once; null
  /// when there is none, and the app is signed out. Throws as [authorization] does.
  Future<String?> renew(String rejected);
}

/// The development scheme, `Authorization: Dev <user>`, which only an API in Development takes. There
/// is nothing to renew: a 401 is final.
final class DevCredentials implements Credentials {
  const DevCredentials(this.user);

  final String user;

  @override
  Future<String> authorization() async => 'Dev $user';

  @override
  Future<String?> renew(String rejected) async => null;
}
