// The export of all of a user's files as one zip, saved as docs/api/README.md ("Exporting the files") asks: the place is
// chosen first, the zip is written there as it arrives, and it is kept only when it is whole.

import { ApiError, defaultFilesExportName, sendLimitMessage, toApiError, type ApiClient } from './api.ts';
import { formatSize, saveFile, type SavedFile } from './files.ts';
import { globalTimers, isAbort, type Timers } from './timing.ts';

/** How the export of the files is going, or how the last one ended. */
export interface FilesExport {
    /**
     * - `idle`: none was asked for, or the user closed the file picker.
     * - `starting`: the place is being chosen, or the API hasn't answered yet.
     * - `receiving`: the zip is arriving.
     * - `finishing`: all of it has arrived, and the browser is putting the file in its place.
     * - `stopping`: it was stopped, and what was written is being thrown away.
     * - `saved`: the zip is whole and kept.
     * - `empty`: the user has no files.
     * - `stopped`: it was stopped, and nothing was kept.
     * - `failed`: nothing was kept, and `message` says why.
     */
    readonly phase: 'idle' | 'starting' | 'receiving' | 'finishing' | 'stopping' | 'saved' | 'empty' | 'stopped' | 'failed';
    /** How many of its bytes are written. */
    readonly received: number;
    /** How many there are, once the API has said. */
    readonly size: number | null;
    /** What became of it, once it has ended. */
    readonly message: string | null;
    /** When it may be asked for again, in ms since the epoch, after a rate limit refused it. */
    readonly retryAt: number | null;
}

/** Where an export is written. Until `keep`, nothing there can be taken for one. */
export interface ExportTarget {
    /** The name the user chose for the file, or `null` when the browser saves it under the export's own. */
    readonly name: string | null;
    write(chunk: Uint8Array<ArrayBuffer>): Promise<void>;
    /** Makes what was written the finished file. */
    keep(fileName: string): Promise<void>;
    /** Throws away what was written. Answers `false` when an empty file may still be there. */
    discard(): Promise<boolean>;
}

/** The part of a `FileSystemFileHandle` that an export uses. TypeScript's own type lacks `remove`. */
export interface SaveFileHandle {
    readonly name: string;
    getFile(): Promise<{ readonly size: number }>;
    createWritable(): Promise<{
        write(chunk: Uint8Array<ArrayBuffer>): Promise<void>;
        close(): Promise<void>;
        abort(): Promise<void>;
    }>;
    /** Deletes the file. Only Chromium browsers have it, as they do the picker. */
    remove?(): Promise<void>;
}

/** The browser's `showSaveFilePicker`, where it has one. */
export type SaveFilePicker = (options: {
    readonly suggestedName: string;
    readonly startIn: 'downloads';
    readonly types: ReadonlyArray<{ readonly description: string; readonly accept: Record<string, readonly string[]> }>;
}) => Promise<SaveFileHandle>;

const browserPicker = () => (globalThis as { showSaveFilePicker?: SaveFilePicker }).showSaveFilePicker;

/**
 * Asks where to save an export, and answers the place, or `null` when the user closed the picker. Call it straight from
 * a click, which is the only time a browser opens the picker. A browser without one gathers the export as a blob, and
 * downloads it once it is whole.
 */
export async function chooseExportTarget(
    suggestedName: string,
    picker: SaveFilePicker | undefined = browserPicker(),
    save: (file: SavedFile) => void = saveFile,
): Promise<ExportTarget | null> {
    if (!picker) return blobTarget(save);
    let handle: SaveFileHandle;
    try {
        handle = await picker({
            suggestedName,
            startIn: 'downloads',
            types: [{ description: 'Zip file', accept: { 'application/zip': ['.zip'] } }],
        });
    } catch (error) {
        if (isAbort(error)) return null;
        // A browser that has a picker but won't show it, as an administrator can choose.
        return blobTarget(save);
    }
    return fileTarget(handle);
}

/** The browser won't write to the place the user chose. */
class PlaceError extends Error {
    /** Whether choosing the place may have left an empty file there. */
    readonly leftEmpty: boolean;

    constructor(leftEmpty: boolean, cause: unknown) {
        super('The chosen place could not be written to', { cause });
        this.leftEmpty = leftEmpty;
    }
}

