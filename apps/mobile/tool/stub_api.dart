// A small stand-in for the Passel API, for running the app before the real API is up. It follows
// docs/api: the development scheme, items with keyset paging, and the event stream starting with
// `resync`. Items live in memory only.
//
//   dart run tool/stub_api.dart [--port 5080] [--seed 0] [--devices 0]
//
// As under the real API, `Dev <user>` has no device of its own: PUT /api/devices/current and the
// push token endpoints answer 403. `Dev <user> <device>`, which the app's debug build sends, signs
// in as that device, created on its first request (tool/dev_authorization.dart), so the app's push
// registration runs: the stub takes the token, logs only its length, and on each send logs the
// devices it would push to, sending nothing to FCM. --devices lists that many made-up devices of
// other clients in GET /api/devices, so the device list can be seen and its sign-out tried.
//
// The emulator reaches it at http://10.0.2.2:<port>. Send from another "device" with curl:
//
//   curl -H "Authorization: Dev dev" -H "Content-Type: application/json" \
//        -d '{"kind":"note","text":"Hello"}' http://localhost:5080/api/items
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'dev_authorization.dart';

final _random = Random.secure();
const _alphabet =
    '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

final class _Item {
  _Item(this.sequence, this.json);

  final int sequence;
  final Map<String, Object?> json;

  String get id => json['id']! as String;
}

final class _User {
  final items = <_Item>[]; // oldest first
  final streams = <HttpResponse>{};
  final devices =
      <Map<String, Object?>>[]; // most recently seen first, without `current`
  final devDevices =
      <String, Map<String, Object?>>{}; // by the name in Dev <user> <device>

  /// The device [name] signs in as, created on its first request, as the API does.
  Map<String, Object?> devDevice(String name) {
    final now = _timestamp(DateTime.now());
    final device = devDevices.putIfAbsent(name, () {
      final device = <String, Object?>{
        'id': _newId(),
        'name': null,
        'kind': null,
        'signedInAt': now,
        'lastSeenAt': now,
        'push': false,
      };
      devices.insert(0, device);
      return device;
    });
    device['lastSeenAt'] = now;
    return device;
  }
}

final _users = <String, _User>{};
var _sequence = 0;

Future<void> main(List<String> args) async {
  final port = int.parse(_option(args, '--port') ?? '5080');
  final seed = int.parse(_option(args, '--seed') ?? '0');

  for (var i = 1; i <= seed; i++) {
    _store(_user('dev'), {'kind': 'note', 'text': 'Seeded note $i'});
  }

  final devices = int.parse(_option(args, '--devices') ?? '0');
  const kinds = [
    ('web', 'Chrome on Windows'),
    ('extension', 'Chrome extension'),
    ('android', 'Pixel 7a'),
  ];
  for (var i = 0; i < devices; i++) {
    final (kind, name) = kinds[i % kinds.length];
    final seen = DateTime.now().toUtc().subtract(
      Duration(hours: i * 7, minutes: 3),
    );
    _user('dev').devices.add({
      'id': _newId(),
      'name': i < kinds.length ? name : '$name ${i + 1}',
      'kind': kind,
      'signedInAt': _timestamp(seen.subtract(const Duration(days: 3))),
      'lastSeenAt': _timestamp(seen),
      'push': kind == 'android',
    });
  }

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  stdout.writeln('Stub API on http://localhost:${server.port}');

  Timer.periodic(const Duration(seconds: 20), (_) {
    for (final user in _users.values) {
      _broadcast(user, 'ping', <String, Object?>{});
    }
  });

  await for (final request in server) {
    unawaited(_handle(request));
  }
}

String? _option(List<String> args, String name) {
  final index = args.indexOf(name);
  return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
}

_User _user(String name) => _users.putIfAbsent(name, _User.new);

String _newId() => List.generate(
  22,
  (_) => _alphabet[_random.nextInt(_alphabet.length)],
).join();

