import { ApiError, type ApiClient } from './api.ts';
import { readEventStream, SseParser, type SseEvent } from './sse.ts';
import { globalTimers, sleep, type Timers } from './timing.ts';
import { parseItem, type Item } from './types.ts';

/** An event from the stream that a client acts on. `ping` only proves the stream is alive, so it isn't one. */
export type FeedEvent =
    | { readonly type: 'resync' }
    | { readonly type: 'item-created'; readonly item: Item }
    | { readonly type: 'item-deleted'; readonly id: string };

/**
 * Where the stream is: opening it, open, waiting to reconnect, stopped for good because the credentials were
 * refused, or stopped by the client.
 */
export type ConnectionState = 'connecting' | 'open' | 'waiting' | 'signed-out' | 'stopped';

export interface EventStreamOptions {
    readonly api: ApiClient;
    readonly onEvent: (event: FeedEvent) => void;
    readonly onStateChange?: (state: ConnectionState) => void;
    readonly timers?: Timers;
    /** A source of randomness in [0, 1), for the jitter on reconnects. */
    readonly random?: () => number;
}

/** The wait before reconnecting when the server sent no `retry:`. */
export const defaultRetryMs = 3000;
/** The longest wait between reconnects. */
export const maxRetryMs = 60_000;
/** A stream that sends no bytes for this long is treated as dead. The server pings after 20 s of quiet. */
export const idleTimeoutMs = 45_000;

/** Reads one frame's event, or `undefined` for one the client ignores (unknown names, `ping`, unreadable data). */
export function toFeedEvent(frame: SseEvent): FeedEvent | undefined {
    let data: unknown;
    try {
        data = JSON.parse(frame.data);
    } catch {
        return undefined;
    }
    switch (frame.event) {
        case 'resync':
            return { type: 'resync' };
        case 'item-created': {
            const item = parseItem(data);
            return item && { type: 'item-created', item };
        }
        case 'item-deleted': {
            const id = (data as { id?: unknown } | null)?.id;
            return typeof id === 'string' ? { type: 'item-deleted', id } : undefined;
        }
        default:
            return undefined;
    }
}

/**
 * Holds the live event stream open, reconnecting by the contract's rules: wait the server's `retry:` (3 s by
 * default) plus up to half again at random, double the wait after each failed attempt up to 60 s, send
 * `Last-Event-ID` when an id arrived, treat 45 s without bytes as a dead stream, and stop on a 401. After a 429,
 * such as a refresh refused for coming too often, it waits at least the `Retry-After`, even past 60 s.
 */
export class EventStream {
    readonly #options: EventStreamOptions;
    readonly #timers: Timers;
    readonly #random: () => number;
    #controller: AbortController | null = null;
    #state: ConnectionState = 'stopped';
    #retryMs = defaultRetryMs;
    #lastEventId = '';

    constructor(options: EventStreamOptions) {
        this.#options = options;
        this.#timers = options.timers ?? globalTimers;
        this.#random = options.random ?? Math.random;
    }

    get state(): ConnectionState {
        return this.#state;
    }

    /** Starts holding the stream open. Does nothing if it already is. */
    start(): void {
        if (this.#controller) return;
        const controller = new AbortController();
        this.#controller = controller;
        void this.#run(controller.signal);
    }

    /** Closes the stream and stops reconnecting. */
    stop(): void {
        this.#controller?.abort();
        this.#controller = null;
        this.#setState('stopped');
    }

    async #run(signal: AbortSignal): Promise<void> {
        let failures = 0;
        while (!signal.aborted) {
            this.#setState('connecting');
            const opened = await this.#connectOnce(signal);
            if (signal.aborted) return;
            if (opened === 'unauthorized') {
                this.#controller = null;
                this.#setState('signed-out');
                return;
            }

            failures = opened === 'opened' ? 0 : failures + 1;
            const base = Math.min(this.#retryMs * 2 ** failures, maxRetryMs);
            const backoff = Math.min(base + base * 0.5 * this.#random(), maxRetryMs);
            const wait = typeof opened === 'number' ? Math.max(backoff, opened) : backoff;
            this.#setState('waiting');
            try {
                await sleep(wait, this.#timers, signal);
            } catch {
                return;
            }
        }
    }

    /**
     * One connection, to its end. Answers whether it opened, so a failure can back off further; for a 429, the
     * `Retry-After` in ms, which is a failure that must wait at least that long.
     */
    async #connectOnce(signal: AbortSignal): Promise<'opened' | 'failed' | 'unauthorized' | number> {
        const attempt = new AbortController();
        const abortAttempt = () => attempt.abort();
        signal.addEventListener('abort', abortAttempt, { once: true });

        let idle: unknown;
        const resetIdle = () => {
            this.#timers.clearTimeout(idle);
            idle = this.#timers.setTimeout(abortAttempt, idleTimeoutMs);
        };

        try {
            resetIdle();
            let response: Response;
            try {
                response = await this.#options.api.openEvents({ lastEventId: this.#lastEventId, signal: attempt.signal });
            } catch (error) {
                if (error instanceof ApiError && error.isUnauthorized) return 'unauthorized';
                if (error instanceof ApiError && error.retryAfterMs !== null) return error.retryAfterMs;
                return 'failed';
            }
            // Stopped while the headers were arriving: this run is over, and its state must not overwrite a new one.
            if (attempt.signal.aborted) {
                await response.body?.cancel().catch(() => {});
                return 'failed';
            }

            this.#setState('open');
            const parser = new SseParser({
                lastEventId: this.#lastEventId,
                onEvent: (frame) => {
                    // A read that finished just before a stop still hands over its bytes: pass none of them on.
                    if (attempt.signal.aborted) return;
                    const event = toFeedEvent(frame);
                    if (event) this.#options.onEvent(event);
                },
                onRetry: (ms) => {
                    this.#retryMs = ms;
                },
            });
            try {
                await readEventStream(response.body!, parser, resetIdle);
            } catch {
                // Aborted for being idle, or a broken connection: either way the stream has ended, and the next
                // one opens after the usual wait.
            } finally {
                this.#lastEventId = parser.lastEventId;
            }
            return 'opened';
        } finally {
            this.#timers.clearTimeout(idle);
            signal.removeEventListener('abort', abortAttempt);
        }
    }

    #setState(state: ConnectionState): void {
        if (this.#state === state) return;
        this.#state = state;
        this.#options.onStateChange?.(state);
    }
}