/** The file the user chose. The browser writes to a file beside it, which takes its place only when it is closed. */
async function fileTarget(handle: SaveFileHandle): Promise<ExportTarget> {
    // Choosing a file creates it, or empties the one that was there. One that isn't empty isn't this export's to delete.
    const removeEmpty = async (): Promise<boolean> => {
        try {
            if ((await handle.getFile()).size > 0) return true;
            if (!handle.remove) return false;
            await handle.remove();
            return true;
        } catch (error) {
            // Gone already, or not to be deleted.
            return error instanceof DOMException && error.name === 'NotFoundError';
        }
    };

    let file: Awaited<ReturnType<SaveFileHandle['createWritable']>>;
    try {
        file = await handle.createWritable();
    } catch (error) {
        throw new PlaceError(!(await removeEmpty()), error);
    }
    return {
        name: handle.name,
        write: (chunk) => file.write(chunk),
        keep: () => file.close(),
        discard: async () => {
            // Rejects when a failed write has already given the file up.
            await file.abort().catch(() => {});
            return removeEmpty();
        },
    };
}

/** Gathers an export in the browser's memory, or wherever it keeps a large blob, and then hands it over as a download. */
function blobTarget(save: (file: SavedFile) => void): ExportTarget {
    const { readable, writable } = new TransformStream<Uint8Array<ArrayBuffer>, Uint8Array<ArrayBuffer>>();
    const writer = writable.getWriter();
    const gathered = new Response(readable).blob();
    // Handled in `keep`; an export that is discarded never gets there.
    gathered.catch(() => {});
    return {
        name: null,
        write: (chunk) => writer.write(chunk),
        keep: async (fileName) => {
            await writer.close();
            // As bytes, whatever is in it, so that no browser shows it as a page.
            save({ body: new Blob([await gathered], { type: 'application/octet-stream' }), fileName });
        },
        discard: async () => {
            await writer.abort().catch(() => {});
            return true;
        },
    };
}

export interface FileExporterOptions {
    readonly api: ApiClient;
    /** Asks where to save the export. Defaults to `chooseExportTarget`. */
    readonly choose?: (suggestedName: string) => Promise<ExportTarget | null>;
    /** The clock, in ms since the epoch. */
    readonly now?: () => number;
    readonly timers?: Timers;
}

type Listener = (state: FilesExport) => void;

const idle: FilesExport = { phase: 'idle', received: 0, size: null, message: null, retryAt: null };

/** A zip of 1 GB comes in tens of thousands of pieces, and nobody can read that many numbers. */
const progressEveryMs = 100;

/**
 * How long an export may go without a byte before it counts as broken off: a connection can be lost without a word. The
 * API gives up one that nobody reads after as long, so by then the user's one place there is free again.
 */
const exportIdleTimeoutMs = 2 * 60_000;

/** Writing or keeping the file failed, as opposed to getting it. */
class SaveError extends Error {}

/**
 * Exports the user's files as one zip, to a place the user chooses. It follows Svelte's store contract, and never throws
 * or rejects.
 *
 * An export is whole or it is nothing: one that is stopped, breaks off or can't be written is thrown away. It is never
 * started again by itself, only by another `start`.
 */
export class FileExporter {
    readonly #api: ApiClient;
    readonly #choose: (suggestedName: string) => Promise<ExportTarget | null>;
    readonly #now: () => number;
    readonly #timers: Timers;
    readonly #listeners = new Set<Listener>();
    #running: AbortController | null = null;
    #state = idle;

    constructor(options: FileExporterOptions) {
        this.#api = options.api;
        this.#choose = options.choose ?? ((suggestedName) => chooseExportTarget(suggestedName));
        this.#now = options.now ?? Date.now;
        this.#timers = options.timers ?? globalTimers;
    }

    get state(): FilesExport {
        return this.#state;
    }

