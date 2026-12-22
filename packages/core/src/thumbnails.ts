import { toApiError, type ApiClient } from './api.ts';
import type { FeedState, FeedStore } from './feed.ts';
import { globalTimers, type Timers } from './timing.ts';
import type { FileItem, Item } from './types.ts';

/** Whether the API may have a small picture of an item: of any image, since only the API knows which formats have one. */
export function mayHaveThumbnail(item: Item): item is FileItem {
    return item.kind === 'file' && item.mediaType.startsWith('image/');
}

/** The object URLs of the pictures there are, by the item's id. */
export type ThumbnailsState = ReadonlyMap<string, string>;

export interface ThumbnailsOptions {
    readonly api: ApiClient;
    /** The feed the images are in, which says when one is gone. */
    readonly feed: FeedStore;
    /** How many bytes of pictures are kept, though none that is on the screen goes for it. 16 MB by default. */
    readonly memoryLimit?: number;
    readonly timers?: Timers;
}

type Listener = (state: ThumbnailsState) => void;

/** How many are asked for at a time. */
const atOnce = 4;

/**
 * The small pictures of the image files in the feed (docs/api/README.md, "Thumbnails"), as object URLs, since an
 * `<img>` can't send the sign-in. It follows Svelte's store contract, and never throws or rejects.
 *
 * - A card asks for its picture with `show` once it is on the screen, and calls the function that answers when it
 *   leaves, which gives up a request on its way. Those shown first are asked for first, four at a time.
 * - After a 404 there is none, and it doesn't ask for that item again. After a 429 it asks for nothing until
 *   `Retry-After` has passed. After any other failure it asks again when a card of that item is next shown.
 * - The pictures are in memory only, and no longer than their item is in the feed: one goes when its item is deleted,
 *   here or on another device, or is missing after a `resync`, and all of them when the user signs out or `stop` is
 *   called. When they take more than `memoryLimit`, those shown longest ago go first.
 */
export class Thumbnails {
    readonly #api: ApiClient;
    readonly #memoryLimit: number;
    readonly #timers: Timers;
    readonly #listeners = new Set<Listener>();
    /** The cards on the screen, by their item's id, in the order they came. An item can have two. */
    readonly #shown = new Map<string, Set<object>>();
    /** The items whose picture failed to arrive since a card of theirs was last shown. */
    readonly #failed = new Set<string>();
    /** The items there is no picture of. Their ids are never used again. */
    readonly #without = new Set<string>();
    /** The requests on their way, by the item's id. */
    readonly #asked = new Map<string, AbortController>();
    /** The 429s being waited out. */
    readonly #waits = new Set<object>();
    /** The pictures there are, those shown longest ago first. */
    readonly #pictures = new Map<string, { readonly url: string; readonly size: number }>();
    #inFeed: ReadonlySet<string> = new Set();
    #asksSoon = false;
    #state: ThumbnailsState = new Map();

