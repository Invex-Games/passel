import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:http/http.dart' as http;

// Reports the app's unhandled errors to `POST /api/client-errors` (docs/api/README.md#client-errors),
// as the web app and the extension do (packages/core/src/client-errors.ts). A report holds the
// client, the app's version, the error's type and its stack frames, and nothing of the error's own
// message, which may quote what the user sent, because the API logs a report as it is (0010, 0011).
// The reporter sends without credentials, never retries, and caps itself, so a crash loop can't
// flood the endpoint. It never throws.

/// The contract's limits, in UTF-16 code units.
const maxMessageLength = 500;
const maxStackLength = 2000;

/// The most stack frames a report carries.
const maxFrames = 30;

/// How much of a stack is read: a few times the limit, so that a huge one stays quick.
const _readStackLength = 16000;

/// The version a report carries when the app's own doesn't fit the contract.
const fallbackAppVersion = '0.0.0';

final _appVersionPattern = RegExp(r'^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$');

/// A frame's function name as Dart prints it: `FeedRepository.load`, `new Item.fromJson`,
/// `_Foo.bar.<anonymous closure>`, `Item.==`. Names come from code, but anything else is `?`.
final _functionName = RegExp('^(?:new )?$_nameSegment(?:\\.$_nameSegment)*\$');
const _nameSegment =
    r'(?:[A-Za-z_$][\w$|]*=?|<anonymous closure>|<[a-z_]{1,20}>|==|\[\]=?|unary-|[-+*/%~<>&|^]{1,3})';

/// A type's name as `runtimeType` prints it: `StateError`, `_TypeError`, `List<String>`.
final _typeName = RegExp(r'^[A-Za-z_$][\w$<>, ?]{0,99}$');

/// A location in the app's own code, with its line and column if it has them.
final _appLocation = RegExp(
  r'^package:passel/[\w\-/.]{1,200}\.dart(?::\d{1,7}(?::\d{1,7})?)?$',
);

/// A `:line` or `:line:column` at the end of a location.
final _position = RegExp(r'(?::\d{1,7}){1,2}$');

/// A frame as Dart prints it: `#0      name (location)`.
final _frame = RegExp(r'^#(\d{1,4})\s+(.+) \(([^()]*)\)$');

/// The body of `POST /api/client-errors`: these four properties and no others.
final class ClientErrorReport {
  const ClientErrorReport({
    required this.appVersion,
    required this.message,
    required this.stack,
  });

  /// Always `android`.
  String get client => 'android';
  final String appVersion;
  final String message;
  final String? stack;

  Map<String, Object?> toJson() => {
    'client': client,
    'appVersion': appVersion,
    'message': message,
    'stack': stack,
  };
}

/// The app's version as the contract takes it: 1 to 32 letters, digits and `.` `+` `_` `-`,
/// starting with a letter or digit. A longer one is cut, and one that still doesn't fit is `0.0.0`,
/// so a report is never refused for its version.
String toAppVersion(String? version) {
  final trimmed = (version ?? '').trim();
  final cut = trimmed.length > 32 ? trimmed.substring(0, 32) : trimmed;
  return _appVersionPattern.hasMatch(cut) ? cut : fallbackAppVersion;
}

/// The frames of a Dart stack trace, one per line as `#0      name (location)`, and nothing else.
/// A location keeps its file, line and column only in the app's own code (`package:passel/`); any
/// other is `[url]`, with its position. `<asynchronous suspension>` and any line that isn't a frame
/// are dropped. At most 30 whole frames, and no more than fit the contract's 2,000 characters.
/// Null when no line is a frame.
String? stackFrames(String stack) {
  final frames = <String>[];
  var length = 0;
  final read = stack.length > _readStackLength
      ? stack.substring(0, _readStackLength)
      : stack;
  for (final raw in read.split('\n')) {
    if (frames.length >= maxFrames) break;
    final match = _frame.firstMatch(raw.trim());
    if (match == null) continue;
    final name = match.group(2)!.trim();
    final line =
        '#${match.group(1)!.padRight(7)}'
        '${name.length <= 120 && _functionName.hasMatch(name) ? name : '?'} '
        '(${_scrubLocation(match.group(3)!)})';
    length += line.length + (frames.isEmpty ? 0 : 1);
    if (length > maxStackLength) break;
    frames.add(line);
  }
  return frames.isEmpty ? null : frames.join('\n');
}

String _scrubLocation(String location) {
  if (_appLocation.hasMatch(location)) return location;
  return '[url]${_position.firstMatch(location)?.group(0) ?? ''}';
}

/// What a report says an error is: only its type, such as `StateError` or `FormatException`, for
/// an [Error] or an [Exception], and a fixed phrase for any other value thrown. Never the error's
/// message or `toString()`, which may quote what the user sent.
String describeError(Object? error) {
  try {
    if (error is Error || error is Exception) {
      final type = error.runtimeType.toString();
      return _typeName.hasMatch(type) ? type : 'Error';
    }
    if (error == null) return 'Threw null';
    if (error is String) return 'Threw a string';
    return 'Threw a value that is not an error';
  } catch (_) {
    return 'Error';
  }
}

