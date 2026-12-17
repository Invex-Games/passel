import 'dart:async';
import 'dart:convert';

/// What the server-sent events parser reads from a stream.
sealed class SseMessage {
  const SseMessage();
}

/// One dispatched event.
final class SseEvent extends SseMessage {
  const SseEvent(this.event, this.data, {this.lastEventId = ''});

  /// The event's name: `message` when the server named none.
  final String event;

  /// The event's data, its `data:` lines joined with LF.
  final String data;

  /// The last event id the stream has set, which the client sends back as `Last-Event-ID` when it
  /// reconnects. Empty when the stream has set none.
  final String lastEventId;

  @override
  bool operator ==(Object other) =>
      other is SseEvent &&
      other.event == event &&
      other.data == data &&
      other.lastEventId == lastEventId;

  @override
  int get hashCode => Object.hash(event, data, lastEventId);

  @override
  String toString() => 'SseEvent($event, $data, id: $lastEventId)';
}

/// The reconnection delay the server asked for, with a `retry:` field.
final class SseRetry extends SseMessage {
  const SseRetry(this.delay);

  final Duration delay;

  @override
  bool operator ==(Object other) => other is SseRetry && other.delay == delay;

  @override
  int get hashCode => delay.hashCode;

  @override
  String toString() => 'SseRetry($delay)';
}

/// An `id:` in a block that dispatched no event: the last event id still changes.
final class SseLastEventId extends SseMessage {
  const SseLastEventId(this.id);

  final String id;

  @override
  bool operator ==(Object other) => other is SseLastEventId && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Parses a `text/event-stream` body, following the HTML specification's rules: UTF-8 decoded
/// across chunk boundaries, lines ending in LF, CR or CRLF (also when a CRLF is split between two
/// chunks), comments ignored, and `data:` lines joined with LF. An event that isn't ended by a blank
/// line before the stream closes is discarded.
///
/// [lastEventId] is the id a reconnection starts from: an event without an `id:` field carries it,
/// as the specification's last event ID buffer persists across reconnections. An empty `id:` clears it.
final class SseParser extends StreamTransformerBase<List<int>, SseMessage> {
  const SseParser({this.lastEventId = ''});

  /// The last event ID before this stream.
  final String lastEventId;

  @override
  Stream<SseMessage> bind(Stream<List<int>> stream) {
    return Stream<SseMessage>.eventTransformed(
      stream.transform(utf8.decoder),
      (EventSink<SseMessage> sink) => _SseSink(sink, lastEventId),
    );
  }
}

final class _SseSink implements EventSink<String> {
  _SseSink(this._out, this._lastEventId);

  final EventSink<SseMessage> _out;

  final StringBuffer _line = StringBuffer();
  final StringBuffer _data = StringBuffer();
  bool _hasData = false;
  String _eventType = '';
  String _lastEventId;
  bool _idSetInBlock = false;

  bool _first = true;
  bool _afterCr = false;

  @override
  void add(String chunk) {
    var start = 0;

    if (_first && chunk.isNotEmpty) {
      _first = false;
      if (chunk.codeUnitAt(0) == 0xFEFF) start = 1;
    }

    for (var i = start; i < chunk.length; i++) {
      final c = chunk.codeUnitAt(i);

      if (_afterCr) {
        _afterCr = false;
        // The LF of a CRLF, possibly the first character of the next chunk
        if (c == 0x0A) continue;
      }

      if (c == 0x0D) {
        _afterCr = true;
        _endLine();
      } else if (c == 0x0A) {
        _endLine();
      } else {
        _line.writeCharCode(c);
      }
    }
  }

  void _endLine() {
    final line = _line.toString();
    _line.clear();

    if (line.isEmpty) {
      _dispatch();
      return;
    }

    if (line.startsWith(':')) return;

    final colon = line.indexOf(':');
    final String field;
    var value = '';

    if (colon < 0) {
      field = line;
    } else {
      field = line.substring(0, colon);
      value = line.substring(colon + 1);
      if (value.startsWith(' ')) value = value.substring(1);
    }

    switch (field) {
      case 'event':
        _eventType = value;
      case 'data':
        if (_hasData) _data.write('\n');
        _data.write(value);
        _hasData = true;
      case 'id':
        if (!value.contains('\u0000')) {
          _lastEventId = value;
          _idSetInBlock = true;
        }
      case 'retry':
        if (value.isNotEmpty &&
            value.codeUnits.every((u) => u >= 0x30 && u <= 0x39)) {
          final ms = int.tryParse(value);
          if (ms != null) _out.add(SseRetry(Duration(milliseconds: ms)));
        }
      default:
      // Unknown fields are ignored
    }
  }

  void _dispatch() {
    if (_hasData) {
      _out.add(
        SseEvent(
          _eventType.isEmpty ? 'message' : _eventType,
          _data.toString(),
          lastEventId: _lastEventId,
        ),
      );
    } else if (_idSetInBlock) {
      _out.add(SseLastEventId(_lastEventId));
    }

    _data.clear();
    _hasData = false;
    _eventType = '';
    _idSetInBlock = false;
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _out.addError(error, stackTrace);

  @override
  void close() => _out.close();
}
