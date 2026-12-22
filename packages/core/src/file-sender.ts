import {
    ApiError,
    fileTooLargeProblemType,
    sendLimitMessage,
    serverStorageFullProblemType,
    storageFullProblemType,
    toApiError,
    tooManyItemsProblemType,
    type ApiClient,
} from './api.ts';
import type { FeedStore } from './feed.ts';
import { formatSize, maxFileSize, uploadName } from './files.ts';
import { globalTimers, isAbort, type Timers } from './timing.ts';

/**
 * - `waiting`: its turn hasn't come. Files upload one at a time, and none starts while a rate limit pauses uploads or
 *   sends. One that had just uploaded when sends were paused waits too, and is sent afterwards.
 * - `uploading`: its bytes are going.
 * - `sending`: the API has the bytes, and the send that puts the file in the feed is under way.
 * - `failed`: it stopped, and `message` says why.
 */
export type FileSendPhase = 'waiting' | 'uploading' | 'sending' | 'failed';

/** One file on its way. It leaves the list once it is sent or cancelled. */
export interface FileSend {
    /** Its own number, for this page only. */
    readonly id: number;
    readonly name: string;
    /** In bytes. */
    readonly size: number;
    readonly phase: FileSendPhase;
    /** How many of its bytes have gone. */
    readonly uploaded: number;
    /** Why it failed, for people; `null` unless it did. */
    readonly message: string | null;
    /**
     * What `retry` would do after a failure: `upload` starts again from the beginning, `send` repeats only the send,
     * as the upload is still there. `null` when trying again can't help.
     */
    readonly retry: 'upload' | 'send' | null;
}

export interface FileSenderState {
    /** The files on their way, in the order they were added. */
    readonly sends: readonly FileSend[];
    /** After an upload was refused with 429, when one may work again, in ms since the epoch; `null` otherwise. */
    readonly uploadsPausedUntil: number | null;
    /** The file sent last, to announce it; `null` until one is. */
    readonly lastSent: { readonly id: number; readonly name: string } | null;
}

export interface FileSenderOptions {
    readonly api: ApiClient;
    /** The feed the files join. */
    readonly feed: FeedStore;
    readonly timers?: Timers;
    /** The clock, in ms since the epoch. */
    readonly now?: () => number;
}

/**
 * How long after an upload its send may still be repeated for certain. The API keeps an upload for an hour; five
 * minutes less allows for a slow response.
 */
export const uploadKeptMs = 55 * 60_000;

interface Job {
    readonly id: number;
    readonly file: Blob;
    readonly name: string;
    phase: FileSendPhase;
    uploaded: number;
    message: string | null;
    retry: 'upload' | 'send' | null;
    /** The finished upload, and when its answer came. */
    upload: { readonly id: string; readonly at: number } | null;
    /** A send of the upload got no answer that says whether it was stored. */
    mayHaveArrived: boolean;
    /** The feed's files of this name and size that say nothing about this one's send: there before it, or checked since. */
    before: ReadonlySet<string>;
    /** Its last upload broke off, which the API may count towards the user's storage for two minutes more. */
    brokeOff: boolean;
    controller: AbortController | null;
}

type Listener = (state: FileSenderState) => void;

/**
 * Sends files: uploads each, then sends it through the feed's store, so it joins the feed like a note
 * (docs/api/README.md, "Files"). Files upload one at a time, in order.
 *
 * A failed upload can be started again from the beginning. A failed send can be repeated without uploading again, and
 * never makes a copy, because the API sends an upload only once: when a send's answer was lost and the next one is told
 * that the upload is gone, the first had arrived. Both are the user's to start, with one exception: when a send's
 * answer was lost and a file like it turns up in the feed, the send is repeated once to learn whether that is this one.
 *
 * It follows Svelte's store contract, as `FeedStore` does, and it never throws or rejects: a file's name must not
 * reach an error report.
 */
