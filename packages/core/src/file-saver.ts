import { sendLimitMessage, toApiError, type ApiClient, type ApiError } from './api.ts';
import { saveFile, type SavedFile } from './files.ts';
import { isAbort } from './timing.ts';
import type { FileItem } from './types.ts';

/** How saving one file is going. A file nobody saved, or whose save was cancelled, has none. */
export interface FileSave {
    /** `saving`: its bytes are arriving. `saved`: the browser has it. `failed`: `message` says why. */
    readonly phase: 'saving' | 'saved' | 'failed';
    /** How many of its bytes have arrived. */
    readonly received: number;
    readonly message: string | null;
}

/** The saves so far, by the item's id. */
export type FileSaverState = ReadonlyMap<string, FileSave>;

export interface FileSaverOptions {
    readonly api: ApiClient;
    /** Hands the finished file to the browser. Defaults to a download. */
    readonly save?: (file: SavedFile) => void;
}

type Listener = (state: FileSaverState) => void;

/**
 * Saves files from the feed: fetches the bytes with the sign-in, which a plain link can't carry, and then hands them
 * to the browser as a download. It follows Svelte's store contract, and never throws or rejects.
 */
export class FileSaver {
    readonly #api: ApiClient;
    readonly #save: (file: SavedFile) => void;
    readonly #listeners = new Set<Listener>();
    readonly #controllers = new Map<string, AbortController>();
    #state: FileSaverState = new Map();

    constructor(options: FileSaverOptions) {
        this.#api = options.api;
        this.#save = options.save ?? ((file) => saveFile(file));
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
        return this.#controllers.size > 0;
    }

    /** Saves a file, unless it is being saved already. */
    async save(item: FileItem): Promise<void> {
        const { id, name } = item;
        if (this.#controllers.has(id)) return;
        const controller = new AbortController();
        this.#controllers.set(id, controller);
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
            this.#set(id, { phase: 'failed', received: 0, message: saveFailure(toApiError(error)) });
        } finally {
            if (this.#controllers.get(id) === controller) this.#controllers.delete(id);
        }
    }

    /** Stops saving a file. */
    cancel(id: string): void {
        const controller = this.#controllers.get(id);
        if (!controller) return;
        this.#controllers.delete(id);
        controller.abort();
        this.#set(id, null);
    }

    /** Stops every save, as when the user signs out. */
    stop(): void {
        for (const id of [...this.#controllers.keys()]) this.cancel(id);
    }

    #set(id: string, save: FileSave | null): void {
        const state = new Map(this.#state);
        if (save) state.set(id, save);
        else state.delete(id);
        this.#state = state;
        for (const listener of [...this.#listeners]) listener(state);
    }
}

function saveFailure(error: ApiError): string {
    if (error.status === 404) return 'This file isn’t in Passel any more.';
    if (error.retryAfterMs !== null) return sendLimitMessage(error.retryAfterMs);
    if (error.isUnauthorized) return 'Passel refused your sign-in.';
    return 'Couldn’t save it. Check your connection, then try again.';
}
