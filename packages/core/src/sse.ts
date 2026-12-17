// A server-sent events parser that follows the HTML specification's rules
// (https://html.spec.whatwg.org/multipage/server-sent-events.html#event-stream-interpretation), for streams read
// with fetch: EventSource can't send the Authorization header.

/** One dispatched event. `event` is `message` when the frame named none. */
export interface SseEvent {
    readonly event: string;
    readonly data: string;
    /** The last event id seen on this stream, as the specification keeps it, or `''` for none. */
    readonly lastEventId: string;
}

export interface SseHandlers {
    /** The last event id from an earlier stream, so it carries over a reconnect. */
    readonly lastEventId?: string;
    onEvent(event: SseEvent): void;
    /** A `retry:` field: the reconnection time in ms. */
    onRetry?(ms: number): void;
}

/**
 * Turns text, in chunks of any size, into events. Lines may end in LF, CR or CRLF, including a CRLF split across
 * two chunks. Feed it decoded text: `readEventStream` decodes UTF-8 across chunk boundaries.
 */
export class SseParser {
    readonly #handlers: SseHandlers;
    #buffer = '';
    #afterCr = false;
    #started = false;
    #eventType = '';
    #data = '';
    #hasData = false;
    #lastEventId = '';
    /** An `id:` seen in the event being read, committed only when its blank line arrives. */
    #pendingId: string | null = null;

    constructor(handlers: SseHandlers) {
        this.#handlers = handlers;
        this.#lastEventId = handlers.lastEventId ?? '';
    }

    /**
     * The id of the last complete event block, which a reconnect sends as `Last-Event-ID`. An id in a block the
     * stream cut off is not kept, so a server that replays after it can't skip the event that was lost.
     */
    get lastEventId(): string {
        return this.#lastEventId;
    }

    push(chunk: string): void {
        if (!this.#started && chunk.length > 0) {
            this.#started = true;
            if (chunk.charCodeAt(0) === 0xfeff) chunk = chunk.slice(1);
        }
        if (this.#afterCr && chunk.startsWith('\n')) chunk = chunk.slice(1);
        this.#afterCr = false;

        const text = this.#buffer + chunk;
        let start = 0;
        for (let i = 0; i < text.length; i++) {
            const c = text.charCodeAt(i);
            if (c !== 0x0a && c !== 0x0d) continue;
            this.#line(text.slice(start, i));
            if (c === 0x0d) {
                if (i + 1 === text.length) this.#afterCr = true;
                else if (text.charCodeAt(i + 1) === 0x0a) i++;
            }
            start = i + 1;
        }
        this.#buffer = text.slice(start);
    }

    /**
     * The stream ended. An event without its closing blank line is discarded, as the specification says, and the
     * parser is ready for a new stream, keeping the last event id.
     */
    end(): void {
        this.#buffer = '';
        this.#afterCr = false;
        this.#started = false;
        this.#eventType = '';
        this.#data = '';
        this.#hasData = false;
        this.#pendingId = null;
    }

    #line(line: string): void {
        if (line === '') {
            this.#dispatch();
            return;
        }
        if (line.startsWith(':')) return;

        const colon = line.indexOf(':');
        let field = line;
        let value = '';
        if (colon >= 0) {
            field = line.slice(0, colon);
            value = line.slice(colon + 1);
            if (value.startsWith(' ')) value = value.slice(1);
        }

        switch (field) {
            case 'event':
                this.#eventType = value;
                break;
            case 'data':
                this.#data += value + '\n';
                this.#hasData = true;
                break;
            case 'id':
                if (!value.includes('\0')) this.#pendingId = value;
                break;
            case 'retry':
                if (/^\d+$/.test(value)) this.#handlers.onRetry?.(Number(value));
                break;
            default:
                break;
        }
    }

    #dispatch(): void {
        // The block is complete, so its id counts even when the block has no data.
        if (this.#pendingId !== null) this.#lastEventId = this.#pendingId;
        this.#pendingId = null;
        const type = this.#eventType;
        this.#eventType = '';
        if (!this.#hasData) return;
        const data = this.#data.slice(0, -1);
        this.#data = '';
        this.#hasData = false;
        this.#handlers.onEvent({ event: type || 'message', data, lastEventId: this.#lastEventId });
    }
}

/**
 * Reads a response body to its end, decoding UTF-8 across chunk boundaries and feeding the parser. `onBytes` is
 * called for every chunk, events or not, so a caller can tell a quiet stream from a dead one.
 */
export async function readEventStream(
    body: ReadableStream<Uint8Array>,
    parser: SseParser,
    onBytes?: () => void,
): Promise<void> {
    const decoder = new TextDecoder('utf-8');
    const reader = body.getReader();
    try {
        for (;;) {
            const { done, value } = await reader.read();
            if (done) break;
            onBytes?.();
            parser.push(decoder.decode(value, { stream: true }));
        }
        parser.push(decoder.decode());
    } finally {
        parser.end();
        reader.releaseLock();
    }
}