export class FileSender {
    readonly #api: ApiClient;
    readonly #feed: FeedStore;
    readonly #timers: Timers;
    readonly #now: () => number;
    readonly #listeners = new Set<Listener>();
    #jobs: Job[] = [];
    /** The file whose bytes are going. */
    #uploading: Job | null = null;
    #nextId = 1;
    #pauseTimer: unknown = undefined;
    /** Stops watching the feed. */
    #unwatch: (() => void) | null = null;
    #state: FileSenderState = { sends: [], uploadsPausedUntil: null, lastSent: null };

    constructor(options: FileSenderOptions) {
        this.#api = options.api;
        this.#feed = options.feed;
        this.#timers = options.timers ?? globalTimers;
        this.#now = options.now ?? Date.now;
    }

    get state(): FileSenderState {
        return this.#state;
    }

    subscribe(listener: Listener): () => void {
        this.#listeners.add(listener);
        listener(this.#state);
        return () => {
            this.#listeners.delete(listener);
        };
    }

    /** Whether leaving the page now would stop a file. */
    get busy(): boolean {
        return this.#jobs.some((job) => job.phase !== 'failed');
    }

    /** Adds files to send, in order. One over the largest size fails at once, and is never uploaded. */
    add(files: Iterable<File>): void {
        for (const file of files) {
            const tooLarge = file.size > maxFileSize;
            this.#jobs.push({
                id: this.#nextId++,
                file,
                name: uploadName(file.name),
                phase: tooLarge ? 'failed' : 'waiting',
                uploaded: 0,
                message: tooLarge ? tooLargeMessage : null,
                retry: null,
                upload: null,
                mayHaveArrived: false,
                before: new Set(),
                brokeOff: false,
                controller: null,
            });
        }
        this.#publish();
        this.#goOn();
    }

    /** Tries a failed file again: the send alone while its upload waits, otherwise from the beginning. */
    retry(id: number): void {
        const job = this.#jobs.find((j) => j.id === id);
        if (job?.phase !== 'failed' || job.retry === null) return;
        if (job.retry === 'send' && job.upload) {
            void this.#send(job, job.upload);
            return;
        }
        this.#set(job, { phase: 'waiting', uploaded: 0, message: null, retry: null, upload: null });
        this.#goOn();
    }

    /** Takes a file off the list, and stops its upload. A send already under way can't be called back. */
    cancel(id: number): void {
        const job = this.#jobs.find((j) => j.id === id);
        if (!job || job.phase === 'sending') return;
        this.#remove(job);
        job.controller?.abort();
    }

    /** Stops every upload and empties the list, as when the user signs out. */
    stop(): void {
        const jobs = this.#jobs;
        this.#jobs = [];
        for (const job of jobs) job.controller?.abort();
        this.#timers.clearTimeout(this.#pauseTimer);
        this.#watchFeed();
        this.#state = { ...this.#state, uploadsPausedUntil: null };
        this.#publish();
    }

    /** By the clock, as the feed's own check is: the timer that ends a pause can be late, as after a laptop slept. */
    get #sendsPaused(): boolean {
        const until = this.#feed.state.sendsPausedUntil;
        return until !== null && this.#now() < until;
    }

    /** Starts what can start: the send of a file that a pause held back, and the next upload. */
    #goOn(): void {
        // While sends are paused, an upload would only end in a send that is refused.
        if (!this.#sendsPaused) {
            for (const job of [...this.#jobs]) if (job.phase === 'waiting' && job.upload) void this.#send(job, job.upload);
            this.#uploadNext();
        }
        this.#watchFeed();
    }

    #uploadNext(): void {
        if (this.#uploading || this.#state.uploadsPausedUntil !== null) return;
        const job = this.#jobs.find((j) => j.phase === 'waiting' && !j.upload);
        if (!job) return;
        this.#uploading = job;
        void this.#upload(job).then((upload) => {
            this.#uploading = null;
            // The next upload needn't wait for this file's send.
            if (upload && !this.#sendsPaused) void this.#send(job, upload);
            else if (upload) this.#set(job, { phase: 'waiting', uploaded: job.file.size });
            this.#goOn();
        });
    }

    /** Uploads a file, and answers the upload, or `null` when it failed or was cancelled. */
    async #upload(job: Job): Promise<Job['upload']> {
        const controller = new AbortController();
        job.controller = controller;
        this.#set(job, { phase: 'uploading', uploaded: 0 });
        try {
            const { id } = await this.#api.uploadFile(job.file, {
                signal: controller.signal,
                onProgress: (bytes) => this.#set(job, { uploaded: Math.min(bytes, job.file.size) }),
            });
            job.upload = { id, at: this.#now() };
            job.brokeOff = false;
            return this.#jobs.includes(job) ? job.upload : null;
        } catch (error) {
            if (isAbort(error) || !this.#jobs.includes(job)) return null;
            const apiError = toApiError(error);
            if (apiError.retryAfterMs !== null) this.#pauseUploads(apiError.retryAfterMs);
            const failure =
                apiError.status === 0 && !(await isReadable(job.file)) ? unreadable : uploadFailure(apiError, job.brokeOff);
            job.brokeOff = apiError.status === 0;
            this.#fail(job, failure);
            return null;
        } finally {
            job.controller = null;
        }
    }

    async #send(job: Job, upload: NonNullable<Job['upload']>): Promise<void> {
        if (!job.mayHaveArrived) job.before = new Set(this.#lookalikes(job));
        this.#set(job, { phase: 'sending', uploaded: job.file.size, message: null, retry: null });
        const result = await this.#feed.send({ kind: 'file', uploadId: upload.id, name: job.name });
        if (!this.#jobs.includes(job)) return;
        if (result.ok) {
            this.#sent(job);
            return;
        }

        const { error } = result;
        if (error.status === 400 && error.problem?.errors?.uploadId) {
            this.#uploadGone(job, upload);
            return;
        }
        if (error.outcomeUnknown) job.mayHaveArrived = true;
        this.#fail(job, sendFailure(error));
        this.#watchFeed();
        // It may have arrived on the stream already, before its send was known to have failed.
        this.#findArrived();
    }

    /** The API has no such upload waiting: it was sent before, or it is older than an hour. */
    #uploadGone(job: Job, upload: NonNullable<Job['upload']>): void {
        // An earlier send got no answer. Within the hour, only that send can have used the upload up.
        if (job.mayHaveArrived && this.#now() - upload.at < uploadKeptMs) {
            this.#sent(job);
            return;
        }
        const message = job.mayHaveArrived
            ? 'It may have arrived already, so look for it in the feed before you send it again.'
            : 'Passel keeps an upload for an hour, and this one is gone. Start it again.';
        job.upload = null;
        job.mayHaveArrived = false;
        this.#fail(job, { message, retry: 'upload' });
    }

    /** The feed's files with this one's name and size: an item doesn't say which upload it came from. */
    #lookalikes(job: Job): string[] {
        return this.#feed.state.items
            .filter((item) => item.kind === 'file' && item.name === job.name && item.size === job.file.size)
            .map((item) => item.id);
    }

    /**
     * Repeats a send that got no answer once a file like it turns up in the feed. That file may be another device's,
     * so only the API can say: it refuses the upload if it was sent, and sends it if it wasn't. Each file in the feed
     * is asked about once.
     */
    #findArrived(): void {
        if (this.#sendsPaused) return;
        for (const job of [...this.#jobs]) {
            const { upload } = job;
            if (job.phase !== 'failed' || !job.mayHaveArrived || !upload || this.#now() - upload.at >= uploadKeptMs) continue;
            const found = this.#lookalikes(job).filter((id) => !job.before.has(id));
            if (found.length === 0) continue;
            job.before = new Set([...job.before, ...found]);
            void this.#send(job, upload);
        }
    }

    /** Watches the feed while a file's send has no answer, or a file waits, which may be for sends to work again. */
    #watchFeed(): void {
        const needed = this.#jobs.some((job) => job.mayHaveArrived || job.phase === 'waiting');
        if (needed && !this.#unwatch) {
            // The feed calls at once, before there is an `#unwatch`; those who watch have looked at it themselves.
            let subscribed = false;
            this.#unwatch = this.#feed.subscribe(() => {
                if (!subscribed) return;
                this.#findArrived();
                this.#goOn();
            });
            subscribed = true;
        } else if (!needed) {
            this.#unwatch?.();
            this.#unwatch = null;
        }
    }

    #sent(job: Job): void {
        this.#state = { ...this.#state, lastSent: { id: job.id, name: job.name } };
        this.#remove(job);
    }

    #remove(job: Job): void {
        this.#jobs = this.#jobs.filter((j) => j !== job);
        this.#watchFeed();
        this.#publish();
    }

    #fail(job: Job, failure: Failure): void {
        this.#set(job, { phase: 'failed', ...failure });
    }

    /** As `FeedStore` pauses sends: nothing is uploaded until the limit lets it through. */
    #pauseUploads(ms: number): void {
        this.#timers.clearTimeout(this.#pauseTimer);
        this.#pauseTimer = this.#timers.setTimeout(() => {
            this.#state = { ...this.#state, uploadsPausedUntil: null };
            this.#publish();
            this.#goOn();
        }, ms);
        this.#state = { ...this.#state, uploadsPausedUntil: this.#now() + ms };
    }

    #set(job: Job, change: Partial<Job>): void {
        Object.assign(job, change);
        if (this.#jobs.includes(job)) this.#publish();
    }

    #publish(): void {
        const sends = this.#jobs.map(({ id, file, name, phase, uploaded, message, retry }) => ({
            id,
            name,
            size: file.size,
            phase,
            uploaded,
            message,
            retry,
        }));
        this.#state = { ...this.#state, sends };
        for (const listener of [...this.#listeners]) listener(this.#state);
    }
}