    constructor(options: ThumbnailsOptions) {
        this.#api = options.api;
        this.#memoryLimit = options.memoryLimit ?? 16 * 1024 * 1024;
        this.#timers = options.timers ?? globalTimers;
        // For good: the two are made together, for one signed-in user.
        options.feed.subscribe((feed) => this.#follow(feed));
    }

    get state(): ThumbnailsState {
        return this.#state;
    }

    subscribe(listener: Listener): () => void {
        this.#listeners.add(listener);
        listener(this.#state);
        return () => {
            this.#listeners.delete(listener);
        };
    }

    /** A card of an image is on the screen. Call what this answers when it leaves. */
    show(id: string): () => void {
        const card = {};
        const cards = this.#shown.get(id);
        if (cards) cards.add(card);
        else this.#shown.set(id, new Set([card]));
        this.#failed.delete(id);

        const picture = this.#pictures.get(id);
        if (picture) {
            this.#pictures.delete(id);
            this.#pictures.set(id, picture);
        }
        this.#askSoon();
        return () => this.#hide(id, card);
    }

    /**
     * Forgets every picture and gives up every request, as when the user signs out. It asks again only for a card shown
     * after this.
     */
    stop(): void {
        for (const id of [...this.#asked.keys()]) this.#giveUp(id);
        this.#shown.clear();
        this.#forget([...this.#pictures.keys()]);
    }

    #hide(id: string, card: object): void {
        const cards = this.#shown.get(id);
        if (!cards?.delete(card) || cards.size > 0) return;
        this.#shown.delete(id);
        this.#giveUp(id);
        this.#makeRoom();
        this.#askSoon();
    }

    /** Asks once every card that comes or goes with this one has said so, and the cards of items that went are gone. */
    #askSoon(): void {
        if (this.#asksSoon) return;
        this.#asksSoon = true;
        this.#timers.setTimeout(() => {
            this.#asksSoon = false;
            this.#askNext();
        }, 0);
    }

    #askNext(): void {
        if (this.#waits.size > 0) return;
        for (const id of this.#shown.keys()) {
            if (this.#asked.size >= atOnce) return;
            if (this.#asked.has(id) || this.#pictures.has(id) || this.#failed.has(id) || this.#without.has(id)) continue;
            void this.#ask(id);
        }
    }

    async #ask(id: string): Promise<void> {
        const controller = new AbortController();
        this.#asked.set(id, controller);
        try {
            const picture = await this.#api.thumbnail(id, controller.signal);
            if (!controller.signal.aborted) this.#keep(id, picture);
        } catch (error) {
            if (controller.signal.aborted) return;
            const { status, retryAfterMs } = toApiError(error);
            if (status === 404) this.#without.add(id);
            else if (retryAfterMs !== null) this.#waitOut(retryAfterMs);
            else this.#failed.add(id);
        } finally {
            // Given up, it may have been asked for again since.
            if (this.#asked.get(id) === controller) this.#asked.delete(id);
            this.#askSoon();
        }
    }

    #giveUp(id: string): void {
        const controller = this.#asked.get(id);
        this.#asked.delete(id);
        controller?.abort();
    }

    /** Asks for nothing until `ms` have passed, and any other wait there is. */
    #waitOut(ms: number): void {
        const wait = {};
        this.#waits.add(wait);
        this.#timers.setTimeout(() => {
            this.#waits.delete(wait);
            this.#askNext();
        }, ms);
    }

    #keep(id: string, picture: Blob): void {
        this.#pictures.set(id, { url: URL.createObjectURL(picture), size: picture.size });
        this.#changed();
        this.#makeRoom();
    }

    /** Forgets the pictures shown longest ago while there are too many bytes of them, but none that is on the screen. */
    #makeRoom(): void {
        let size = 0;
        for (const picture of this.#pictures.values()) size += picture.size;
        const old: string[] = [];
        for (const [id, picture] of this.#pictures) {
            if (size <= this.#memoryLimit) break;
            if (this.#shown.has(id)) continue;
            size -= picture.size;
            old.push(id);
        }
        this.#forget(old);
    }

    /** Forgets what the feed no longer has. An image that was never in it, as one opened by its id, goes once deleted. */
    #follow({ items, deleted, status }: FeedState): void {
        if (status === 'signed-out') {
            this.stop();
            return;
        }
        const before = this.#inFeed;
        const inFeed = new Set(items.map((item) => item.id));
        this.#inFeed = inFeed;
        const isGone = (id: string) => deleted.has(id) || (before.has(id) && !inFeed.has(id));
        const asked = [...this.#asked.keys()].filter(isGone);
        const pictures = [...this.#pictures.keys()].filter(isGone);
        if (asked.length + pictures.length === 0) return;
        for (const id of asked) this.#giveUp(id);
        this.#forget(pictures);
        // One that a `resync` left out may have a card outside the list still, which asks whether it is there.
        this.#askSoon();
    }

    #forget(ids: readonly string[]): void {
        if (ids.length === 0) return;
        const urls = ids.map((id) => this.#pictures.get(id)!.url);
        for (const id of ids) this.#pictures.delete(id);
        // Said first, so that no card is given a URL that no longer works.
        this.#changed();
        for (const url of urls) URL.revokeObjectURL(url);
    }

    #changed(): void {
        this.#state = new Map([...this.#pictures].map(([id, { url }]) => [id, url]));
        for (const listener of [...this.#listeners]) listener(this.#state);
    }
}
