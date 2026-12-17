import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/sse.dart';

/// The parser follows the server-sent events specification's rules (docs/api/README.md, "Reading
/// the stream").
void main() {
  Future<List<SseMessage>> parse(List<List<int>> chunks) =>
      Stream.fromIterable(chunks).transform(const SseParser()).toList();

  Future<List<SseMessage>> parseText(List<String> chunks) =>
      parse(chunks.map(utf8.encode).toList());

  test('reads the example stream from the contract', () async {
    final messages = await parseText([
      'retry: 3000\nevent: resync\ndata: {}\n\n',
      'event: item-created\ndata: {"kind":"note","id":"x7","text":"Pick up milk"}\n\n',
      'event: ping\ndata: {}\n\n',
    ]);

    expect(messages, [
      const SseRetry(Duration(seconds: 3)),
      const SseEvent('resync', '{}'),
      const SseEvent(
        'item-created',
        '{"kind":"note","id":"x7","text":"Pick up milk"}',
      ),
      const SseEvent('ping', '{}'),
    ]);
  });

  test(
    'lines end in LF, CR or CRLF, also when a CRLF is split between chunks',
    () async {
      final messages = await parseText([
        'event: a\r\ndata: 1\r\n\r',
        '\nevent: b\rdata: 2\r\r',
        'event: c\ndata: 3\r',
        '\n\r\n',
      ]);

      expect(messages, [
        const SseEvent('a', '1'),
        const SseEvent('b', '2'),
        const SseEvent('c', '3'),
      ]);
    },
  );

  test(
    'several data lines join with LF; comments and unknown fields are ignored',
    () async {
      final messages = await parseText([
        ': a comment\nevent: x\ndata: one\nfoo: bar\ndata:two\ndata\n: another\n\n',
      ]);

      expect(messages, [const SseEvent('x', 'one\ntwo\n')]);
    },
  );

  test('an event with no name is a message; a block with no data dispatches nothing', () async {
    final messages = await parseText(['data: plain\n\nevent: empty\n\n']);

    expect(messages, [const SseEvent('message', 'plain')]);
  });

  test('decodes UTF-8 split across chunks, and drops a leading BOM', () async {
    final bytes = utf8.encode('﻿data: café ✓\n\n');
    final messages = await parse([
      for (var i = 0; i < bytes.length; i++) [bytes[i]],
    ]);

    expect(messages, [const SseEvent('message', 'café ✓')]);
  });

  test(
    'ids carry to later events, and an id-only block still reports it',
    () async {
      final messages = await parseText([
        'id: 7\ndata: a\n\ndata: b\n\nid: 8\n\nid\ndata: c\n\n',
      ]);

      expect(messages, [
        const SseEvent('message', 'a', lastEventId: '7'),
        const SseEvent('message', 'b', lastEventId: '7'),
        const SseLastEventId('8'),
        const SseEvent('message', 'c'),
      ]);
    },
  );

  test(
    'starts from the last event id it is given, and an empty id: clears it',
    () async {
      final messages = await Stream<List<int>>.value(
        utf8.encode('event: ping\ndata: {}\n\nid:\n\nevent: a\ndata: 1\n\n'),
      ).transform(const SseParser(lastEventId: 'e7')).toList();

      expect(messages, [
        const SseEvent('ping', '{}', lastEventId: 'e7'),
        const SseLastEventId(''),
        const SseEvent('a', '1'),
      ]);
    },
  );

  test('retry takes ASCII digits only', () async {
    final messages = await parseText([
      'retry: 1500\nretry: 2s\nretry: -1\nretry:\n\n',
    ]);

    expect(messages, [const SseRetry(Duration(milliseconds: 1500))]);
  });

  test('an event cut off by the end of the stream is discarded', () async {
    final messages = await parseText(['data: whole\n\ndata: cut']);

    expect(messages, [const SseEvent('message', 'whole')]);
  });

  test('passes errors on', () async {
    final controller = StreamController<List<int>>();
    final result = expectLater(
      controller.stream.transform(const SseParser()).toList(),
      throwsStateError,
    );

    controller.addError(StateError('dropped'));
    await controller.close();
    await result;
  });
}
