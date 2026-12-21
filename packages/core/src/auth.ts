// Google sign-in's tokens, as docs/api/README.md ("Google sign-in") describes them: the exchange of a Google ID
// token for Passel's tokens, the refresh that rotates them, and signing out. Each client brings its own Google flow
// and its own storage; this is the part they share.

import { ApiError, errorFrom, waitSeconds, type Credentials } from './api.ts';
import { globalTimers, isAbort, raceAbort, sleep, type Timers } from './timing.ts';
import { parseTokens, type Tokens, type User } from './types.ts';

/** What a client keeps of a sign-in. */
export interface StoredSession {
    readonly accessToken: string;
    /** When the access token expires, in ms since the epoch, by this device's clock when it arrived. */
    readonly accessTokenExpiresAt: number;
    readonly refreshToken: string;
    readonly user: User;
}

/**
 * Where a client keeps its sign-in: the web app's `localStorage`, or the extension's `chrome.storage.local`. Every
 * context of a client (the web app's tabs, the extension's popup and service worker) shares one.
 */
export interface TokenStorage {
    load(): Promise<StoredSession | null>;
    save(session: StoredSession): Promise<void>;
    clear(): Promise<void>;
    /** Calls `onChange` when another context changes what is stored. Answers the function that stops it. */
    watch?(onChange: () => void): () => void;
}

/**
 * Runs a task while no other context of the client runs one under the same lock, such as with a Web Lock. Refreshes
 * take turns under it: two at once with one refresh token would sign the installation out.
 */
export type Lock = <T>(task: () => Promise<T>) => Promise<T>;

/** A lock within one context only, for a client that has just one, and for tests. */
export function localLock(): Lock {
    let tail: Promise<unknown> = Promise.resolve();
    return <T>(task: () => Promise<T>): Promise<T> => {
        const run = tail.then(task, task);
        tail = run.catch(() => {});
        return run;
    };
}

/**
 * A Web Lock, which every same-origin context shares: a browser's tabs, or an extension's pages and its service
 * worker. Falls back to a lock within this context where the Web Locks API is missing.
 */
export function webLock(name: string, locks: LockManager | undefined = globalThis.navigator?.locks): Lock {
    if (!locks) return localLock();
    return <T>(task: () => Promise<T>) => locks.request(name, task) as Promise<T>;
}

/** Keeps the sign-in in memory: for tests, and for a client that keeps nothing between runs. */
export class MemoryTokenStorage implements TokenStorage {
    #session: StoredSession | null = null;
    readonly #listeners = new Set<() => void>();

