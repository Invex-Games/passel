import 'package:flutter_test/flutter_test.dart';

import '../tool/dev_authorization.dart';

/// The stub API reads the development header as the API does (docs/api/README.md, "The development
/// scheme").
void main() {
  test('a user alone has no device', () {
    expect(parseDevAuthorization('Dev dev'), (user: 'dev', device: null));
  });

  test('a user and a device, after one space', () {
    expect(parseDevAuthorization('Dev dev android'), (
      user: 'dev',
      device: 'android',
    ));
  });

  test('the scheme is case-insensitive, the names are not', () {
    expect(parseDevAuthorization('dev Alice Pixel-8'), (
      user: 'Alice',
      device: 'Pixel-8',
    ));
  });

  test('names of 64 characters are taken, longer ones refused', () {
    final long = 'a' * 64;
    expect(parseDevAuthorization('Dev $long $long'), (
      user: long,
      device: long,
    ));
    expect(parseDevAuthorization('Dev ${long}a'), isNull);
    expect(parseDevAuthorization('Dev dev ${long}a'), isNull);
  });

  test('anything else is refused', () {
    for (final header in [
      '',
      'Dev',
      'Dev ',
      'Bearer token',
      'Dev dev  android',
      'Dev dev android extra',
      'Dev dev android ',
      'Dev d\u00e9v',
      'Dev dev/android',
      'Devdev',
    ]) {
      expect(parseDevAuthorization(header), isNull, reason: header);
    }
  });
}
