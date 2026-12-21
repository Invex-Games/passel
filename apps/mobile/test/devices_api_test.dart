import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/devices.dart';
import 'package:passel/api/passel_api.dart';
import 'package:passel/auth/credentials.dart';

import 'support/fake_auth.dart';

void main() {
  final base = Uri.parse('http://10.0.2.2:5080');

  HttpPasselApi apiAnswering(
    http.Response Function(http.Request request) answer,
  ) => HttpPasselApi(
    client: MockClient((request) async => answer(request)),
    baseUri: base,
    credentials: const DevCredentials('dev'),
  );

  http.Response json(String body, [int status = 200]) => http.Response(
    body,
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  group('devices', () {
    test('reads the shared device list, this device marked', () {
      final devices = Device.listFromJson(
        jsonDecode(fixture('devices/list.json')),
      );

      expect(devices.map((d) => d.name), ['Chrome on Windows', 'Pixel 8']);
      expect(devices.map((d) => d.current), [false, true]);
      expect(devices.last.kind, 'android');
      expect(devices.last.push, isTrue);
      expect(
        devices.last.lastSeenAt,
        DateTime.utc(2026, 12, 21, 10, 15, 30, 123),
      );
    });

    test('keeps a device that has not described itself, and a later kind', () {
      final device = Device.tryParse({
        'id': 'a',
        'name': null,
        'kind': null,
        'signedInAt': '2026-12-21T09:00:00.000Z',
        'lastSeenAt': '2026-12-21T09:00:00.000Z',
        'current': false,
        'push': false,
        'later': 1,
      });
      expect(device?.name, isNull);
      expect(device?.kind, isNull);

      expect(
        Device.tryParse({
          ...jsonDecode(fixture('devices/device.json')) as Map<String, Object?>,
          'kind': 'watch',
        })?.kind,
        'watch',
      );
    });

    test('refuses a list that breaks the contract', () {
      expect(
        () => Device.listFromJson({
          'devices': [
            {'id': 'a'},
          ],
        }),
        throwsFormatException,
      );
      expect(() => Device.listFromJson([]), throwsFormatException);
    });
  });

  group('device names', () {
    test('are trimmed, with control characters and runs of space as one', () {
      expect(deviceName('  Pixel\t\n 8 '), 'Pixel 8');
      expect(deviceName('A\u0000B\u0085C'), 'A B C');
      expect(deviceName(' \u0007 '), isNull);
      expect(deviceName(null), isNull);
    });

    test('are cut to 64 UTF-16 units without splitting a character', () {
      expect(deviceName('x' * 70), 'x' * 64);
      // 63 units, then an emoji of two: it doesn't fit, and isn't cut in half
      final cut = deviceName('${'x' * 63}😀 phone')!;
      expect(cut, 'x' * 63);
      expect(deviceName('${'x' * 62}😀'), '${'x' * 62}😀');
    });
  });

  group('the device endpoints over HTTP', () {
    test('GET /api/devices reads the list', () async {
      late http.Request seen;
      final api = apiAnswering((request) {
        seen = request;
        return json(fixture('devices/list.json'));
      });

      final devices = await api.listDevices();

      expect(seen.method, 'GET');
      expect(seen.url, base.resolve('/api/devices'));
      expect(seen.headers['Authorization'], 'Dev dev');
      expect(devices, hasLength(2));
    });

    test(
      'PUT /api/devices/current sends the fixture body and reads the device',
      () async {
        late http.Request seen;
        final api = apiAnswering((request) {
          seen = request;
          return json(fixture('devices/device.json'));
        });

        final device = await api.describeDevice(
          name: 'Pixel 8',
          kind: 'android',
        );

        expect(seen.method, 'PUT');
        expect(seen.url, base.resolve('/api/devices/current'));
        expect(
          jsonDecode(seen.body),
          jsonDecode(fixture('devices/describe.json')),
        );
        expect(device.id, 'Hq3vN8mXr2Tk7Lp4WcZ9sBd');
        expect(device.current, isTrue);
      },
    );

    test('a 403 from PUT /api/devices/current means no device', () async {
      final api = apiAnswering((_) => json('{"status":403}', 403));

      await expectLater(
        api.describeDevice(name: 'Pixel 8', kind: 'android'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 403)),
      );
    });

    test(
      'PUT /api/devices/current/push sends the token, and takes the 204',
      () async {
        late http.Request seen;
        final api = apiAnswering((request) {
          seen = request;
          return http.Response('', 204);
        });

        final token =
            (jsonDecode(fixture('devices/push-token.json')) as Map)['token']
                as String;
        await api.setPushToken(token);

        expect(seen.method, 'PUT');
        expect(seen.url, base.resolve('/api/devices/current/push'));
        expect(
          jsonDecode(seen.body),
          jsonDecode(fixture('devices/push-token.json')),
        );
      },
    );

    test('DELETE /api/devices/current/push clears it', () async {
      late http.Request seen;
      final api = apiAnswering((request) {
        seen = request;
        return http.Response('', 204);
      });

      await api.clearPushToken();

      expect(seen.method, 'DELETE');
      expect(seen.url, base.resolve('/api/devices/current/push'));
    });

    test(
      'DELETE /api/devices/{id} signs a device out, and a 404 is done too',
      () async {
        final seen = <http.Request>[];
        var status = 204;
        final api = apiAnswering((request) {
          seen.add(request);
          return http.Response('', status);
        });

        await api.signOutDevice('Mz8kQ2wTn5Rb7Yc3VdL9pXf');
        expect(seen.single.method, 'DELETE');
        expect(
          seen.single.url,
          base.resolve('/api/devices/Mz8kQ2wTn5Rb7Yc3VdL9pXf'),
        );

        status = 404;
        await api.signOutDevice('Mz8kQ2wTn5Rb7Yc3VdL9pXf');

        status = 503;
        await expectLater(
          api.signOutDevice('Mz8kQ2wTn5Rb7Yc3VdL9pXf'),
          throwsA(isA<ApiException>().having((e) => e.status, 'status', 503)),
        );
      },
    );
  });
}