    load(): Promise<StoredSession | null> {
        return Promise.resolve(this.#session);
    }

    save(session: StoredSession): Promise<void> {
        this.#session = session;
        return Promise.resolve();
    }

    clear(): Promise<void> {
        this.#session = null;
        return Promise.resolve();
    }

    /** Called by another context's storage to tell this one's watchers it changed. */
    notify(): void {
        for (const listener of this.#listeners) listener();
    }

    watch(onChange: () => void): () => void {
        this.#listeners.add(onChange);
        return () => this.#listeners.delete(onChange);
    }
}

/** Reads a stored session, or `null` for anything that isn't one, such as a value an older version stored. */
export function parseStoredSession(value: unknown): StoredSession | null {
    if (typeof value !== 'object' || value === null) return null;
    const { accessToken, accessTokenExpiresAt, refreshToken, user } = value as Record<string, unknown>;
    if (typeof accessToken !== 'string' || typeof refreshToken !== 'string' || typeof accessTokenExpiresAt !== 'number')
        return null;
    if (typeof user !== 'object' || user === null || typeof (user as User).id !== 'string') return null;
    const name = (user as User).name;
    return { accessToken, accessTokenExpiresAt, refreshToken, user: { id: (user as User).id, name: typeof name === 'string' ? name : null } };
}

/**
 * Keeps the sign-in in a `Storage` such as `localStorage`, under one key, and hears other tabs change it through the
 * `storage` event.
 */
export function webStorageTokens(storage: Storage, key = 'passel.session', events?: Pick<Window, 'addEventListener' | 'removeEventListener'>): TokenStorage {
    return {
        load: () => {
            try {
                const text = storage.getItem(key);
                return Promise.resolve(text === null ? null : parseStoredSession(JSON.parse(text)));
            } catch {
                return Promise.resolve(null);
            }
        },
        save: (session) => {
            storage.setItem(key, JSON.stringify(session));
            return Promise.resolve();
        },
        clear: () => {
            storage.removeItem(key);
            return Promise.resolve();
        },
        watch: events
            ? (onChange) => {
                  const listener = (event: Event) => {
                      const changed = (event as StorageEvent).key;
                      if (changed === key || changed === null) onChange();
                  };
                  events.addEventListener('storage', listener);
                  return () => events.removeEventListener('storage', listener);
              }
            : undefined,
    };
}

/** A new nonce for a Google sign-in: 16 random bytes in hex. */
export function newNonce(): string {
    return Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('');
}

/** Where a session is: reading storage, signed out, or signed in as a user. */
export type SessionState =
    | { readonly status: 'loading' }
    | { readonly status: 'signed-out' }
    | { readonly status: 'signed-in'; readonly user: User };

export interface AuthSessionOptions {
    /** The API's origin, as `ApiClient` takes it. Empty calls relative `/api/...` paths. */
    readonly baseUrl?: string;
    readonly storage: TokenStorage;
    /** The lock refreshes and sign-outs take turns under. Defaults to one within this context only. */
    readonly lock?: Lock;
    readonly fetch?: typeof globalThis.fetch;
    /** The clock, in ms since the epoch. */
    readonly now?: () => number;
    /** How long before the access token expires that the next request refreshes it first. One minute by default. */
    readonly refreshMarginMs?: number;
    /**
     * How long a request to `/api/auth` may take, response body included, before it counts as no answer. A refresh
     * holds the lock that every context's refreshes and sign-outs wait for, so it must not wait forever. 30 s by
     * default.
     */
    readonly requestTimeoutMs?: number;
    /**
     * How many times a refresh refused with 429 is tried again, each after its `Retry-After`, before the 429 is
     * answered. 2 by default.
     */
    readonly refreshRetries?: number;
    /** The longest `Retry-After` a refresh waits out; a longer one is answered at once. A minute by default. */
    readonly maxRefreshWaitMs?: number;
    readonly timers?: Timers;
}

/** How many access tokens a session remembers the user of, so a late 401 can't be retried as another user. */
const rememberedTokens = 32;

type Listener = (state: SessionState) => void;

const bearer = (session: StoredSession) => `Bearer ${session.accessToken}`;

/**
 * A Google sign-in's tokens, kept in the client's storage and shared by all its contexts. It is the `credentials` of
 * an `ApiClient`: it refreshes the access token shortly before it expires, and after a 401, one refresh at a time,
 * storing the new refresh token before the new access token is used. Only a 401 from the refresh signs out; a
 * refresh that fails for any other reason leaves the tokens, to try again later. A refresh refused with 429 is tried
 * again after its `Retry-After`, as the same single refresh that every caller in this context waits on.
 *
 * It follows Svelte's store contract: `subscribe` calls the listener at once and on every change.
 */
export class AuthSession implements Credentials {
    readonly #baseUrl: string;
    readonly #storage: TokenStorage;
    readonly #lock: Lock;
    readonly #fetch: typeof globalThis.fetch;
    readonly #now: () => number;
    readonly #marginMs: number;
    readonly #listeners = new Set<Listener>();
    readonly #timeoutMs: number;
    readonly #refreshRetries: number;
    readonly #maxRefreshWaitMs: number;
    readonly #timers: Timers;
    /** The user each recent access token belongs to, by its `Authorization` header. */
    readonly #tokenUsers = new Map<string, string>();
    #state: SessionState = { status: 'loading' };
    #session: StoredSession | null = null;
    #loaded: Promise<void> | null = null;
    #refreshing: Promise<string | null> | null = null;
    /** Until when, in ms by `now`, an early refresh isn't tried, after one was refused with 429. */
    #earlyRefreshAfter = 0;
    #unwatch: (() => void) | null = null;
    /** Bumped by every change of the session in memory, so a reload that read storage before it doesn't undo it. */
    #generation = 0;

    constructor(options: AuthSessionOptions) {
        this.#baseUrl = options.baseUrl ?? '';
        this.#storage = options.storage;
        this.#lock = options.lock ?? localLock();
        const f = options.fetch ?? globalThis.fetch;
        this.#fetch = (input, init) => f(input, init);
        this.#now = options.now ?? Date.now;
        this.#marginMs = options.refreshMarginMs ?? 60_000;
        this.#timeoutMs = options.requestTimeoutMs ?? 30_000;
        this.#refreshRetries = options.refreshRetries ?? 2;
        this.#maxRefreshWaitMs = options.maxRefreshWaitMs ?? 60_000;
        this.#timers = options.timers ?? globalTimers;
    }

    get state(): SessionState {
        return this.#state;
    }

    subscribe(listener: Listener): () => void {
        this.#listeners.add(listener);
        listener(this.#state);
        return () => this.#listeners.delete(listener);
    }

    /** Reads the stored sign-in, and starts hearing other contexts change it. Safe to call more than once. */
    start(): Promise<void> {
        if (!this.#unwatch && this.#storage.watch) this.#unwatch = this.#storage.watch(() => void this.#reload());
        this.#loaded ??= this.#reload();
        return this.#loaded;
    }

    /** Stops hearing other contexts. */
    stop(): void {
        this.#unwatch?.();
        this.#unwatch = null;
    }

    /**
     * Exchanges a Google ID token, and the nonce that was passed to Google for it, for Passel's tokens, and stores
     * them. Rejects with an `ApiError`: `isFull` when Passel has no room for a new account, 401 when the API refused
     * the token, `isRateLimited` when there were too many sign-ins from this address. A sign-in is never retried here:
     * Google's ID token is the user's to get again.
     */
    async signInWithGoogle(idToken: string, nonce: string): Promise<User> {
        await this.start();
        const tokens = await this.#post('/api/auth/google', { idToken, nonce });
        const session = this.#toSession(tokens);
        const previous = await this.#lock(async () => {
            const old = await this.#storage.load();
            await this.#storage.save(session);
            return old;
        });
        this.#set(session);
        // A sign-in over an earlier one leaves that installation orphaned: sign it out as well.
        if (previous && previous.refreshToken !== session.refreshToken) void this.#signOutToken(previous.refreshToken);
        return session.user;
    }

    /**
     * After the account `userId` was deleted: forgets the stored tokens if they are still that account's. The API
     * has revoked them already, so nothing is sent. A newer sign-in, such as another tab's while the deletion was
     * under way, is left as it is.
     */
    async forgetDeleted(userId: string): Promise<void> {
        await this.#lock(async () => {
            const stored = await this.#storage.load();
            if (stored && stored.user.id !== userId) {
                this.#set(stored);
                return;
            }
            await this.#storage.clear();
            this.#set(null);
        });
    }

