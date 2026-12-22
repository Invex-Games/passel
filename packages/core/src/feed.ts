import { ApiError, sendLimitMessage, toApiError, type ApiClient } from './api.ts';
import { EventStream, maxRetryMs, type ConnectionState, type FeedEvent } from './events.ts';
import { globalTimers, isAbort, sleep, type Timers } from './timing.ts';
import type { Item, SendItemRequest } from './types.ts';

/**
 * - `loading`: waiting for the first page, which the stream's first `resync` fetches.
 * - `ready`: the list is the server's, kept up to date by the stream.
 * - `signed-out`: the API refused the credentials; nothing retries.
 */
export type FeedStatus = 'loading' | 'ready' | 'signed-out';

/** How deleting an item is going. An item nobody deleted, or that is gone, has none. */
export interface ItemDeletion {
    /** `deleting`: the API was asked. `failed`: the item stays, and `message` says why. */
    readonly phase: 'deleting' | 'failed';
    readonly message: string | null;
    /** After a 429, when trying again may work, in ms since the epoch by `now`; `null` otherwise. */
    readonly retryAt: number | null;
}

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
    /** The deletions this client asked for that are under way or failed, by the item's id. */
    readonly deletions: ReadonlyMap<string, ItemDeletion>;
    /**
     * The ids known to be deleted, by this client or another, since this store was made. An item can also leave
     * `items` without being deleted, when a `resync` drops the older pages.
     */
    readonly deleted: ReadonlySet<string>;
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

