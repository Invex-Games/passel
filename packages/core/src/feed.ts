import { ApiError, type ApiClient } from './api.ts';
import { EventStream, maxRetryMs, type ConnectionState, type FeedEvent } from './events.ts';
import { globalTimers, isAbort, sleep, type Timers } from './timing.ts';
import type { Item, SendItemRequest } from './types.ts';

/**
 * - `loading`: waiting for the first page, which the stream's first `resync` fetches.
 * - `ready`: the list is the server's, kept up to date by the stream.
 * - `signed-out`: the API refused the credentials; nothing retries.
 */
export type FeedStatus = 'loading' | 'ready' | 'signed-out';

export interface FeedState {
    /** Newest first, in the API's order. */
    readonly items: readonly Item[];
    /** The cursor for the next, older page, or `null` when the list holds the last page. */
    readonly nextCursor: string | null;
    readonly status: FeedStatus;
    readonly connection: ConnectionState;
    /** An older page is being fetched. */
    readonly loadingOlder: boolean;
    /** The last fetch of the feed that failed and is being retried, for showing; `null` once one succeeds. */
    readonly error: ApiError | null;
    /**
     * After a send was refused with 429, when sending may work again, in ms since the epoch by `now`; `null` once it
     * has passed, or when no send was refused.
     */
    readonly sendsPausedUntil: number | null;
}

export type SendResult =
    | { readonly ok: true; readonly item: Item | undefined }
    | { readonly ok: false; readonly error: ApiError };

export interface FeedStoreOptions {
    readonly api: ApiClient;
    /** The items per page. The API's default (50) when left out. */
    readonly pageSize?: number;
    readonly timers?: Timers;
    /** A source of randomness in [0, 1), for jitter. */
    readonly random?: () => number;
    /** The clock, in ms since the epoch. */
    readonly now?: () => number;
}

type Listener = (state: FeedState) => void;

/** An operation whose response may arrive after events that change the same items: a send or an older page. */
interface InFlight {
    /** The resync generation it started in. A resync since then means its result is stale. */
    readonly generation: number;
    /** The ids `item-deleted` removed while it was in flight, which its result must leave out. */
    readonly deleted: Set<string>;
}

/**
 * The feed: one list, newest first, kept in step with the server by the event stream as docs/api/README.md
 * ("Live events") describes. It never fetches the list on its own: it opens the stream and fetches the first page
 * when `resync` arrives, holding back the events that arrive meanwhile. Events win over older responses.
 *
 * It follows Svelte's store contract: `subscribe` calls the listener at once and on every change, and answers the
 * function that unsubscribes.
 */
export class FeedStore {
    readonly #api: ApiClient;
    readonly #pageSize: number | undefined;
    readonly #timers: Timers;
    readonly #random: () => number;
    readonly #now: () => number;
    readonly #stream: EventStream;
    readonly #listeners = new Set<Listener>();
    readonly #inFlight = new Set<InFlight>();

