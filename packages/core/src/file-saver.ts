import { sendLimitMessage, toApiError, type ApiClient, type ApiError } from './api.ts';
import type { FeedStore } from './feed.ts';
import { saveFile, type SavedFile } from './files.ts';
import { isAbort } from './timing.ts';
import type { FileItem } from './types.ts';

/** How saving one file is going. A file nobody saved, or whose save was cancelled, has none. */
export interface FileSave {
    /**
     * - `saving`: its bytes are arriving.
     * - `saved`: the browser has it.
     * - `failed`: `message` says why.
     * - `deleted`: it wasn't saved, because it was deleted first, here or on another device. `message` says so.
     */
    readonly phase: 'saving' | 'saved' | 'failed' | 'deleted';
    /** How many of its bytes have arrived. */
    readonly received: number;
    readonly message: string | null;
}

/** The saves so far, by the item's id. */
export type FileSaverState = ReadonlyMap<string, FileSave>;

export interface FileSaverOptions {
    readonly api: ApiClient;
    /** The feed the files are in, which says when one is deleted. */
    readonly feed: FeedStore;
    /** Hands the finished file to the browser. Defaults to a download. */
    readonly save?: (file: SavedFile) => void;
}

type Listener = (state: FileSaverState) => void;

/**
 * Saves files from the feed: fetches the bytes with the sign-in, which a plain link can't carry, and then hands them
 * to the browser as a download. It follows Svelte's store contract, and never throws or rejects.
 *
 * A file deleted while it is being saved isn't saved. The API would let the download go on to its end, but the file's
 * card, with the progress and Cancel, is gone from the feed by then.
 */
export class FileSaver {
    readonly #api: ApiClient;
    readonly #save: (file: SavedFile) => void;
    readonly #listeners = new Set<Listener>();
    /** The saves under way, by the item's id. */
    readonly #running = new Map<string, { readonly name: string; readonly controller: AbortController }>();
    #state: FileSaverState = new Map();

    constructor(options: FileSaverOptions) {
        this.#api = options.api;
        this.#save = options.save ?? ((file) => saveFile(file));
        // For good: the two are made together, for one signed-in user.
        options.feed.subscribe(({ deleted }) => {
            for (const id of [...this.#state.keys()]) if (deleted.has(id)) this.#deleted(id);
        });
    }

    get state(): FileSaverState {
        return this.#state;
    }

    subscribe(listener: Listener): () => void {
        this.#listeners.add(listener);
        listener(this.#state);
        return () => {
            this.#listeners.delete(listener);
        };
    }

    /** Whether leaving the page now would stop a save. */
    get busy(): boolean {
        return this.#running.size > 0;
    }

    /** Saves a file, unless it is being saved already. */
    async save(item: FileItem): Promise<void> {
        const { id, name } = item;
        if (this.#running.has(id)) return;
        const controller = new AbortController();
        this.#running.set(id, { name, controller });
        this.#set(id, { phase: 'saving', received: 0, message: null });
        try {
            const body = await this.#api.downloadFile(id, {
                signal: controller.signal,
                onProgress: (received) => {
                    if (!controller.signal.aborted) this.#set(id, { phase: 'saving', received, message: null });
                },
            });
            if (controller.signal.aborted) return;
            this.#save({ body, fileName: name });
            this.#set(id, { phase: 'saved', received: item.size, message: null });
        } catch (error) {
            if (controller.signal.aborted || isAbort(error)) return;
            const apiError = toApiError(error);
            this.#set(id, apiError.status === 404 ? deletedFirst(name) : { phase: 'failed', received: 0, message: saveFailure(apiError) });
        } finally {
            if (this.#running.get(id)?.controller === controller) this.#running.delete(id);
        }
    }

    /** Stops saving a file. */
    cancel(id: string): void {
        const running = this.#running.get(id);
        if (!running) return;
        this.#running.delete(id);
        running.controller.abort();
        this.#set(id, null);
    }

    /** Forgets a save that has ended, once the user has read what became of it. */
    dismiss(id: string): void {
        if (!this.#running.has(id)) this.#set(id, null);
    }

    /** Stops every save, as when the user signs out. */
    stop(): void {
        for (const id of [...this.#running.keys()]) this.cancel(id);
    }

    /** The feed says that a file is deleted: a save under way stops, and one that ended for any other reason is forgotten. */
    #deleted(id: string): void {
        const running = this.#running.get(id);
        if (running) {
            this.#running.delete(id);
            running.controller.abort();
            this.#set(id, deletedFirst(running.name));
        } else if (this.#state.get(id)?.phase !== 'deleted') this.#set(id, null);
    }

    #set(id: string, save: FileSave | null): void {
        const state = new Map(this.#state);
        if (save) state.set(id, save);
        else state.delete(id);
        this.#state = state;
        for (const listener of [...this.#listeners]) listener(state);
    }
}

const deletedFirst = (name: string): FileSave => ({ phase: 'deleted', received: 0, message: `“${name}” was deleted before it was saved.` });

function saveFailure(error: ApiError): string {
    if (error.retryAfterMs !== null) return sendLimitMessage(error.retryAfterMs);
    if (error.isUnauthorized) return 'Passel refused your sign-in.';
    return 'Couldn’t save it. Check your connection, then try again.';
}