    /**
     * Signs this installation out: forgets the tokens, then tells the API, which answers 204 for any refresh token. A
     * sign-out the API never hears of still leaves this device signed out.
     */
    async signOut(): Promise<void> {
        const stored = await this.#lock(async () => {
            const session = await this.#storage.load();
            await this.#storage.clear();
            return session;
        });
        this.#set(null);
        if (stored) await this.#signOutToken(stored.refreshToken);
    }

    async authorization(signal?: AbortSignal): Promise<string> {
        await this.start();
        const session = this.#session;
        if (!session) throw new ApiError(401, null, 'Not signed in');
        if (this.#now() < session.accessTokenExpiresAt - this.#marginMs) return bearer(session);
        // Refreshed early, while the token still works: a refresh that fails, or that a 429 would hold up, leaves
        // the request to go with the token it has.
        // Until the Retry-After of one that was refused has passed, no early refresh is tried at all.
        const early = this.#now() < session.accessTokenExpiresAt;
        if (early && this.#now() < this.#earlyRefreshAfter) return bearer(session);
        let refreshed: string | null;
        try {
            refreshed = await this.#refresh(bearer(session), signal, !early);
        } catch (error) {
            if (early && error instanceof ApiError && error.retryAfterMs !== null)
                this.#earlyRefreshAfter = this.#now() + error.retryAfterMs;
            if (early && !isAbort(error) && this.#now() < session.accessTokenExpiresAt) return bearer(session);
            throw error;
        }
        if (refreshed === null) throw new ApiError(401, null, 'Signed out');
        return refreshed;
    }

    /**
     * Refreshes after `rejected` was refused or is about to expire, once for every caller in this context and one
     * context at a time. Answers the header to use, or `null` once the sign-in is gone. Rejects with a transient
     * `ApiError` when the refresh got no answer, and with the 429 when the API still refused it for coming too often
     * after the retries, keeping the tokens either way. A caller whose `signal` aborts stops waiting; the refresh
     * goes on for the others.
     */
    refreshAfter(rejected: string, signal?: AbortSignal): Promise<string | null> {
        return this.#refresh(rejected, signal, true);
    }

    /**
     * `refreshAfter`, where `waitOut429` says whether a 429 is waited out and tried again. An early refresh, made while
     * the token still works, answers its 429 at once instead. One that joins a refresh already running shares it.
     */
    async #refresh(rejected: string, signal: AbortSignal | undefined, waitOut429: boolean): Promise<string | null> {
        // The account the rejected token belonged to, taken now: a refresh already running may be another account's.
        const rejectedUser = this.#tokenUsers.get(rejected);
        // Not aborted by one caller's signal: other callers wait on the same refresh, and its answer must be stored.
        this.#refreshing ??= this.#refreshWithRetries(rejected, waitOut429).finally(() => {
            this.#refreshing = null;
        });
        const refreshed = await raceAbort(this.#refreshing, signal);
        // A request made as one account is never retried as another: its 401 stands.
        if (refreshed !== null && rejectedUser !== undefined && this.#tokenUsers.get(refreshed) !== rejectedUser) return null;
        return refreshed;
    }

    /**
     * The API refused a token that a refresh had just answered: the installation is gone (signed out elsewhere, or
     * revoked), so forget it, unless the stored tokens have moved on since.
     */
    async rejected(authorization: string): Promise<void> {
        await this.#lock(async () => {
            const stored = await this.#storage.load();
            if (stored && bearer(stored) !== authorization) return;
            await this.#storage.clear();
            this.#set(null);
        });
    }

    /**
     * The refresh, under the lock, tried again after a 429's `Retry-After`. The lock is let go for the wait, so a
     * sign-out or a sign-in in any context isn't held up by it; each try reads the stored tokens afresh under the
     * lock, so one that another context refreshed meanwhile is used as it is rather than refreshed again.
     */
    async #refreshWithRetries(rejected: string, waitOut429: boolean): Promise<string | null> {
        for (let attempt = 0; ; attempt++) {
            try {
                return await this.#lock(() => this.#refreshLocked(rejected));
            } catch (error) {
                const wait = error instanceof ApiError ? error.retryAfterMs : null;
                if (wait === null || !waitOut429 || attempt >= this.#refreshRetries || wait > this.#maxRefreshWaitMs) throw error;
                await sleep(wait, this.#timers);
            }
        }
    }

    async #refreshLocked(rejected: string): Promise<string | null> {
        const stored = await this.#storage.load();
        if (!stored) {
            this.#set(null);
            return null;
        }
        // Another context signed in as someone else since the request was made: it must not be retried as them.
        // Its 401 stands, and the new sign-in is left as it is.
        const rejectedUser = this.#tokenUsers.get(rejected);
        if (rejectedUser !== undefined && rejectedUser !== stored.user.id) {
            this.#set(stored);
            return null;
        }
        // Another context refreshed while this one waited for the lock: its tokens are the ones to use. Refreshing
        // again with the refresh token it already rotated would sign the installation out.
        if (bearer(stored) !== rejected && this.#now() < stored.accessTokenExpiresAt - this.#marginMs) {
            this.#set(stored);
            return bearer(stored);
        }

        let tokens: Tokens;
        try {
            tokens = await this.#post('/api/auth/refresh', { refreshToken: stored.refreshToken });
        } catch (error) {
            if (error instanceof ApiError && error.isUnauthorized) {
                // Expired, reused, signed out, or the account is gone: this installation is over. Nothing else
                // changes the storage while this holds the lock.
                await this.#storage.clear();
                this.#set(null);
                return null;
            }
            throw error;
        }
        const session = this.#toSession(tokens);
        // The new refresh token is stored before the new access token is used: the old one no longer works.
        await this.#storage.save(session);
        this.#set(session);
        return bearer(session);
    }

    /**
     * Reads storage into memory. Reads can finish out of order, and a sign-in, refresh or sign-out can land while
     * one is in flight, so only a read that nothing has overtaken is applied; the newer change stands.
     */
    async #reload(): Promise<void> {
        const generation = ++this.#generation;
        let session: StoredSession | null = null;
        try {
            session = await this.#storage.load();
        } catch {
            session = null;
        }
        if (generation === this.#generation) this.#set(session);
    }

    async #signOutToken(refreshToken: string): Promise<void> {
        try {
            const response = await this.#fetch(`${this.#baseUrl}/api/auth/sign-out`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ refreshToken }),
                cache: 'no-store',
            });
            await response.body?.cancel().catch(() => {});
        } catch {
            // The device is signed out either way; the installation expires after 90 days unused.
        }
    }

    /** One request to `/api/auth`, given up as no answer (status 0) after the timeout, body included. */
    async #post(path: string, body: unknown): Promise<Tokens> {
        const controller = new AbortController();
        const timeout = this.#timers.setTimeout(() => controller.abort(), this.#timeoutMs);
        try {
            let response: Response;
            try {
                response = await this.#fetch(`${this.#baseUrl}${path}`, {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(body),
                    cache: 'no-store',
                    signal: controller.signal,
                });
            } catch {
                throw new ApiError(0, null);
            }
            if (!response.ok) {
                const error = await errorFrom(response, this.#now());
                if (controller.signal.aborted) throw new ApiError(0, null);
                throw error;
            }
            let value: unknown;
            try {
                value = await response.json();
            } catch {
                // A body cut off by the timeout is no answer; one that arrived but isn't JSON is a broken answer.
                if (controller.signal.aborted) throw new ApiError(0, null);
                throw new ApiError(response.status, null, 'Passel sent a response that could not be read');
            }
            try {
                return parseTokens(value);
            } catch {
                throw new ApiError(response.status, null, 'Passel sent a response that could not be read');
            }
        } finally {
            this.#timers.clearTimeout(timeout);
        }
    }

    #toSession(tokens: Tokens): StoredSession {
        return {
            accessToken: tokens.accessToken,
            accessTokenExpiresAt: this.#now() + tokens.expiresIn * 1000,
            refreshToken: tokens.refreshToken,
            user: tokens.user,
        };
    }

    #set(session: StoredSession | null): void {
        this.#generation++;
        this.#session = session;
        if (session) {
            const header = bearer(session);
            this.#tokenUsers.delete(header);
            this.#tokenUsers.set(header, session.user.id);
            while (this.#tokenUsers.size > rememberedTokens) this.#tokenUsers.delete(this.#tokenUsers.keys().next().value!);
        }
        const next: SessionState = session ? { status: 'signed-in', user: session.user } : { status: 'signed-out' };
        const prev = this.#state;
        const same =
            prev.status === next.status &&
            (next.status !== 'signed-in' ||
                (prev.status === 'signed-in' && prev.user.id === next.user.id && prev.user.name === next.user.name));
        if (same) return;
        this.#state = next;
        for (const listener of this.#listeners) listener(next);
    }
}