    #state: FeedState = {
        items: [],
        nextCursor: null,
        status: 'loading',
        connection: 'stopped',
        loadingOlder: false,
        error: null,
        sendsPausedUntil: null,
    };

    /** Bumped by every `resync`. */
    #generation = 0;
    /** The events held back while a resync's fetch is in flight, or `null` when none is. */
    #held: FeedEvent[] | null = null;
    #resyncController: AbortController | null = null;
    #olderController: AbortController | null = null;
    #pauseTimer: unknown = undefined;

    constructor(options: FeedStoreOptions) {
        this.#api = options.api;
        this.#pageSize = options.pageSize;
        this.#timers = options.timers ?? globalTimers;
        this.#random = options.random ?? Math.random;
        this.#now = options.now ?? Date.now;
        this.#stream = new EventStream({
            api: this.#api,
            timers: this.#timers,
            random: this.#random,
            onEvent: (event) => this.#onEvent(event),
            onStateChange: (connection) => {
                this.#update({ connection });
                if (connection === 'signed-out') this.#signOut();
            },
        });
    }

    get state(): FeedState {
        return this.#state;
    }

    subscribe(listener: Listener): () => void {
        this.#listeners.add(listener);
        listener(this.#state);
        return () => {
            this.#listeners.delete(listener);
        };
    }

    /** Opens the event stream; its first `resync` loads the feed. */
    start(): void {
        if (this.#state.status === 'signed-out') return;
        this.#stream.start();
    }

    /** Closes the stream and abandons every fetch in flight. The list stays as it is. */
    stop(): void {
        this.#stream.stop();
        this.#abandonFetches();
        this.#held = null;
    }

    /**
     * Sends a note or a link, once: a failed send isn't retried, because it may have been stored. On success the
     * item joins the list unless a `resync` or an `item-deleted` overtook the response.
     *
     * A send refused with 429 wasn't stored, and isn't retried either: the user sees how long to wait, and sends
     * again. Until then `sendsPausedUntil` says when, and a send fails at once with a 429 of the time that is left,
     * without asking the API.
     */
    async send(request: SendItemRequest): Promise<SendResult> {
        const until = this.#state.sendsPausedUntil;
        const now = this.#now();
        if (until !== null && now < until) return { ok: false, error: new ApiError(429, null, undefined, until - now) };

        const flight = this.#begin();
        try {
            const item = await this.#api.sendItem(request);
            if (item && this.#isCurrent(flight) && !flight.deleted.has(item.id)) this.#upsert([item], 'top');
            return { ok: true, item };
        } catch (error) {
            const apiError = toApiError(error);
            if (apiError.isUnauthorized) this.#signOut();
            // The send limit's, or a refresh's on the way to the send: either way no send works until then.
            if (apiError.retryAfterMs !== null) this.#pauseSends(apiError.retryAfterMs);
            return { ok: false, error: apiError };
        } finally {
            this.#inFlight.delete(flight);
        }
    }

    /** Deletes an item. It leaves the list when the stream announces it, so every client sees the same. */
    async delete(id: string): Promise<SendResult> {
        try {
            await this.#api.deleteItem(id);
            return { ok: true, item: undefined };
        } catch (error) {
            const apiError = toApiError(error);
            if (apiError.isUnauthorized) this.#signOut();
            return { ok: false, error: apiError };
        }
    }

    /** Fetches the next, older page, if there is one and none is being fetched. */
    async loadOlder(): Promise<void> {
        const cursor = this.#state.nextCursor;
        if (!cursor || this.#state.loadingOlder || this.#state.status !== 'ready' || this.#held) return;

        const controller = new AbortController();
        this.#olderController = controller;
        const flight = this.#begin();
        this.#update({ loadingOlder: true });
        try {
            const page = await this.#api.listItems({ cursor, limit: this.#pageSize, signal: controller.signal });
            if (!this.#isCurrent(flight)) return;
            this.#upsert(page.items.filter((item) => !flight.deleted.has(item.id)), 'bottom');
            this.#update({ nextCursor: page.nextCursor, error: null });
        } catch (error) {
            if (isAbort(error) || !this.#isCurrent(flight)) return;
            const apiError = toApiError(error);
            if (apiError.isUnauthorized) this.#signOut();
            else this.#update({ error: apiError });
        } finally {
            this.#inFlight.delete(flight);
            if (this.#olderController === controller) {
                this.#olderController = null;
                this.#update({ loadingOlder: false });
            }
        }
    }

    #onEvent(event: FeedEvent): void {
        if (event.type === 'resync') {
            this.#resync();
            return;
        }
        if (event.type === 'item-deleted') {
            for (const flight of this.#inFlight) flight.deleted.add(event.id);
        }
        if (this.#held) this.#held.push(event);
        else this.#apply(event);
    }

    #apply(event: FeedEvent): void {
        if (event.type === 'item-created') this.#upsert([event.item], 'top');
        else if (event.type === 'item-deleted') this.#remove(event.id);
    }

    /** Steps 1 to 5 of "Starting and resyncing": fetch the first page, holding events back, and start over on another resync. */
    #resync(): void {
        this.#generation++;
        this.#abandonFetches();
        this.#held = [];
        const controller = new AbortController();
        this.#resyncController = controller;
        void this.#fetchFirstPage(this.#generation, controller.signal);
    }

    async #fetchFirstPage(generation: number, signal: AbortSignal): Promise<void> {
        for (let failures = 0; ; failures++) {
            try {
                const page = await this.#api.listItems({ limit: this.#pageSize, signal });
                if (generation !== this.#generation) return;

                const held = this.#held ?? [];
                this.#held = null;
                this.#resyncController = null;
                this.#update({ items: dedupe(page.items), nextCursor: page.nextCursor, status: 'ready', error: null });
                for (const event of held) this.#apply(event);
                return;
            } catch (error) {
                if (isAbort(error) || generation !== this.#generation) return;
                const apiError = toApiError(error);
                if (apiError.isUnauthorized) {
                    this.#signOut();
                    return;
                }
                this.#update({ error: apiError });
            }

            const base = Math.min(1000 * 2 ** failures, maxRetryMs);
            const backoff = Math.min(base + base * 0.5 * this.#random(), maxRetryMs);
            try {
                // A 429 (a refresh refused for coming too often) says how long to wait at least.
                await sleep(Math.max(backoff, this.#state.error?.retryAfterMs ?? 0), this.#timers, signal);
            } catch {
                return;
            }
        }
    }

    #pauseSends(ms: number): void {
        const until = this.#now() + ms;
        if (this.#state.sendsPausedUntil !== null && this.#state.sendsPausedUntil >= until) return;
        this.#timers.clearTimeout(this.#pauseTimer);
        this.#pauseTimer = this.#timers.setTimeout(() => this.#update({ sendsPausedUntil: null }), ms);
        this.#update({ sendsPausedUntil: until });
    }

    #begin(): InFlight {
        const flight: InFlight = { generation: this.#generation, deleted: new Set() };
        this.#inFlight.add(flight);
        return flight;
    }

    /** A response is current if no resync started since its request did, and none is in flight now. */
    #isCurrent(flight: InFlight): boolean {
        return flight.generation === this.#generation && this.#held === null;
    }

    /**
     * Abandons the resync fetch and any older-page fetch. Aborting may come too late for a response that has
     * already arrived, so this also starts a new generation, which every late response checks.
     */
    #abandonFetches(): void {
        this.#generation++;
        this.#resyncController?.abort();
        this.#resyncController = null;
        this.#olderController?.abort();
        this.#olderController = null;
        if (this.#state.loadingOlder) this.#update({ loadingOlder: false });
    }

    #signOut(): void {
        this.#stream.stop();
        this.#abandonFetches();
        this.#held = null;
        this.#update({ status: 'signed-out', connection: 'signed-out' });
    }

    /** Replaces items the list already has in place, and adds the rest at the top or the bottom, in order. */
    #upsert(items: readonly Item[], where: 'top' | 'bottom'): void {
        if (items.length === 0) return;
        const list = [...this.#state.items];
        const index = new Map(list.map((item, i) => [item.id, i]));
        const added = new Map<string, Item>();
        for (const item of items) {
            const at = index.get(item.id);
            if (at !== undefined) list[at] = item;
            else added.set(item.id, item);
        }
        // Items added at the top arrive one at a time, each newer than the last, so the newest goes first.
        const fresh = [...added.values()];
        this.#update({ items: where === 'top' ? [...fresh.reverse(), ...list] : [...list, ...fresh] });
    }

    #remove(id: string): void {
        const items = this.#state.items.filter((item) => item.id !== id);
        if (items.length !== this.#state.items.length) this.#update({ items });
    }

    #update(change: Partial<FeedState>): void {
        this.#state = { ...this.#state, ...change };
        for (const listener of this.#listeners) listener(this.#state);
    }
}

function dedupe(items: readonly Item[]): Item[] {
    const seen = new Set<string>();
    return items.filter((item) => {
        if (seen.has(item.id)) return false;
        seen.add(item.id);
        return true;
    });
}

function toApiError(error: unknown): ApiError {
    return error instanceof ApiError ? error : new ApiError(0, null, error instanceof Error ? error.message : undefined);
}