type Failure = Pick<FileSend, 'message' | 'retry'>;

const tooLargeMessage = `It’s too large. A file can be at most ${formatSize(maxFileSize)}.`;

const unreadable: Failure = { message: 'This device couldn’t read it. It may have moved or changed, so choose it again.', retry: null };

function uploadFailure(error: ApiError, brokeOff: boolean): Failure {
    const type = error.problem?.type;
    if (error.status === 413 || type === fileTooLargeProblemType) return { message: tooLargeMessage, retry: null };
    if (type === storageFullProblemType) {
        const message = brokeOff
            ? 'It doesn’t fit in your 1 GB of storage. The upload that broke off can count for two more minutes, so wait or delete files you don’t need, then try again.'
            : 'Your files fill your 1 GB of storage, so this one doesn’t fit. Delete files you don’t need, then try again.';
        return { message, retry: 'upload' };
    }
    // The API's own words, which have the limit in them.
    if (type === tooManyItemsProblemType) return { message: error.message, retry: 'upload' };
    if (type === serverStorageFullProblemType)
        return { message: 'Passel’s server is short of space. Notes and links still work. Try this file again later.', retry: 'upload' };
    if (error.retryAfterMs !== null) return { message: sendLimitMessage(error.retryAfterMs), retry: 'upload' };
    if (error.isUnauthorized) return { message: 'Passel refused your sign-in.', retry: null };
    return { message: 'The upload stopped before it finished. Check your connection, then start it again.', retry: 'upload' };
}

function sendFailure(error: ApiError): Failure {
    if (error.retryAfterMs !== null) return { message: sendLimitMessage(error.retryAfterMs), retry: 'send' };
    if (error.outcomeUnknown)
        return { message: 'It’s uploaded, but Passel didn’t answer, so it may have arrived. Trying again never sends it twice.', retry: 'send' };
    if (error.isUnauthorized) return { message: 'Passel refused your sign-in.', retry: null };
    return { message: `It’s uploaded, but Passel couldn’t send it: ${error.message}`, retry: 'send' };
}

/** Whether a file can still be read: not once it was moved or changed since it was chosen, and never for a folder. */
async function isReadable(file: Blob): Promise<boolean> {
    try {
        await file.slice(0, 1).arrayBuffer();
        return true;
    } catch {
        return false;
    }
}