String _timestamp(DateTime time) => time
    .toUtc()
    .toIso8601String()
    .replaceFirstMapped(RegExp(r'\.(\d{3})\d*Z$'), (m) => '.${m[1]}Z');

Map<String, Object?> _store(_User user, Map<String, Object?> body) {
  final json = <String, Object?>{
    'kind': body['kind'],
    'id': _newId(),
    'createdAt': _timestamp(DateTime.now()),
    if (body['kind'] == 'note') 'text': body['text'],
    if (body['kind'] == 'link') ...{'url': body['url'], 'title': body['title']},
  };
  user.items.add(_Item(++_sequence, json));
  return json;
}

Future<void> _handle(HttpRequest request) async {
  final response = request.response;
  final path = request.uri.path;
  stdout.writeln('${request.method} ${request.uri}');

  try {
    final auth = parseDevAuthorization(
      request.headers.value('authorization') ?? '',
    );

    if (auth == null) {
      response.statusCode = 401;
      return await response.close();
    }

    final name = auth.user;
    final user = _user(name);
    final device = switch (auth.device) {
      final device? => user.devDevice(device),
      null => null,
    };

    switch ((request.method, path)) {
      case ('GET', '/api/me'):
        return await _json(response, 200, {'id': name, 'name': name});

      case ('GET', '/api/items'):
        return await _list(request, user);

      case ('POST', '/api/items'):
        return await _send(request, user, device);

      case ('GET', '/api/events'):
        return await _events(request, user);

      case ('GET', '/api/devices'):
        return await _json(response, 200, {
          'devices': [
            for (final d in user.devices)
              {...d, 'current': identical(d, device)},
          ],
        });

      case ('PUT', '/api/devices/current') when device != null:
        final body = await _body(request);
        device['name'] = body['name'];
        device['kind'] = body['kind'];
        return await _json(response, 200, {...device, 'current': true});

      case ('PUT', '/api/devices/current/push') when device != null:
        final token = (await _body(request))['token'];
        stdout.writeln(
          'Push token set (${token is String ? token.length : 0} characters)',
        );
        device['push'] = token is String && token.isNotEmpty;
        response.statusCode = 204;
        return await response.close();

      case ('DELETE', '/api/devices/current/push') when device != null:
        device['push'] = false;
        response.statusCode = 204;
        return await response.close();

      // The development scheme has no device of its own
      case (_, '/api/devices/current' || '/api/devices/current/push'):
        return await _problem(response, 403, 'Forbidden');

      case ('DELETE', final p) when p.startsWith('/api/devices/'):
        final id = p.substring('/api/devices/'.length);
        final before = user.devices.length;
        user.devices.removeWhere((d) => d['id'] == id);
        // A development device signed out comes back, new, on its next request
        user.devDevices.removeWhere((_, d) => d['id'] == id);
        if (user.devices.length == before) {
          return await _problem(response, 404, 'Not Found');
        }
        response.statusCode = 204;
        return await response.close();

      case (final method, final p) when p.startsWith('/api/items/'):
        final id = p.substring('/api/items/'.length);
        final item = user.items.where((i) => i.id == id).firstOrNull;

        if (item == null) {
          return await _problem(response, 404, 'Not Found');
        }

        if (method == 'GET') return await _json(response, 200, item.json);

        if (method == 'DELETE') {
          user.items.remove(item);
          _broadcast(user, 'item-deleted', {'id': id});
          response.statusCode = 204;
          return await response.close();
        }

        return await _problem(response, 405, 'Method Not Allowed');

      default:
        return await _problem(response, 404, 'Not Found');
    }
  } on Object catch (e) {
    stderr.writeln(e);
    try {
      await _problem(response, 500, 'The stub failed');
    } on Object {
      // The response had already started
    }
  }
}

