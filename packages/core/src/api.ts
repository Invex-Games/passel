import type { SavedFile } from './files.ts';
import { abortError, globalTimers, isAbort, retryAfterMs, sleep, type Timers } from './timing.ts';
import {
    parseDevice,
    parseDeviceList,
    parseItem,
    parseItemPage,
    parseProblem,
    parseUpload,
    parseUser,
    type Device,
    type DeviceDescription,
    type Item,
    type ItemPage,
    type Problem,
    type SendItemRequest,
    type Upload,
    type User,
} from './types.ts';
import { fetchUpload, xhrUpload, type UploadTransport } from './upload.ts';

/** The problem `type` of the signup cap's 403: Passel has room for no more accounts. */
export const fullProblemType = 'https://passel.link/problems/full';

/** The problem `type` of an upload's 413: the file is over 100 MB. */
export const fileTooLargeProblemType = 'https://passel.link/problems/file-too-large';

/** The problem `type` of an upload's 409: the user's files would add up to more than 1 GB. */
export const storageFullProblemType = 'https://passel.link/problems/storage-full';

/** The problem `type` of a send's or an upload's 409: the user has as many items as they may keep. Deleting one makes room. */
export const tooManyItemsProblemType = 'https://passel.link/problems/too-many-items';

/** The problem `type` of an upload's 507: the server's disk is short of space, which nothing the user does helps. */
export const serverStorageFullProblemType = 'https://passel.link/problems/server-storage-full';

/**
 * Where the `Authorization` header comes from. The development scheme has a fixed header and nothing to refresh;
 * an `AuthSession` supplies Passel's access tokens and refreshes them.
 */
export interface Credentials {
    /** The header for the next request. Rejects with a 401 `ApiError` when there is no sign-in. */
    authorization(signal?: AbortSignal): Promise<string>;
    /**
     * Called after a request with `rejected` got a 401. Answers the header to retry that request with, once, or
     * `null` when the sign-in is gone and the 401 stands.
     */
    refreshAfter(rejected: string, signal?: AbortSignal): Promise<string | null>;
    /**
     * Called when the header `refreshAfter` answered was refused too: the sign-in is gone, so the credentials can
     * forget it rather than look signed in while every request fails.
     */
    rejected?(authorization: string): Promise<void>;
}

/** The development scheme, `Authorization: Dev <user>`, which only an API in Development accepts. */
export function devCredentials(user: string = defaultDevUser): Credentials {
    const header = `Dev ${user}`;
    return {
        authorization: () => Promise.resolve(header),
        refreshAfter: () => Promise.resolve(null),
    };
}

/** The development user every client signs in as when nothing else is configured. */
export const defaultDevUser = 'dev';

const devUserPattern = /^[A-Za-z0-9._-]{1,64}$/;

/** Whether a name is a valid development user name: 1 to 64 of `A-Z`, `a-z`, `0-9`, `.`, `_` and `-`. */
export function isValidDevUser(name: string): boolean {
    return devUserPattern.test(name);
}

export interface ApiClientOptions {
    /**
     * The API's origin, such as `http://localhost:5080`, with no trailing `/api`. Empty (the default) calls the
     * relative `/api/...` paths, which is what the web app does: it shares the API's origin.
     */
    readonly baseUrl?: string;
    /**
     * The development user to sign in as (`Authorization: Dev <user>`). Defaults to `dev`. Ignored when
     * `credentials` is given.
     */
    readonly user?: string;
    /** Where the `Authorization` header comes from, such as an `AuthSession`. Defaults to the development scheme. */
    readonly credentials?: Credentials;
    /** The `fetch` to call. Defaults to the global one. */
    readonly fetch?: typeof globalThis.fetch;
    /**
     * How files are uploaded. Defaults to XMLHttpRequest, for its progress, and to `fetch` where there is none or when
     * `fetch` is given.
     */
    readonly upload?: UploadTransport;
    readonly timers?: Timers;
    /** A source of randomness in [0, 1), for the jitter on retries. */
    readonly random?: () => number;
    /** The waits in ms before each retry of a `GET`, `PUT` or `DELETE`. Its length is the number of retries. */
    readonly retryDelays?: readonly number[];
}