/**
 * What a failed sign-in says, for anything but Passel being full, which has its own page (`ApiError.isFull`): the
 * API refused Google's token, couldn't be reached, or answered something else.
 */
export function signInErrorMessage(error: unknown): string {
    if (!(error instanceof ApiError)) return 'Something went wrong. Try again.';
    if (error.isUnauthorized) return 'Passel didn’t accept the sign-in from Google. Try again.';
    if (error.retryAfterMs !== null)
        return `Too many sign-ins from this network. Try again in ${waitSeconds(error.retryAfterMs)} s.`;
    if (error.isTransient) return 'Can’t reach Passel. Try again in a moment.';
    return `Passel refused the sign-in: ${error.message}`;
}

/** How a sign-in went: signed in, refused because Passel is full, or failed with a message to show. */
export type SignInOutcome =
    | { readonly kind: 'signed-in'; readonly user: User }
    | { readonly kind: 'full' }
    | { readonly kind: 'failed'; readonly message: string };

/**
 * Signs in with a Google ID token and its nonce, and answers how it went, never throwing: the 403 whose problem
 * `type` is `https://passel.link/problems/full` is `full`, for the "Passel is full" page, and anything else that
 * fails is `failed`.
 */
export async function signInOutcome(session: AuthSession, idToken: string, nonce: string): Promise<SignInOutcome> {
    try {
        return { kind: 'signed-in', user: await session.signInWithGoogle(idToken, nonce) };
    } catch (error) {
        if (error instanceof ApiError && error.isFull) return { kind: 'full' };
        return { kind: 'failed', message: signInErrorMessage(error) };
    }
}