Future<void> _list(HttpRequest request, _User user) async {
  final query = request.uri.queryParameters;
  final limit = int.tryParse(query['limit'] ?? '50');

  if (limit == null || limit < 1 || limit > 100) {
    return _problem(request.response, 400, 'Invalid limit', {
      'limit': ['The limit must be from 1 to 100.'],
    });
  }

  // The cursor is the sequence of the last item on the previous page, as a keyset position
  var before = 1 << 62;
  if (query['cursor'] case final cursor?) {
    final parsed = int.tryParse(cursor);
    if (parsed == null) {
      return _problem(request.response, 400, 'Invalid cursor', {
        'cursor': ['The cursor is not valid.'],
      });
    }
    before = parsed;
  }

  final newer = user.items.reversed.where((i) => i.sequence < before).toList();
  final page = newer.take(limit).toList();
  final more = newer.length > limit;

  return _json(request.response, 200, {
    'items': [for (final i in page) i.json],
    'nextCursor': more ? '${page.last.sequence}' : null,
  });
}

Future<void> _send(
  HttpRequest request,
  _User user,
  Map<String, Object?>? sender,
) async {
  final Object? body;
  try {
    body = jsonDecode(await utf8.decodeStream(request));
  } on FormatException {
    return _problem(request.response, 400, 'The body is not valid JSON');
  }

  if (body is! Map<String, Object?>) {
    return _problem(request.response, 400, 'The body must be an object');
  }

  switch (body['kind']) {
    case 'note':
      final text = body['text'];
      if (text is! String || text.trim().isEmpty || text.length > 65536) {
        return _problem(
          request.response,
          400,
          'One or more validation errors occurred.',
          {
            'text': [
              'The text must be 1 to 65,536 characters, not only spaces.',
            ],
          },
        );
      }
    case 'link':
      final url = Uri.tryParse('${body['url']}');
      if (url == null || !(url.isScheme('http') || url.isScheme('https'))) {
        return _problem(
          request.response,
          400,
          'One or more validation errors occurred.',
          {
            'url': ['The URL must be an absolute http or https URL.'],
          },
        );
      }
    default:
      return _problem(request.response, 400, 'Unknown kind');
  }

  final item = _store(user, body);
  request.response.headers.set('Location', '/api/items/${item['id']}');
  _broadcast(user, 'item-created', item);

  // What the API would push: every other device of the user with a token
  final targets = user.devices.where(
    (d) => d['push'] == true && !identical(d, sender),
  );
  if (targets.isNotEmpty) {
    stdout.writeln(
      'Would push item-created to ${targets.length} device(s): '
      '${targets.map((d) => d['id']).join(', ')}',
    );
  }

  return _json(request.response, 201, item);
}

Future<void> _events(HttpRequest request, _User user) async {
  final response = request.response
    ..bufferOutput = false
    ..headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    )
    ..headers.set('Cache-Control', 'no-store');

  response.write('retry: 3000\nevent: resync\ndata: {}\n\n');
  await response.flush();
  user.streams.add(response);

  // Ends when the client goes away
  await response.done.catchError((_) {});
  user.streams.remove(response);
}

void _broadcast(_User user, String event, Object data) {
  for (final stream in user.streams.toList()) {
    try {
      stream.write('event: $event\ndata: ${jsonEncode(data)}\n\n');
      unawaited(stream.flush().catchError((_) => user.streams.remove(stream)));
    } on Object {
      user.streams.remove(stream);
    }
  }
}

Future<void> _json(HttpResponse response, int status, Object body) async {
  response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
  await response.close();
}

Future<void> _problem(
  HttpResponse response,
  int status,
  String title, [
  Map<String, List<String>>? errors,
]) async {
  response
    ..statusCode = status
    ..headers.contentType = ContentType('application', 'problem+json')
    ..write(jsonEncode({'title': title, 'status': status, 'errors': ?errors}));
  await response.close();
}

Future<Map<String, Object?>> _body(HttpRequest request) async {
  final json = jsonDecode(await utf8.decoder.bind(request).join());
  return json is Map<String, Object?> ? json : const {};
}