    subscribe(listener: Listener): () => void {
        this.#listeners.add(listener);
        listener(this.#state);
        return () => {
            this.#listeners.delete(listener);
        };
    }

    /** Whether leaving the page now would stop an export. */
    get busy(): boolean {
        return this.#running !== null;
    }

    /** Asks for a place and exports the files to it, unless an export is running. Call it straight from a click. */
    async start(): Promise<void> {
        if (this.#running) return;
        const { signal } = (this.#running = new AbortController());
        this.#set({ ...idle, phase: 'starting' });
        let end: FilesExport;
        try {
            const target = await this.#choose(defaultFilesExportName(new Date(this.#now())));
            end = target ? await this.#exportTo(target, signal) : idle;
        } catch (error) {
            end = failed('Your browser couldn’t save the export there. Start again, and choose another place.');
            if (error instanceof PlaceError && error.leftEmpty) end = withEmptyFile(end);
        }
        this.#running = null;
        this.#set(end);
    }

    /**
     * Stops the export, as when the user cancels it, deletes the account or signs out. Once all of the zip has arrived
     * there is nothing left to stop, and it is kept.
     */
    stop(): void {
        if (!this.#running || this.#state.phase === 'finishing' || this.#running.signal.aborted) return;
        this.#running.abort();
        this.#set({ ...this.#state, phase: 'stopping' });
    }

    /** Exports to a target, and throws away what is there unless it is the whole zip. */
    async #exportTo(target: ExportTarget, signal: AbortSignal): Promise<FilesExport> {
        let end: FilesExport;
        try {
            end = await this.#receive(target, signal);
        } catch (error) {
            // By the signal, not the error: a browser that refuses to keep a file can say so with an AbortError.
            end = signal.aborted ? { ...idle, phase: 'stopped', message: 'The export was stopped, and nothing was saved.' } : this.#failure(error);
        }
        if (end.phase === 'saved' || (await target.discard())) return end;
        return withEmptyFile(end);
    }

    async #receive(target: ExportTarget, signal: AbortSignal): Promise<FilesExport> {
        // Stopped while the picker was open.
        signal.throwIfAborted();
        const answer = await this.#api.exportFiles(signal);
        if (answer.kind === 'none') return { ...idle, phase: 'empty', message: 'You have no files to export.' };
        if (answer.kind === 'running')
            return failed(
                'Your files are being exported already, in another tab or on another device. Start again once that is done. An export that lost its connection can take two minutes to end.',
            );

        const { body, size, fileName } = answer;
        const reader = body.getReader();
        let received = 0;
        let shownAt = this.#now();
        this.#set({ ...idle, phase: 'receiving', size });
        try {
            for (;;) {
                // Cancelling ends the read as the end of the body would, short of its size.
                const silence = this.#timers.setTimeout(() => void reader.cancel().catch(() => {}), exportIdleTimeoutMs);
                const { done, value } = await reader.read().finally(() => this.#timers.clearTimeout(silence));
                signal.throwIfAborted();
                if (done) break;
                await saving(target.write(value));
                received += value.byteLength;
                if (signal.aborted || this.#now() - shownAt < progressEveryMs) continue;
                shownAt = this.#now();
                this.#set({ ...idle, phase: 'receiving', received, size });
            }
        } finally {
            // When it was the writing that failed, the API is still sending, and lets the user have only one export.
            reader.cancel().catch(() => {});
        }
        if (received !== size) throw new ApiError(0, null, 'The export broke off');

        this.#set({ ...idle, phase: 'finishing', received, size });
        await saving(target.keep(fileName));
        const message = target.name === null ? `Your browser is saving “${fileName}” (${formatSize(size)}).` : `Saved as “${target.name}” (${formatSize(size)}).`;
        return { ...idle, phase: 'saved', received, size, message };
    }

    #failure(error: unknown): FilesExport {
        const { phase, size } = this.#state;
        if (error instanceof SaveError)
            return failed(
                `Your browser couldn’t save the export, which is ${formatSize(size ?? 0)}. Check that there’s room for it and that you can save there, then start again.`,
            );
        if (phase === 'receiving')
            return failed(
                'The export broke off, so nothing was saved. The connection was lost, or one of your files was deleted meanwhile. Start again to export the files you have now.',
            );
        const { retryAfterMs, isUnauthorized } = toApiError(error);
        if (retryAfterMs !== null) return { ...failed(sendLimitMessage(retryAfterMs)), retryAt: this.#now() + retryAfterMs };
        if (isUnauthorized) return failed('Passel refused your sign-in. Sign in again to export your files.');
        return failed('Couldn’t get your files from Passel. Check your connection, then start again.');
    }

    #set(state: FilesExport): void {
        this.#state = state;
        for (const listener of [...this.#listeners]) listener(state);
    }
}

const failed = (message: string): FilesExport => ({ ...idle, phase: 'failed', message });

/** An end that also says that the empty file, which choosing a place makes, may still be there. */
const withEmptyFile = (end: FilesExport): FilesExport => ({
    ...end,
    message: `${end.message} An empty file may be left where you chose to save it.`,
});

async function saving(step: Promise<void>): Promise<void> {
    try {
        await step;
    } catch (error) {
        throw new SaveError('The export could not be saved', { cause: error });
    }
}
