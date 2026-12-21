import 'dart:io' show HttpDate;

/// `Retry-After` as a duration: delay seconds or an HTTP date. A minute when it is missing or
/// can't be read, since every limit the API has is counted per minute.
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

/// The shortest and longest wait the app takes from a 429's `Retry-After`. The API sends at least a
/// second and at most a minute; a header that says less would make a tight loop, and one that says
/// more than [maxRetryAfter] is taken as a mistake.
const minRetryAfter = Duration(seconds: 1);
const maxRetryAfter = Duration(minutes: 10);

/// [retryAfter] held between [minRetryAfter] and [maxRetryAfter], for a 429 the app waits on.
Duration rateLimitWait(String? value, DateTime now) {
  final wait = retryAfter(value, now);
  if (wait < minRetryAfter) return minRetryAfter;
  if (wait > maxRetryAfter) return maxRetryAfter;
  return wait;
}

/// [wait] as the app says it: "1 second", "45 seconds", or whole minutes, rounded up, from two
/// minutes on.
String describeWait(Duration wait) {
  final seconds = (wait.inMilliseconds / 1000).ceil();
  if (seconds <= 1) return '1 second';
  if (seconds < 120) return '$seconds seconds';
  return '${(seconds / 60).ceil()} minutes';
}
