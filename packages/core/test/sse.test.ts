import { describe, expect, it } from 'vitest';
import { readEventStream, SseParser, type SseEvent } from '../src/sse.ts';
import { toFeedEvent } from '../src/events.ts';

function parse(chunks: readonly string[]) {
    const events: SseEvent[] = [];
    const retries: number[] = [];
    const parser = new SseParser({ onEvent: (e) => events.push(e), onRetry: (ms) => retries.push(ms) });
    for (const chunk of chunks) parser.push(chunk);
    return { events, retries, parser };
}

/** Every way of cutting a string into two chunks. */
function splits(text: string): string[][] {
    return Array.from({ length: text.length + 1 }, (_, i) => [text.slice(0, i), text.slice(i)]);
}

describe('SseParser', () => {
    const stream = 'retry: 3000\nevent: resync\ndata: {}\n\nevent: item-deleted\ndata: {"id":"a1"}\n\n';

    it('reads the example stream', () => {
        const { events, retries } = parse([stream]);
        expect(retries).toEqual([3000]);
        expect(events).toEqual([
            { event: 'resync', data: '{}', lastEventId: '' },
            { event: 'item-deleted', data: '{"id":"a1"}', lastEventId: '' },
        ]);
    });

    it.each(['\n', '\r', '\r\n'])('accepts %j line endings, split anywhere', (eol) => {
        const text = stream.replaceAll('\n', eol);
        for (const chunks of splits(text)) {
            expect(parse(chunks).events.map((e) => e.event)).toEqual(['resync', 'item-deleted']);
        }
    });

    it('reads a stream one character at a time', () => {
        const text = 'event: a\r\ndata: 1\r\n\r\nevent: b\rdata: 2\r\rdata: 3\n\n';
        expect(parse([...text]).events.map((e) => [e.event, e.data])).toEqual([
            ['a', '1'],
            ['b', '2'],
            ['message', '3'],
        ]);
    });

    it('ignores comments and unknown fields, and joins data lines with LF', () => {
        const { events } = parse([': hello\nfoo: bar\nevent: x\ndata: one\ndata:two\ndata\n\n']);
        expect(events).toEqual([{ event: 'x', data: 'one\ntwo\n', lastEventId: '' }]);
    });

    it('strips one leading space only', () => {
        expect(parse(['data:   spaced\n\n']).events[0]!.data).toBe('  spaced');
    });

    it('does not dispatch a frame with no data, and resets its event name', () => {
        const { events } = parse(['event: lonely\n\ndata: x\n\n']);
        expect(events).toEqual([{ event: 'message', data: 'x', lastEventId: '' }]);
    });

    it('keeps the last event id across events, and ignores ids with NUL', () => {
        const { events, parser } = parse(['id: 7\ndata: a\n\ndata: b\n\nid: bad\0\ndata: c\n\n']);
        expect(events.map((e) => e.lastEventId)).toEqual(['7', '7', '7']);
        expect(parser.lastEventId).toBe('7');
    });

    it('keeps an id only once its block is complete', () => {
        const { events, parser } = parse(['id: 7\ndata: a\n\nid: 8\ndata: cut off']);
        parser.end();
        expect(events.map((e) => e.lastEventId)).toEqual(['7']);
        expect(parser.lastEventId).toBe('7');
    });

    it('commits the id of a block that has no data', () => {
        const { events, parser } = parse(['id: 9\n\n']);
        expect(events).toEqual([]);
        expect(parser.lastEventId).toBe('9');
    });

    it('ignores a retry that is not all digits', () => {
        expect(parse(['retry: 3s\nretry: 2500\n\n']).retries).toEqual([2500]);
    });

    it('discards an unfinished event when the stream ends', () => {
        const { events, parser } = parse(['data: half']);
        parser.end();
        parser.push('data: whole\n\n');
        expect(events.map((e) => e.data)).toEqual(['whole']);
    });
});

describe('readEventStream', () => {
    it('decodes UTF-8 split across chunks', async () => {
        const bytes = new TextEncoder().encode('data: {"text":"café 🍵"}\n\n');
        const body = new ReadableStream<Uint8Array>({
            start(controller) {
                for (const byte of bytes) controller.enqueue(new Uint8Array([byte]));
                controller.close();
            },
        });
        const events: SseEvent[] = [];
        let chunks = 0;
        await readEventStream(body, new SseParser({ onEvent: (e) => events.push(e) }), () => chunks++);
        expect(events.map((e) => JSON.parse(e.data))).toEqual([{ text: 'café 🍵' }]);
        expect(chunks).toBe(bytes.length);
    });
});

describe('toFeedEvent', () => {
    const frame = (event: string, data: string) => ({ event, data, lastEventId: '' });
    const note = { kind: 'note', id: 'n1', createdAt: '2026-12-17T10:15:30.123Z', text: 'Pick up milk' };

    it('reads the events a client acts on', () => {
        expect(toFeedEvent(frame('resync', '{}'))).toEqual({ type: 'resync' });
        expect(toFeedEvent(frame('item-created', JSON.stringify(note)))).toEqual({ type: 'item-created', item: note });
        expect(toFeedEvent(frame('item-deleted', '{"id":"n1"}'))).toEqual({ type: 'item-deleted', id: 'n1' });
    });

    it('ignores ping, unknown events, unknown kinds and unreadable data', () => {
        expect(toFeedEvent(frame('ping', '{}'))).toBeUndefined();
        expect(toFeedEvent(frame('item-updated', JSON.stringify(note)))).toBeUndefined();
        expect(toFeedEvent(frame('message', '{}'))).toBeUndefined();
        expect(toFeedEvent(frame('item-created', JSON.stringify({ ...note, kind: 'file' })))).toBeUndefined();
        expect(toFeedEvent(frame('item-created', '{not json'))).toBeUndefined();
        expect(toFeedEvent(frame('item-deleted', '{}'))).toBeUndefined();
    });
});