/**
 * A request that failed. `status` is the HTTP status, or 0 when there was no response at all. A send that fails
 * with 0 or a 5xx may still have been stored.
 */
export class ApiError extends Error {
    readonly status: number;
    readonly problem: Problem | null;
    /**
     * For a 429, how long to wait before trying again, in ms: the response's `Retry-After`, at least a second, or a
     * minute when it had none that could be read. `null` for any other status.
     */
    readonly retryAfterMs: number | null;

    constructor(status: number, problem: Problem | null, message?: string, retryAfterMs?: number) {
        super(message ?? problem?.detail ?? problem?.title ?? (status === 0 ? 'No response from Passel' : `HTTP ${status}`));
        this.name = 'ApiError';
        this.status = status;
        this.problem = problem;
        this.retryAfterMs = status === 429 ? Math.max(1000, retryAfterMs ?? 60_000) : null;
    }

    /**
     * The API refused the request for coming too often (429): it changed nothing, and the same request may work
     * after `retryAfterMs`. It is not a refusal of the credentials, and a send that gets one wasn't stored.
     */
    get isRateLimited(): boolean {
        return this.status === 429;
    }

    /** The credentials were refused: the user is signed out. */
    get isUnauthorized(): boolean {
        return this.status === 401;
    }

    /** A sign-in that would have created an account past the signup cap: show the "Passel is full" page. */
    get isFull(): boolean {
        return this.status === 403 && this.problem?.type === fullProblemType;
    }

    /**
     * Whether the request may have taken effect anyway: no response, a server fault, or a success whose body
     * couldn't be read. A send that fails this way may have been stored.
     */
    get outcomeUnknown(): boolean {
        return this.isTransient || (this.status >= 200 && this.status < 300);
    }

    /** No response, or a server fault: trying again may work. */
    get isTransient(): boolean {
        return this.status === 0 || this.status >= 500;
    }
}

interface RequestOptions {
    readonly method?: 'GET' | 'POST' | 'PUT' | 'DELETE';
    readonly body?: unknown;
    /** A file to send as the body, as its bytes are, with the upload transport. */
    readonly file?: Blob;
    /** Called as `file` goes, with the bytes sent so far. */
    readonly onProgress?: (bytes: number) => void;
    readonly headers?: Record<string, string>;
    readonly signal?: AbortSignal;
    /** Called after each request is sent, with its status, or 0 when it got no response. */
    readonly onSent?: (status: number) => void;
    /** Whether a 401 stands as it is, with no refresh and no retry: a deletion's, once the account may be gone. */
    readonly keep401?: () => boolean;
}

/**
 * The Passel API, as docs/api describes it. `GET`, `PUT` and `DELETE` are retried with backoff after a 5xx or no
 * response; a send never is, because it isn't idempotent yet. A request that gets a 401 is retried once with
 * refreshed credentials, when the credentials can refresh: the API refused it without acting on it.
 */
export class ApiClient {
    readonly baseUrl: string;
    readonly user: string;
    readonly #credentials: Credentials;
    readonly #fetch: typeof globalThis.fetch;
    readonly #upload: UploadTransport;
    readonly #timers: Timers;
    readonly #random: () => number;
    readonly #retryDelays: readonly number[];

    constructor(options: ApiClientOptions = {}) {
        this.baseUrl = trimTrailingSlashes(options.baseUrl ?? '');
        this.user = options.user ?? defaultDevUser;
        this.#credentials = options.credentials ?? devCredentials(this.user);
        const f = options.fetch ?? globalThis.fetch;
        // Called unbound, the browser's fetch throws "Illegal invocation".
        this.#fetch = (input, init) => f(input, init);
        const noXhr = options.fetch !== undefined || typeof XMLHttpRequest === 'undefined';
        this.#upload = options.upload ?? (noXhr ? fetchUpload(this.#fetch) : xhrUpload);
        this.#timers = options.timers ?? globalTimers;
        this.#random = options.random ?? Math.random;
        this.#retryDelays = options.retryDelays ?? [500, 1500, 4000];
    }

