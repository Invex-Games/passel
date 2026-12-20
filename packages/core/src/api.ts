import { globalTimers, isAbort, sleep, type Timers } from './timing.ts';
import {
    parseItem,
    parseItemPage,
    parseProblem,
    parseUser,
    type Item,
    type ItemPage,
    type Problem,
    type SendItemRequest,
    type User,
} from './types.ts';

/** The problem `type` of the signup cap's 403: Passel has room for no more accounts. */
export const fullProblemType = 'https://passel.link/problems/full';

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
    readonly timers?: Timers;
    /** A source of randomness in [0, 1), for the jitter on retries. */
    readonly random?: () => number;
    /** The waits in ms before each retry of a `GET` or `DELETE`. Its length is the number of retries. */
    readonly retryDelays?: readonly number[];
}

/**
 * A request that failed. `status` is the HTTP status, or 0 when there was no response at all. A send that fails
 * with 0 or a 5xx may still have been stored.
 */
export class ApiError extends Error {
    readonly status: number;
    readonly problem: Problem | null;

    constructor(status: number, problem: Problem | null, message?: string) {
        super(message ?? problem?.detail ?? problem?.title ?? (status === 0 ? 'No response from Passel' : `HTTP ${status}`));
        this.name = 'ApiError';
        this.status = status;
        this.problem = problem;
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
    readonly method?: 'GET' | 'POST' | 'DELETE';
    readonly body?: unknown;
    readonly headers?: Record<string, string>;
    readonly signal?: AbortSignal;
}

/**
 * The Passel API, as docs/api describes it. `GET` and `DELETE` are retried with backoff after a 5xx or no
 * response; a send never is, because it isn't idempotent yet. A request that gets a 401 is retried once with
 * refreshed credentials, when the credentials can refresh: the API refused it without acting on it.
 */
export class ApiClient {
    readonly baseUrl: string;
    readonly user: string;
    readonly #credentials: Credentials;
    readonly #fetch: typeof globalThis.fetch;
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

    /** Sends a note or a link, once. Answers the stored item, or `undefined` if it is of a kind this client skips. */
    async sendItem(request: SendItemRequest, signal?: AbortSignal): Promise<Item | undefined> {
        return parseItem(await this.#json('/api/items', { method: 'POST', body: request, signal }));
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

    /** One request, retried with backoff if it is a `GET` or `DELETE` that got a 5xx or no response. */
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
        if (response.status === 401) {
            const refreshed = await this.#credentials.refreshAfter(authorization, options.signal);
            if (refreshed !== null) {
                await response.body?.cancel().catch(() => {});
                response = await this.#fetchOnce(path, options, refreshed);
                if (response.status === 401) await this.#credentials.rejected?.(refreshed);
            }
        }

        if (response.ok) return response;
        throw new ApiError(response.status, await readProblem(response));
    }

    async #fetchOnce(path: string, options: RequestOptions, authorization: string): Promise<Response> {
        const headers: Record<string, string> = { Authorization: authorization, ...options.headers };
        let body: string | undefined;
        if (options.body !== undefined) {
            headers['Content-Type'] = 'application/json';
            body = JSON.stringify(options.body);
        }

        try {
            return await this.#fetch(this.url(path), {
                method: options.method ?? 'GET',
                headers,
                body,
                signal: options.signal,
                cache: 'no-store',
            });
        } catch (error) {
            if (isAbort(error) || options.signal?.aborted) throw error;
            throw new ApiError(0, null);
        }
    }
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
