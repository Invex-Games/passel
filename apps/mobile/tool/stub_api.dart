// A small stand-in for the Passel API, for running the app before the real API is up. It follows
// docs/api: the development scheme, items with keyset paging, and the event stream starting with
// `resync`. Items and files live in memory only.
//
//   dart run tool/stub_api.dart [--port 5080] [--seed 0] [--devices 0]
//       [--storage 1024] [--refuse-uploads <refusal>] [--upload-rate <KB/s>]
//       [--download-rate <KB/s>] [--lose-sends 0]
//
// As under the real API, `Dev <user>` has no device of its own: PUT /api/devices/current and the
// push token endpoints answer 403. `Dev <user> <device>`, which the app's debug build sends, signs
// in as that device, created on its first request (tool/dev_authorization.dart), so the app's push
// registration runs: the stub takes the token, logs only its length, and on each send logs the
// devices it would push to, sending nothing to FCM. --devices lists that many made-up devices of
// other clients in GET /api/devices, so the device list can be seen and its sign-out tried.
//
// Files follow docs/api: an upload, then a send that names it, and the download. --storage is each
// user's room for files in MB, lowered to meet a full one. --refuse-uploads answers every upload,
// before reading it, with storage-full, server-storage-full, file-too-large or too-many-requests.
// --upload-rate and --download-rate slow an upload and a download down, so progress and cancelling
// can be seen. --lose-sends stores that many sends of a file and then cuts the connection instead
// of answering, as when the response is lost. A file's name is never logged.
//
// The emulator reaches it at http://10.0.2.2:<port>. Send from another "device" with curl:
//
//   curl -H "Authorization: Dev dev" -H "Content-Type: application/json" \
//        -d '{"kind":"note","text":"Hello"}' http://localhost:5080/api/items
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'dev_authorization.dart';
import 'stub_files.dart';

final _random = Random.secure();
const _alphabet =
    '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

final class _Item {
  _Item(this.sequence, this.json, this.bytes);

  final int sequence;
  final Map<String, Object?> json;
  final Uint8List? bytes; // a file's, gone with the item

  String get id => json['id']! as String;
}

/// An upload that waits to be sent.
final class _Upload {
  _Upload(this.bytes, this.mediaType);

  final Uint8List bytes;
  final String mediaType;
  final received = DateTime.now();
}

final class _User {
  final items = <_Item>[]; // oldest first
  final streams = <HttpResponse>{};
  final devices =
      <Map<String, Object?>>[]; // most recently seen first, without `current`
  final devDevices =
      <String, Map<String, Object?>>{}; // by the name in Dev <user> <device>
  final uploads = <String, _Upload>{}; // by id
  var arriving = 0; // bytes held for uploads that are still coming in

  /// The uploads that wait, without those not sent within an hour.
  Map<String, _Upload> waitingUploads() {
    final oldest = DateTime.now().subtract(const Duration(hours: 1));
    return uploads..removeWhere((_, u) => u.received.isBefore(oldest));
  }

  /// What counts against the user's room for files.
  int usedBytes() =>
      items.fold<int>(0, (sum, i) => sum + (i.bytes?.length ?? 0)) +
      waitingUploads().values.fold<int>(0, (sum, u) => sum + u.bytes.length) +
      arriving;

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

var _storage = 1024 * 1024 * 1024;
String? _refuseUploads;
int? _uploadRate; // KB/s
int? _downloadRate; // KB/s
var _loseSends = 0;

final _filePath = RegExp(r'^/api/items/([^/]+)/file$');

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