    url(path: string): string {
        return `${this.baseUrl}${path}`;
    }

    async me(signal?: AbortSignal): Promise<User> {
        return parseUser(await this.#json('/api/me', { signal }));
    }

    /**
     * Deletes the signed-in user's account, at once and for good, with everything in it. `userId` is the account
     * the user confirmed deleting, as `me()` or the sign-in answered it: if the credentials are another account's,
     * the API deletes nothing and answers 400. Retried like any `DELETE`; once a `DELETE` was sent and got no
     * response or a 5xx, so it may have deleted the account, a later 401 counts as done, because the account and its
     * tokens are gone. A refresh that failed before any `DELETE` was sent doesn't count. That 401 isn't refreshed:
     * the refresh would fail too, and the credentials are the caller's to forget.
     */
    async deleteAccount(userId: string, signal?: AbortSignal): Promise<void> {
        let reached = false;
        const options: RequestOptions = {
            method: 'DELETE',
            body: { userId },
            signal,
            onSent: (status) => {
                if (status === 0 || status >= 500) reached = true;
            },
            keep401: () => reached,
        };
        for (let attempt = 0; ; attempt++) {
            try {
                const response = await this.#once('/api/me', options);
                await response.body?.cancel().catch(() => {});
                return;
            } catch (error) {
                if (!(error instanceof ApiError)) throw error;
                if (reached && error.isUnauthorized) return;
                if (!error.isTransient || attempt >= this.#retryDelays.length) throw error;
                const delay = this.#retryDelays[attempt]!;
                await sleep(delay + delay * 0.5 * this.#random(), this.#timers, options.signal);
            }
        }
    }

    /**
     * The signed-in user's export: every item, newest first, as the JSON document the API wrote, to save as a file
     * named `fileName`. The file name is the API's `Content-Disposition`, or `passel-export-<UTC date>.json`.
     */
    async exportAccount(signal?: AbortSignal): Promise<AccountExport> {
        const response = await this.#send('/api/me/export', { signal });
        let body: Blob;
        try {
            body = await response.blob();
        } catch (error) {
            if (isAbort(error)) throw error;
            throw new ApiError(response.status, null, 'Passel sent a response that could not be read');
        }
        const fileName = attachmentFileName(response.headers.get('Content-Disposition')) ?? defaultExportFileName(new Date());
        return { body: new Blob([body], { type: 'application/json' }), fileName };
    }

    /**
     * Starts the export of the signed-in user's files: one zip of them all, up to a little over 1 GB, which the caller
     * reads as it arrives. Asked once, and never repeated: an export that breaks off starts again from the beginning,
     * when the user asks for it. The access token is checked, and refreshed when it is close to its end, before the
     * export starts and not again.
     */
    async exportFiles(signal?: AbortSignal): Promise<FilesExportAnswer> {
        let status = 0;
        let response: Response;
        try {
            response = await this.#once('/api/me/export/files', { signal, onSent: (sent) => (status = sent) });
        } catch (error) {
            // The export's own 429, rather than one that a refresh of the access token got.
            if (status === 429 && error instanceof ApiError) return { kind: 'running' };
            throw error;
        }
        if (response.status === 204) return { kind: 'none' };
        const size = /^\d+$/.exec(response.headers.get('Content-Length') ?? '');
        if (!response.body || !size) {
            // Without its length, nothing would tell a whole zip from part of one.
            await response.body?.cancel().catch(() => {});
            throw new ApiError(response.status, null, 'Passel sent a response that could not be read');
        }
        return {
            kind: 'zip',
            body: response.body,
            size: Number(size[0]),
            fileName: attachmentFileName(response.headers.get('Content-Disposition'), filesExportNamePattern) ?? defaultFilesExportName(new Date()),
        };
    }

    /** One page of the feed, newest first. Pass the previous page's `nextCursor` for the next, older one. */
    async listItems(options: { cursor?: string | null; limit?: number; signal?: AbortSignal } = {}): Promise<ItemPage> {
        const query = new URLSearchParams();
        if (options.cursor) query.set('cursor', options.cursor);
        if (options.limit !== undefined) query.set('limit', String(options.limit));
        const search = query.size > 0 ? `?${query}` : '';
        return parseItemPage(await this.#json(`/api/items${search}`, { signal: options.signal }));
    }

    async getItem(id: string, signal?: AbortSignal): Promise<Item | undefined> {
        return parseItem(await this.#json(`/api/items/${encodeURIComponent(id)}`, { signal }));
    }

    /** Sends a note, a link or an uploaded file, once. Answers the stored item, or `undefined` if it is of a kind this client skips. */
    async sendItem(request: SendItemRequest, signal?: AbortSignal): Promise<Item | undefined> {
        return parseItem(await this.#json('/api/items', { method: 'POST', body: request, signal }));
    }

    /**
     * Uploads a file's bytes, once, for a send to name within the hour: a failed upload is the caller's to start
     * again. A refusal may arrive as no response at all (status 0), when
     * something between the client and the API closes the connection while the file is still going.
     */
    async uploadFile(file: Blob, options: TransferOptions = {}): Promise<Upload> {
        const body = await this.#json('/api/uploads', { method: 'POST', file, ...options });
        try {
            return parseUpload(body);
        } catch {
            throw new ApiError(201, null, 'Passel sent a response that could not be read');
        }
    }

    /**
     * Downloads a file's bytes, to save. They always come as `application/octet-stream`, whatever the file is, so that
     * no browser shows them as a page: an object URL made for them is on the client's own origin.
     */
    async downloadFile(id: string, { signal, onProgress }: TransferOptions = {}): Promise<Blob> {
        const response = await this.#send(`/api/items/${encodeURIComponent(id)}/file`, { signal });
        let body: Blob;
        try {
            const counted = onProgress && response.body ? new Response(response.body.pipeThrough(byteCounter(onProgress))) : response;
            body = await counted.blob();
        } catch (error) {
            if (signal?.aborted) throw abortError(signal);
            if (isAbort(error)) throw error;
            throw new ApiError(0, null, 'The download broke off');
        }
        return new Blob([body], { type: 'application/octet-stream' });
    }

    /**
     * An image file's small picture, a WebP, or a 404 when there is none. Asked once and never repeated, unlike other
     * `GET`s: `Thumbnails` decides when to ask again. Whatever the response says it is, the picture's type is
     * `image/webp`, so that no browser shows it as a page: an object URL made for it is on the client's own origin.
     */
    async thumbnail(id: string, signal?: AbortSignal): Promise<Blob> {
        const response = await this.#once(`/api/items/${encodeURIComponent(id)}/thumbnail`, { signal });
        let body: Blob;
        try {
            body = await response.blob();
        } catch (error) {
            if (signal?.aborted) throw abortError(signal);
            if (isAbort(error)) throw error;
            throw new ApiError(0, null, 'The thumbnail broke off');
        }
        return new Blob([body], { type: 'image/webp' });
    }

    /** Deletes an item. An item that is already gone (404) counts as deleted. */
    async deleteItem(id: string, signal?: AbortSignal): Promise<void> {
        try {
            await this.#send(`/api/items/${encodeURIComponent(id)}`, { method: 'DELETE', signal });
        } catch (error) {
            if (error instanceof ApiError && error.status === 404) return;
            throw error;
        }
    }

    /** The signed-in user's devices, most recently seen first, with this one marked `current`. */
    async listDevices(signal?: AbortSignal): Promise<Device[]> {
        return parseDeviceList(await this.#json('/api/devices', { signal }));
    }

    /**
     * Names this device, as clients do after each sign-in: answers it as the list now shows it. Saying the same again
     * changes nothing, so it is retried like a `GET`. The development scheme has no device, and gets 403.
     */
    async describeDevice(description: DeviceDescription, signal?: AbortSignal): Promise<Device> {
        const device = parseDevice(await this.#json('/api/devices/current', { method: 'PUT', body: description, signal }));
        if (!device) throw new ApiError(200, null, 'Passel sent a response that could not be read');
        return device;
    }

    /**
     * Signs a device of this account out, by the `id` the list gave it: its tokens stop working and its streams end.
     * One that is already signed out (404) counts as done. To sign this device out, use the session's `signOut`.
     */
    async signOutDevice(id: string, signal?: AbortSignal): Promise<void> {
        try {
            await this.#send(`/api/devices/${encodeURIComponent(id)}`, { method: 'DELETE', signal });
        } catch (error) {
            if (error instanceof ApiError && error.status === 404) return;
            throw error;
        }
    }

    /**
     * Opens the event stream and answers its response once the headers arrive, without retrying: the event
     * stream has its own reconnection rules. Read the body with `readEventStream`.
     */
    async openEvents(options: { lastEventId?: string | null; signal?: AbortSignal } = {}): Promise<Response> {
        const headers: Record<string, string> = { Accept: 'text/event-stream' };
        if (options.lastEventId) headers['Last-Event-ID'] = headerBytes(options.lastEventId);
        const response = await this.#once('/api/events', { headers, signal: options.signal });
        const type = response.headers.get('Content-Type') ?? '';
        if (!response.body || !type.toLowerCase().startsWith('text/event-stream')) {
            await response.body?.cancel().catch(() => {});
            throw new ApiError(0, null, 'The event stream is not text/event-stream');
        }
        return response;
    }

    async #json(path: string, options: RequestOptions): Promise<unknown> {
        const response = await this.#send(path, options);
        try {
            return await response.json();
        } catch (error) {
            if (isAbort(error)) throw error;
            throw new ApiError(response.status, null, 'Passel sent a response that could not be read');
        }
    }

    /** One request, retried with backoff if it is a `GET`, `PUT` or `DELETE` that got a 5xx or no response. */
    async #send(path: string, options: RequestOptions): Promise<Response> {
        const retries = (options.method ?? 'GET') === 'POST' ? 0 : this.#retryDelays.length;
        for (let attempt = 0; ; attempt++) {
            try {
                return await this.#once(path, options);
            } catch (error) {
                if (!(error instanceof ApiError) || !error.isTransient || attempt >= retries) throw error;
                const delay = this.#retryDelays[attempt]!;
                await sleep(delay + delay * 0.5 * this.#random(), this.#timers, options.signal);
            }
        }
    }

    /** One request; after a 401, once more with refreshed credentials if there are any. */
    async #once(path: string, options: RequestOptions): Promise<Response> {
        const authorization = await this.#credentials.authorization(options.signal);
        let response = await this.#fetchOnce(path, options, authorization);
        if (response.status === 401 && !options.keep401?.()) {
            const refreshed = await this.#credentials.refreshAfter(authorization, options.signal);
            if (refreshed !== null) {
                await response.body?.cancel().catch(() => {});
                response = await this.#fetchOnce(path, options, refreshed);
                if (response.status === 401) await this.#credentials.rejected?.(refreshed);
            }
        }

        if (response.ok) return response;
        throw await errorFrom(response);
    }

    async #fetchOnce(path: string, options: RequestOptions, authorization: string): Promise<Response> {
        const headers: Record<string, string> = { Authorization: authorization, ...options.headers };
        const { file, signal, onProgress } = options;
        let body: string | undefined;
        if (options.body !== undefined) {
            headers['Content-Type'] = 'application/json';
            body = JSON.stringify(options.body);
        }

        let response: Response;
        try {
            response = file
                ? await this.#upload(this.url(path), { headers: { ...headers, 'Content-Type': 'application/octet-stream' }, body: file, signal, onProgress })
                : await this.#fetch(this.url(path), { method: options.method ?? 'GET', headers, body, signal, cache: 'no-store' });
        } catch (error) {
            if (isAbort(error) || signal?.aborted) throw error;
            options.onSent?.(0);
            throw new ApiError(0, null);
        }
        options.onSent?.(response.status);
        return response;
    }
}

/** For an upload or a download: a way to cancel it, and to hear how far it is. */
export interface TransferOptions {
    readonly signal?: AbortSignal;
    /** Called as the bytes go, with how many have so far. */
    readonly onProgress?: (bytes: number) => void;
}

/** Passes bytes through, and says how many have gone by. */
function byteCounter(onProgress: (bytes: number) => void): TransformStream<Uint8Array<ArrayBuffer>, Uint8Array<ArrayBuffer>> {
    let bytes = 0;
    return new TransformStream({
        transform(chunk, controller) {
            bytes += chunk.byteLength;
            onProgress(bytes);
            controller.enqueue(chunk);
        },
    });
}

/** An account's export, ready to save as a file. Its body is the JSON document, exactly as the API sent it. */
export type AccountExport = SavedFile;

/** What the API answers to an export of the files. */
export type FilesExportAnswer =
    /** The zip has begun. It is whole only once `body` has ended without an error and was `size` bytes long. */
    | { readonly kind: 'zip'; readonly body: ReadableStream<Uint8Array<ArrayBuffer>>; readonly size: number; readonly fileName: string }
    /** The user has no files. */
    | { readonly kind: 'none' }
    /** Another export of this user's files is running, here or on another device. */
    | { readonly kind: 'running' };

const exportFileNamePattern = /^passel-export-[0-9A-Za-z_-]{1,64}\.json$/;
const filesExportNamePattern = /^passel-files-[0-9A-Za-z_-]{1,64}\.zip$/;

/** `passel-export-<date>.json`, the date in UTC, as the API names the export. */
export function defaultExportFileName(now: Date): string {
    return `passel-export-${now.toISOString().slice(0, 10)}.json`;
}

/** `passel-files-<date>.zip`, the date in UTC, as the API names the export of the files. */
export function defaultFilesExportName(now: Date): string {
    return `passel-files-${now.toISOString().slice(0, 10)}.zip`;
}

/**
 * The `filename` of a `Content-Disposition: attachment` header, when it is a name the API would give an export: by
 * default that of the items. Anything else, such as a name with a path in it, answers `null`.
 */
export function attachmentFileName(header: string | null, pattern: RegExp = exportFileNamePattern): string | null {
    if (!header) return null;
    const match = /(?:^|;)\s*filename\s*=\s*(?:"([^"]*)"|([^;\s]*))/i.exec(header);
    const name = match?.[1] ?? match?.[2];
    return name !== undefined && pattern.test(name) ? name : null;
}

/** The `ApiError` for a response that isn't a success, with its problem and, for a 429, its `Retry-After`. */
export async function errorFrom(response: Response, now: number = Date.now()): Promise<ApiError> {
    const retryAfter = response.status === 429 ? retryAfterMs(response.headers.get('Retry-After'), now) : undefined;
    return new ApiError(response.status, await readProblem(response), undefined, retryAfter);
}

/** The `ApiError` an API call rejected with, or one with no status for anything else it did. */
export function toApiError(error: unknown): ApiError {
    return error instanceof ApiError ? error : new ApiError(0, null, error instanceof Error ? error.message : undefined);
}

/** Whole seconds until a rate limit lets a request through, at least 1, for a message such as "try again in 42 s". */
export function waitSeconds(ms: number): number {
    return Math.max(1, Math.ceil(ms / 1000));
}

/** What a send refused for coming too often says: `Slow down, try again in 42 s.` */
export function sendLimitMessage(retryAfterMs: number): string {
    return `Slow down, try again in ${waitSeconds(retryAfterMs)} s.`;
}

/** Reads a problem body if there is one. A 401's body may be empty, so nothing here requires one. */
export async function readProblem(response: Response): Promise<Problem | null> {
    try {
        const text = await response.text();
        return text ? parseProblem(JSON.parse(text)) : null;
    } catch {
        return null;
    }
}

/**
 * A header value holds bytes, one per character, so an id with characters past U+00FF would make `fetch` throw.
 * Like `EventSource`, send the id's UTF-8 bytes.
 */
export function headerBytes(value: string): string {
    return String.fromCharCode(...new TextEncoder().encode(value));
}

/** Drops the slashes at the end, in linear time (a `/\/+$/` regex backtracks on a long run of slashes). */
function trimTrailingSlashes(url: string): string {
    let end = url.length;
    while (end > 0 && url[end - 1] === '/') end--;
    return url.slice(0, end);
}