/**
 * The feed: one list, newest first, kept in step with the server by the event stream as docs/api/README.md
 * ("Live events") describes. It never fetches the list on its own: it opens the stream and fetches the first page
 * when `resync` arrives, holding back the items that arrive meanwhile. Events win over older responses, and an item
 * once deleted never comes back, whatever a late response still has.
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

    #state: FeedState = {
        items: [],
        nextCursor: null,
        status: 'loading',
        connection: 'stopped',
        loadingOlder: false,
        error: null,
        sendsPausedUntil: null,
        deletions: new Map(),
        deleted: new Set(),
    };

    /** Bumped by every `resync`. A response to a request from an earlier generation is stale. */
    #generation = 0;
    /** The items that arrived while a resync's fetch is in flight, held back until it returns; `null` when none is. */
    #held: Item[] | null = null;
    #resyncController: AbortController | null = null;
    #olderController: AbortController | null = null;
    #pauseTimer: unknown = undefined;
    /** Abandons the deletions under way. */
    #deletionsController = new AbortController();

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

    /**
     * Closes the stream, and abandons every fetch in flight and every deletion under way, which may still have reached
     * the API: the `resync` after the next `start` tells. The list stays as it is.
     */
    stop(): void {
        this.#stream.stop();
        this.#abandonFetches();
        this.#abandonDeletions();
        this.#held = null;
    }

    /**
     * Sends a note, a link or an uploaded file, once: a failed send isn't retried, because it may have been stored. On success the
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

        const generation = this.#generation;
        try {
            const item = await this.#api.sendItem(request);
            if (item && this.#isCurrent(generation)) this.#upsert([item], 'top');
            return { ok: true, item };
        } catch (error) {
            const apiError = toApiError(error);
            if (apiError.isUnauthorized) this.#signOut();
            // The send limit's, or a refresh's on the way to the send: either way no send works until then.
            if (apiError.retryAfterMs !== null) this.#pauseSends(apiError.retryAfterMs);
            return { ok: false, error: apiError };
        }
    }

    /**
     * Deletes an item, for every device. It stays in the list, with its state in `deletions`, until the API confirms
     * or the stream announces that it is gone, whichever is first, so it leaves while the stream is down too. When the
     * deletion fails the item stays, and `deletions` says why; calling this again tries again. It does nothing for an
     * item that is being deleted already, and never rejects.
     */
    async delete(id: string): Promise<void> {
        if (this.#state.deleted.has(id) || this.#state.deletions.get(id)?.phase === 'deleting') return;
        const { signal } = this.#deletionsController;
        this.#setDeletion(id, { phase: 'deleting', message: null, retryAt: null });
        try {
            await this.#api.deleteItem(id, signal);
            this.#gone(id);
        } catch (error) {
            // Announced meanwhile: whatever happened to the answer, the item is gone. Or abandoned: `stop` cleared its
            // state, which may be a newer deletion's by now.
            if (this.#state.deleted.has(id) || signal.aborted) return;
            const apiError = toApiError(error);
            if (apiError.isUnauthorized) {
                this.#setDeletion(id, null);
                this.#signOut();
                return;
            }
            const { retryAfterMs } = apiError;
            const retryAt = retryAfterMs === null ? null : this.#now() + retryAfterMs;
            this.#setDeletion(id, { phase: 'failed', message: deleteFailure(apiError), retryAt });
        }
    }

    /** Fetches the next, older page, if there is one and none is being fetched. */
    async loadOlder(): Promise<void> {
        const cursor = this.#state.nextCursor;
        if (!cursor || this.#state.loadingOlder || this.#state.status !== 'ready' || this.#held) return;

        const controller = new AbortController();
        this.#olderController = controller;
        const generation = this.#generation;
        this.#update({ loadingOlder: true });
        try {
            const page = await this.#api.listItems({ cursor, limit: this.#pageSize, signal: controller.signal });
            if (!this.#isCurrent(generation)) return;
            this.#upsert(page.items, 'bottom');
            this.#update({ nextCursor: page.nextCursor, error: null });
        } catch (error) {
            if (isAbort(error) || !this.#isCurrent(generation)) return;
            const apiError = toApiError(error);
            if (apiError.isUnauthorized) this.#signOut();
            else this.#update({ error: apiError });
        } finally {
            if (this.#olderController === controller) {
                this.#olderController = null;
                this.#update({ loadingOlder: false });
            }
        }
    }

    #onEvent(event: FeedEvent): void {
        if (event.type === 'resync') this.#resync();
        // Never held back: the page being fetched can't bring the item back, so it needn't wait for it.
        else if (event.type === 'item-deleted') this.#gone(event.id);
        else if (this.#held) this.#held.push(event.item);
        else this.#upsert([event.item], 'top');
    }

    /** Steps 1 to 5 of "Starting and resyncing": fetch the first page, holding new items back, and start over on another resync. */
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
                const items = dedupe(page.items).filter((item) => !this.#state.deleted.has(item.id));
                this.#update({ items, nextCursor: page.nextCursor, status: 'ready', error: null });
                for (const item of held) this.#upsert([item], 'top');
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

    /** A response is current if no resync started since the generation its request was made in, and none is in flight now. */
    #isCurrent(generation: number): boolean {
        return generation === this.#generation && this.#held === null;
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

    /** An abandoned deletion can be asked for again. One that failed keeps its message. */
    #abandonDeletions(): void {
        this.#deletionsController.abort();
        this.#deletionsController = new AbortController();
        const { deletions } = this.#state;
        const failed = new Map([...deletions].filter(([, { phase }]) => phase === 'failed'));
        if (failed.size !== deletions.size) this.#update({ deletions: failed });
    }

    #signOut(): void {
        this.#stream.stop();
        this.#abandonFetches();
        this.#held = null;
        this.#update({ status: 'signed-out', connection: 'signed-out' });
    }

    /**
     * Replaces items the list already has in place, and adds the rest at the top or the bottom, in order. Leaves out
     * the ones known to be deleted.
     */
    #upsert(arrived: readonly Item[], where: 'top' | 'bottom'): void {
        const items = arrived.filter((item) => !this.#state.deleted.has(item.id));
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

    /** An item is deleted, as the API confirmed or the stream announced: whichever comes second changes nothing. */
    #gone(id: string): void {
        const { items, deletions, deleted } = this.#state;
        if (deleted.has(id)) return;
        this.#update({
            items: items.filter((item) => item.id !== id),
            deletions: without(deletions, id),
            deleted: new Set(deleted).add(id),
        });
    }

    #setDeletion(id: string, deletion: ItemDeletion | null): void {
        const { deletions } = this.#state;
        this.#update({ deletions: deletion ? new Map(deletions).set(id, deletion) : without(deletions, id) });
    }

    #update(change: Partial<FeedState>): void {
        this.#state = { ...this.#state, ...change };
        for (const listener of this.#listeners) listener(this.#state);
    }
}

function deleteFailure(error: ApiError): string {
    const what = 'Couldn’t delete it.';
    if (error.retryAfterMs !== null) return `${what} ${sendLimitMessage(error.retryAfterMs)}`;
    return `${what} ${error.isTransient ? 'Check your connection, then try again.' : 'Try again.'}`;
}

function without<V>(map: ReadonlyMap<string, V>, id: string): ReadonlyMap<string, V> {
    if (!map.has(id)) return map;
    const rest = new Map(map);
    rest.delete(id);
    return rest;
}

function dedupe(items: readonly Item[]): Item[] {
    const seen = new Set<string>();
    return items.filter((item) => {
        if (seen.has(item.id)) return false;
        seen.add(item.id);
        return true;
    });
}
