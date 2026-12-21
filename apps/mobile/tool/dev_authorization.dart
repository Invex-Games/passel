/// The development scheme's header, read as the API reads it
/// (src/Passel.Api/Auth/DevAuthenticationHandler.cs): `Dev <user>`, or `Dev <user> <device>` with one
/// space, each name 1 to 64 characters from `A-Z`, `a-z`, `0-9`, `.`, `_` and `-`. The scheme's name
/// is case-insensitive, the names are not. Null for any other header, which gets 401.
({String user, String? device})? parseDevAuthorization(String header) {
  const scheme = 'dev ';
  if (header.length <= scheme.length ||
      header.substring(0, scheme.length).toLowerCase() != scheme) {
    return null;
  }

  final parts = header.substring(scheme.length).split(' ');
  if (parts.length > 2 || !parts.every(_name.hasMatch)) return null;

  return (user: parts[0], device: parts.length == 2 ? parts[1] : null);
}

final _name = RegExp(r'^[A-Za-z0-9._-]{1,64}$');
