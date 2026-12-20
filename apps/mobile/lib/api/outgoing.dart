/// What the send sheet sends: a link when the text is one URL the API takes, a note otherwise.
library;

/// A send, as the body of `POST /api/items` (docs/api/openapi.yaml, `SendItemRequest`).
sealed class Outgoing {
  const Outgoing();

  /// Decides what [text] is sent as. It is the web app's rule (`packages/core/src/compose.ts`), so
  /// the same text is the same kind on every client, except that this host check is stricter: the web
  /// app still takes ASCII punctuation such as `!` in a host, until it catches up:
  ///
  /// - **A link** when the text, trimmed, is one absolute `http` or `https` URL: it starts with
  ///   `http://` or `https://` (in any case), has no whitespace or control character in it, is at most
  ///   2,048 UTF-16 code units, and parses with a host and, if it has one, a port up to 65,535. A
  ///   host that isn't an IPv6 address in brackets has no ASCII character but letters, digits, `-`,
  ///   `.` and `_`, and no empty label, though it may end in one dot, because .NET's `Uri`
  ///   refuses those where Dart's takes them. The URL is the trimmed
  ///   text, because the API refuses surrounding whitespace.
  /// - **A note** otherwise, with the text exactly as typed: two URLs, a URL with words around it,
  ///   or a URL the API would refuse as a link.
  factory Outgoing.fromText(String text) {
    // JavaScript's trim, as the web app's: Dart's own also takes U+0085, a control character the
    // rule refuses instead
    final trimmed = _trim(text);
    return isSendableUrl(trimmed) ? OutgoingLink(trimmed) : OutgoingNote(text);
  }

  /// The JSON body of the send.
  Map<String, Object?> toJson();
}

/// A note, sent exactly as typed.
final class OutgoingNote extends Outgoing {
  const OutgoingNote(this.text);

  final String text;

  @override
  Map<String, Object?> toJson() => {'kind': 'note', 'text': text};

  @override
  bool operator ==(Object other) => other is OutgoingNote && other.text == text;

  @override
  int get hashCode => Object.hash('note', text);

  @override
  String toString() => 'OutgoingNote($text)';
}

/// A link, with no title: the API stores `null` for one left out.
final class OutgoingLink extends Outgoing {
  const OutgoingLink(this.url);

  final String url;

  @override
  Map<String, Object?> toJson() => {'kind': 'link', 'url': url};

  @override
  bool operator ==(Object other) => other is OutgoingLink && other.url == url;

  @override
  int get hashCode => Object.hash('link', url);

  @override
  String toString() => 'OutgoingLink($url)';
}

/// The API's longest URL (`SendItemValidation.MaxUrlLength`), in UTF-16 code units, which is what
/// Dart's [String.length] counts too.
const maxUrlLength = 2048;

// One character that JavaScript's \s matches, which Dart's matches too
final _space = RegExp(r'^\s$');

/// JavaScript's trim, scanning in from each end, so a long run of spaces inside the text costs
/// nothing; a regular expression for the trailing run would try it again at every position.
String _trim(String text) {
  bool isSpace(int i) => _space.hasMatch(text[i]);

  var start = 0;
  var end = text.length;
  while (start < end && isSpace(start)) {
    start++;
  }
  while (end > start && isSpace(end - 1)) {
    end--;
  }

  return text.substring(start, end);
}

// The ASCII characters .NET's Uri takes in a host name: letters, digits, '-', '.' and '_'. It
// takes any character above ASCII, leaving those to IDN
final _hostNameRefused = RegExp(r'[^A-Za-z0-9._\-\u0080-\uFFFF]');

final _scheme = RegExp(r'^https?://', caseSensitive: false);

// Whitespace as JavaScript's \s sees it, which Dart's matches, and the C0 and C1 control characters,
// which take in U+0000 and U+0085
final _refused = RegExp(r'[\s\u0000-\u001F\u007F-\u009F]');

/// Whether [url], exactly as given, is a URL the API takes as a link.
bool isSendableUrl(String url) {
  if (url.length > maxUrlLength ||
      !_scheme.hasMatch(url) ||
      _refused.hasMatch(url)) {
    return false;
  }

  final uri = Uri.tryParse(url);

  return uri != null &&
      uri.host.isNotEmpty &&
      (!uri.hasPort || uri.port <= 65535) &&
      _isHostDotNetTakes(url);
}

/// Whether the host as written, before Dart decodes or lower-cases it, is one .NET takes: an IPv6
/// address in brackets, or a name with no ASCII character but letters, digits, `-`, `.` and `_`
/// (so no `%`), and no empty label but a last one after a trailing dot.
bool _isHostDotNetTakes(String url) {
  final afterScheme = url.substring(url.indexOf('://') + 3);
  final end = afterScheme.indexOf(RegExp(r'[/?#\\]'));
  final authority = end < 0 ? afterScheme : afterScheme.substring(0, end);
  final hostAndPort = authority.substring(authority.lastIndexOf('@') + 1);

  if (hostAndPort.startsWith('[')) return true;

  final colon = hostAndPort.indexOf(':');
  final host = colon < 0 ? hostAndPort : hostAndPort.substring(0, colon);
  final labels = host.endsWith('.')
      ? host.substring(0, host.length - 1).split('.')
      : host.split('.');

  return !_hostNameRefused.hasMatch(host) &&
      labels.every((label) => label.isNotEmpty);
}