  _storage = int.parse(_option(args, '--storage') ?? '1024') * 1024 * 1024;
  _uploadRate = int.tryParse(_option(args, '--upload-rate') ?? '');
  _downloadRate = int.tryParse(_option(args, '--download-rate') ?? '');
  _loseSends = int.parse(_option(args, '--lose-sends') ?? '0');
  _refuseUploads = _option(args, '--refuse-uploads');
  if (_refuseUploads != null && !uploadRefusals.containsKey(_refuseUploads)) {
    stderr.writeln(
      '--refuse-uploads takes one of ${uploadRefusals.keys.join(', ')}',
    );
    exit(64);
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

Map<String, Object?> _store(
  _User user,
  Map<String, Object?> body, [
  _Upload? upload,
]) {
  final json = <String, Object?>{
    'kind': body['kind'],
    'id': _newId(),
    'createdAt': _timestamp(DateTime.now()),
    if (body['kind'] == 'note') 'text': body['text'],
    if (body['kind'] == 'link') ...{'url': body['url'], 'title': body['title']},
    if (upload != null) ...{
      'name': body['name'],
      'size': upload.bytes.length,
      'mediaType': upload.mediaType,
    },
  };
  user.items.add(_Item(++_sequence, json, upload?.bytes));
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

      case ('POST', '/api/uploads'):
        return await _upload(request, user);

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

      // Before the case below, which takes the rest of the path as an id
      case ('GET', final p) when _filePath.hasMatch(p):
        final id = _filePath.firstMatch(p)![1];
        final item = user.items.where((i) => i.id == id).firstOrNull;

        if (item?.bytes == null) {
          return await _problem(response, 404, 'Not Found');
        }

        return await _download(response, item!);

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

  _Upload? upload;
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
    case 'file':
      final name = body['name'];
      final uploadId = body['uploadId'];
      final waiting = user.waitingUploads();
      final errors = <String, List<String>>{
        if (name is! String || !isFileName(name))
          'name': ['The name must be a file name of 1 to 255 characters.'],
        if (uploadId is! String || !waiting.containsKey(uploadId))
          'uploadId': ['No upload with this id is waiting to be sent.'],
      };
      if (errors.isNotEmpty) {
        // Refused for its name, the upload stays, to be sent again
        stdout.writeln('Send refused: invalid ${errors.keys.join(' and ')}');
        return _problem(
          request.response,
          400,
          'One or more validation errors occurred.',
          errors,
        );
      }
      // Nothing is awaited since the check, so an upload is taken once
      upload = waiting.remove(uploadId);
    default:
      return _problem(request.response, 400, 'Unknown kind');
  }

  final item = _store(user, body, upload);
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

  if (upload != null && _loseSends > 0) {
    _loseSends--;
    stdout.writeln('Stored the file, and cut the connection with no response');
    final socket = await request.response.detachSocket(writeHeaders: false);
    socket.destroy();
    return;
  }

  return _json(request.response, 201, item);
}

Future<void> _upload(HttpRequest request, _User user) async {
  final clock = Stopwatch()..start();
  // Read by hand, so that a refusal can go out part-way and the rest still be
  // taken off the connection
  final body = StreamIterator(request);
  final declared = request.contentLength; // -1 for a chunked body

  final early =
      _refuseUploads ??
      (declared > maxFileSize
          ? 'file-too-large'
          : declared >= 0 && user.usedBytes() + declared > _storage
          ? 'storage-full'
          : null);
  if (early != null) return _refuseUpload(request.response, body, early);

  // A declared size is held from the start, a chunked one as it arrives
  var held = max(declared, 0);
  user.arriving += held;
  final bytes = BytesBuilder(copy: false);
  String? refusal;
  try {
    while (await body.moveNext()) {
      bytes.add(body.current);
      if (bytes.length > held) {
        user.arriving += bytes.length - held;
        held = bytes.length;
      }
      refusal = bytes.length > maxFileSize
          ? 'file-too-large'
          : user.usedBytes() > _storage
          ? 'storage-full'
          : null;
      if (refusal != null) break;
      // Nothing more is read while this waits, which holds the client back
      await _pace(clock, bytes.length, _uploadRate);
    }
  } on IOException {
    stdout.writeln(
      'Upload broke off after ${bytes.length} bytes, '
      '${clock.elapsedMilliseconds} ms',
    );
    return;
  } finally {
    user.arriving -= held;
  }

  if (refusal != null) {
    bytes.clear();
    return _refuseUpload(request.response, body, refusal);
  }

  final data = bytes.takeBytes();
  final upload = _Upload(data, sniffMediaType(data));
  final id = _newId();
  user.uploads[id] = upload;
  stdout.writeln(
    'Uploaded ${data.length} bytes in ${clock.elapsedMilliseconds} ms',
  );
  return _json(request.response, 201, {
    'id': id,
    'size': data.length,
    'mediaType': upload.mediaType,
  });
}

/// Answers before the body has arrived, then throws the rest of it away for a
/// while: closing at once resets the connection, and a client that is still
/// writing can lose the answer with it.
Future<void> _refuseUpload(
  HttpResponse response,
  StreamIterator<Uint8List> body,
  String reason,
) async {
  stdout.writeln('Upload refused: $reason');

  // dart:io reads a body that nobody listens to before it sends the headers, so
  // start listening first
  Future<void> discard() async {
    while (await body.moveNext()) {}
  }

  final rest = discard().catchError((_) {});

  final refusal = uploadRefusals[reason]!;
  final problem = utf8.encode(
    _problemJson(
      refusal.status,
      refusal.title,
      type: refusal.type,
      detail: refusal.detail,
    ),
  );
  // Unbuffered, or flush leaves the body behind until the close
  response
    ..statusCode = refusal.status
    ..bufferOutput = false
    ..persistentConnection = false
    ..contentLength = problem.length
    ..headers.contentType = ContentType('application', 'problem+json');
  if (refusal.status == 429) response.headers.set('Retry-After', '20');
  response.add(problem);
  await response.flush();

  await rest.timeout(const Duration(seconds: 5), onTimeout: () {});
  await response.close();
  await body.cancel();
}

/// Ranges aren't served: the app doesn't ask for them.
Future<void> _download(HttpResponse response, _Item item) async {
  final bytes = item.bytes!; // held here, so a delete doesn't cut this short
  response
    ..persistentConnection = false
    ..contentLength = bytes.length
    ..headers.set('Content-Type', item.json['mediaType']! as String)
    ..headers.set('Content-Disposition', 'attachment')
    ..headers.set('X-Content-Type-Options', 'nosniff')
    ..headers.set('Cache-Control', 'no-store')
    ..headers.set('ETag', '"${item.id}"');

  // Written to the socket itself: HttpResponse says nothing when the client goes
  // away part-way
  final socket = await response.detachSocket();
  var gone = false;
  socket.listen((_) {}, onDone: () => gone = true, onError: (_) => gone = true);

  final clock = Stopwatch()..start();
  const slice = 16 * 1024;
  var sent = 0;
  try {
    while (sent < bytes.length && !gone) {
      final end = min(sent + slice, bytes.length);
      socket.add(Uint8List.sublistView(bytes, sent, end));
      await socket.flush();
      sent = end;
      await _pace(clock, sent, _downloadRate);
    }
    if (!gone) await socket.close();
  } on SocketException {
    gone = true;
  }
  if (sent < bytes.length) {
    stdout.writeln('Download broke off after $sent bytes');
  }
  socket.destroy();
}

/// Waits until [bytes] would have taken this long at [rate] KB/s.
Future<void> _pace(Stopwatch clock, int bytes, int? rate) async {
  if (rate == null) return;
  final due = Duration(microseconds: bytes * 1000000 ~/ (rate * 1024));
  if (due > clock.elapsed) {
    await Future<void>.delayed(due - clock.elapsed);
  }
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
    ..write(_problemJson(status, title, errors: errors));
  await response.close();
}

String _problemJson(
  int status,
  String title, {
  String? type,
  String? detail,
  Map<String, List<String>>? errors,
}) => jsonEncode({
  'type': ?type,
  'title': title,
  'status': status,
  'detail': ?detail,
  'errors': ?errors,
});

Future<Map<String, Object?>> _body(HttpRequest request) async {
  final json = jsonDecode(await utf8.decoder.bind(request).join());
  return json is Map<String, Object?> ? json : const {};
}