/// Builds a report from anything thrown and its stack trace: the error's type and the stack's
/// frames, and nothing else.
ClientErrorReport buildReport(
  Object? error,
  StackTrace? stack,
  String appVersion,
) {
  String? frames;
  try {
    if (stack != null) frames = stackFrames(stack.toString());
  } catch (_) {
    // A stack that can't be read: no stack.
  }
  return ClientErrorReport(
    appVersion: toAppVersion(appVersion),
    message: _truncate(describeError(error), maxMessageLength),
    stack: frames == null ? null : _truncate(frames, maxStackLength),
  );
}

String _truncate(String text, int max) {
  if (text.length <= max) return text;
  var end = max;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end--;
  return text.substring(0, end);
}

/// `Retry-After` as a duration: delay seconds or an HTTP date. A minute when it is missing or
/// can't be read.
Duration retryAfter(String? value, DateTime now) {
  const minute = Duration(minutes: 1);
  if (value == null) return minute;
  final trimmed = value.trim();
  if (RegExp(r'^\d{1,9}$').hasMatch(trimmed)) {
    return Duration(seconds: int.parse(trimmed));
  }
  try {
    final wait = HttpDate.parse(trimmed).difference(now);
    return wait.isNegative ? Duration.zero : wait;
  } catch (_) {
    return minute;
  }
}

/// Why a report wasn't sent, or [sent]. For tests; the app ignores it.
enum ReportOutcome { sent, duplicate, capped, paused, refused, failed }

/// Sends error reports, at most a few a minute, each different error once. It drops a report the
/// API refuses, with a 400 or a 429, and one that gets no answer: it never queues or retries. After
/// a 429 it sends nothing until `Retry-After` has passed. Nothing it does throws.
final class ClientErrorReporter {
  ClientErrorReporter({
    required http.Client client,
    required Uri baseUri,
    required String appVersion,
    DateTime Function()? now,
    this.maxPerMinute = 3,
    this.rememberedErrors = 50,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client,
       _appVersion = appVersion,
       _now = now ?? DateTime.now,
       endpoint = baseUri.replace(
         path:
             '${baseUri.path.replaceAll(RegExp(r'/+$'), '')}/api/client-errors',
       );

  /// `POST /api/client-errors` on the API's origin.
  final Uri endpoint;

  /// The most reports sent in any minute. Well under the API's 10 a minute from one address.
  final int maxPerMinute;

  /// How many different errors it remembers so as not to send them again.
  final int rememberedErrors;

  /// How long a report may take before it is aborted and dropped.
  final Duration timeout;

  final http.Client _client;
  final String _appVersion;
  final DateTime Function() _now;
  // Insertion-ordered, so the oldest is forgotten first.
  final _seen = <String>{};
  final _sentAt = <DateTime>[];
  DateTime? _pausedUntil;

  /// Reports an error, unless it was reported already, the cap is reached or the API asked for a
  /// pause.
  Future<ReportOutcome> report(Object? error, StackTrace? stack) async {
    try {
      return await _send(buildReport(error, stack, _appVersion));
    } catch (_) {
      return ReportOutcome.failed;
    }
  }

  Future<ReportOutcome> _send(ClientErrorReport report) async {
    final key = '${report.message}\n${report.stack ?? ''}';
    if (_seen.contains(key)) return ReportOutcome.duplicate;

    final now = _now();
    final pausedUntil = _pausedUntil;
    if (pausedUntil != null && now.isBefore(pausedUntil)) {
      return ReportOutcome.paused;
    }
    _sentAt.removeWhere(
      (sent) => now.difference(sent) >= const Duration(minutes: 1),
    );
    if (_sentAt.length >= maxPerMinute) return ReportOutcome.capped;

    _seen.add(key);
    if (_seen.length > rememberedErrors) _seen.remove(_seen.first);
    _sentAt.add(now);

    final abort = Completer<void>();
    final deadline = Timer(timeout, () {
      if (!abort.isCompleted) abort.complete();
    });
    final request =
        http.AbortableRequest('POST', endpoint, abortTrigger: abort.future)
          // No Authorization: a report doesn't say who sent it.
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode(report.toJson());

    final http.StreamedResponse response;
    try {
      response = await _client.send(request);
    } catch (_) {
      deadline.cancel();
      return ReportOutcome.failed;
    }

    // The answer is in the status and headers, so a body that fails or stalls changes nothing.
    final status = response.statusCode;
    if (status == 429) _pause(response.headers['retry-after']);
    try {
      await response.stream.drain<void>();
    } catch (_) {
      // Nothing to read in it.
    } finally {
      deadline.cancel();
    }

    return status >= 200 && status < 300
        ? ReportOutcome.sent
        : ReportOutcome.refused;
  }

  /// Pauses for `Retry-After`. Reports in flight together may get different delays: the later end
  /// is kept.
  void _pause(String? retryAfterHeader) {
    final at = _now();
    final until = at.add(retryAfter(retryAfterHeader, at));
    final current = _pausedUntil;
    if (current == null || until.isAfter(current)) _pausedUntil = until;
  }
}
