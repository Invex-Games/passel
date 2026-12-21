// The API's rate limits (docs/api/README.md#rate-limits) as the clients meet them: a 429 with `Retry-After`.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ApiClient, ApiError, errorFrom, sendLimitMessage, waitSeconds } from '../src/api.ts';
import { AuthSession, localLock, MemoryTokenStorage, newNonce, signInErrorMessage, signInOutcome, type AuthSessionOptions } from '../src/auth.ts';
import { EventStream, maxRetryMs, type ConnectionState } from '../src/events.ts';
import { FeedStore } from '../src/feed.ts';
import { FakePassel, type FakePasselOptions } from '../testing/fake-server.ts';
import tooManyRequests from '../../../docs/api/fixtures/problems/too-many-requests.json' with { type: 'json' };
import { origin } from './helpers.ts';

const tick = (ms = 0) => vi.advanceTimersByTimeAsync(ms);
const path = (request: Request) => new URL(request.url).pathname;
const limited = (seconds: number) =>
    new Response(JSON.stringify(tooManyRequests), {
        status: 429,
        headers: { 'Content-Type': 'application/problem+json', 'Retry-After': String(seconds) },
    });

/** A fake API on a clock the test moves, and sessions that share one storage and one lock, as a browser's tabs do. */
function setup(options: FakePasselOptions = {}) {
    let time = 1_000_000;
    const now = () => time;
    const fake = new FakePassel({ now, ...options });
    const storage = new MemoryTokenStorage();
    const lock = localLock();
    const session = (extra: Partial<AuthSessionOptions> = {}) => new AuthSession({ baseUrl: origin, storage, lock, fetch: fake.fetch, now, ...extra });
    const client = (credentials?: AuthSession) =>
        new ApiClient({ baseUrl: origin, credentials, fetch: fake.fetch, retryDelays: [0, 0, 0], random: () => 0 });
    const signIn = async (auth: AuthSession, subject = 'sam') => {
        const nonce = newNonce();
        return auth.signInWithGoogle(FakePassel.googleIdToken(subject, nonce), nonce);
    };
    return {
        fake,
        storage,
        session,
        client,
        signIn,
        now,
        advance: (ms: number) => {
            time += ms;
        },
    };
}

describe('ApiError for a 429', () => {
    it('carries Retry-After, at least a second, and a minute when it is missing', async () => {
        expect((await errorFrom(limited(42))).retryAfterMs).toBe(42_000);
        expect((await errorFrom(limited(0))).retryAfterMs).toBe(1000);
        expect((await errorFrom(new Response(null, { status: 429 }))).retryAfterMs).toBe(60_000);
        expect((await errorFrom(new Response(null, { status: 503, headers: { 'Retry-After': '5' } }))).retryAfterMs).toBeNull();
    });

    it('reads the fixture’s problem, and is neither transient nor of unknown outcome: nothing was stored', async () => {
        const error = await errorFrom(limited(3));
        expect(error).toMatchObject({ status: 429, isRateLimited: true, isTransient: false, outcomeUnknown: false, isUnauthorized: false });
        expect(error.problem?.title).toBe('Too Many Requests');
    });

    it('says how long to wait in whole seconds, rounded up', () => {
        expect(waitSeconds(41_001)).toBe(42);
        expect(waitSeconds(0)).toBe(1);
        expect(sendLimitMessage(5_000)).toBe('Slow down, try again in 5 s.');
    });
});

describe('the fake’s limits', () => {
    it('takes 60 sends in any 60 seconds per user, counting invalid ones and not the refused', async () => {
        const { fake, client, advance } = setup({ sendsPerMinute: 3 });
        const api = client();
        await api.sendItem({ kind: 'note', text: 'one' });
        advance(10_000);
        await expect(api.sendItem({ kind: 'note', text: '   ' })).rejects.toMatchObject({ status: 400 });
        await api.sendItem({ kind: 'note', text: 'three' });
        advance(5_000);
        const refused = await api.sendItem({ kind: 'note', text: 'four' }).catch((e: unknown) => e as ApiError);
        // The oldest send turns a minute old 45 s from now.
        expect(refused).toMatchObject({ status: 429, retryAfterMs: 45_000 });
        expect(fake.items('dev')).toHaveLength(2);
        // Another user has room of their own.
        await new ApiClient({ baseUrl: origin, user: 'other', fetch: fake.fetch }).sendItem({ kind: 'note', text: 'mine' });

        advance(45_000);
        await api.sendItem({ kind: 'note', text: 'four' });
        expect(fake.items('dev')).toHaveLength(3);
    });

    it('limits sign-ins and refreshes apart, before the body is read, with no-store', async () => {
        const { fake, session, signIn, storage } = setup({ signInsPerMinute: 1, refreshesPerMinute: 1 });
        const auth = session();
        await signIn(auth);
        const response = await fake.fetch(`${origin}/api/auth/google`, { method: 'POST', body: 'not json' });
        expect(response.status).toBe(429);
        expect(response.headers.get('Cache-Control')).toBe('no-store');
        expect(response.headers.get('Retry-After')).toBe('60');

        const { refreshToken } = (await storage.load())!;
        const refresh = () =>
            fake.fetch(`${origin}/api/auth/refresh`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ refreshToken: 'unknown' }) });
        expect((await refresh()).status).toBe(401);
        expect((await refresh()).status).toBe(429);
        // The refused refresh never reached the token, so it still works.
        expect(fake.authRequests).toEqual([{ kind: 'refresh', refreshToken: 'unknown' }]);
        expect(fake.installations()).toBe(1);
        expect(refreshToken).toBeTruthy();
    });

    it('answers the next requests with a forced 429, for tests and local runs', async () => {
        const { fake, client } = setup();
        fake.limitNext('/api/items', 7);
        const api = client();
        await expect(api.listItems()).resolves.toMatchObject({ items: [] });
        await expect(api.sendItem({ kind: 'note', text: 'a' })).rejects.toMatchObject({ status: 429, retryAfterMs: 7000 });
        await expect(api.sendItem({ kind: 'note', text: 'a' })).resolves.toBeDefined();
    });
});

describe('ApiClient on a 429', () => {
    it('never retries a send or a GET that got one', async () => {
        const { fake, client } = setup();
        fake.intercept = () => limited(2);
        const api = client();
        await expect(api.sendItem({ kind: 'note', text: 'a' })).rejects.toMatchObject({ status: 429 });
        await expect(api.listItems()).rejects.toMatchObject({ status: 429 });
        expect(fake.requests).toEqual(['POST /api/items', 'GET /api/items']);
    });
});

describe('a refresh refused with 429', () => {
    beforeEach(() => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    });
    afterEach(() => {
        vi.useRealTimers();
    });

    it('waits Retry-After and tries again, never signing out, as one refresh for every caller', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        const before = (await storage.load())!;
        fake.expireAccessTokens();
        fake.limitNext('/api/auth/refresh', 5);

        const api = client(auth);
        const both = Promise.all([api.me(), api.listItems()]);
        await tick();
        expect(auth.state.status).toBe('signed-in');
        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(1);
        await tick(4_999);
        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(1);
        await tick(1);
        await expect(both).resolves.toHaveLength(2);

        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(2);
        expect(fake.authRequests).toEqual([{ kind: 'refresh', refreshToken: before.refreshToken }]);
        expect((await storage.load())!.refreshToken).not.toBe(before.refreshToken);
    });

    it('lets go of the lock while it waits, so signing out isn’t held up', async () => {
        const { fake, session, client, signIn } = setup();
        const auth = session();
        await signIn(auth);
        fake.expireAccessTokens();
        fake.limitNext('/api/auth/refresh', 30);

        const request = client(auth).me().catch((e: unknown) => e);
        await tick();
        await auth.signOut();
        expect(auth.state.status).toBe('signed-out');
        expect(fake.installations()).toBe(0);
        await tick(30_000);
        // The retry finds no tokens and asks nothing: the request's 401 stands.
        await expect(request).resolves.toMatchObject({ status: 401 });
        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(1);
    });

    it('uses the tokens another tab refreshed while it waited, rather than refreshing again', async () => {
        const { fake, session, client, signIn, storage, advance } = setup();
        const tab = session();
        await signIn(tab);
        const other = session();
        await other.start();
        fake.expireAccessTokens();
        fake.limitNext('/api/auth/refresh', 10);

        const request = client(tab).me();
        await tick();
        // Ten seconds on, the other tab refreshes before this one tries again.
        advance(10_000);
        await other.refreshAfter(`Bearer ${(await storage.load())!.accessToken}`);
        const rotated = (await storage.load())!;
        await tick(10_000);
        await expect(request).resolves.toBeDefined();
        expect(fake.authRequests).toHaveLength(1);
        expect((await storage.load())!.refreshToken).toBe(rotated.refreshToken);
        expect(fake.installations()).toBe(1);
    });

    it('answers the 429 after the retries, keeping the tokens to try again later', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session({ refreshRetries: 1 });
        await signIn(auth);
        const before = (await storage.load())!;
        fake.expireAccessTokens();
        fake.limitNext('/api/auth/refresh', 2, 2);

        const request = client(auth).me().catch((e: unknown) => e);
        await tick(2_000);
        await expect(request).resolves.toMatchObject({ status: 429, retryAfterMs: 2_000 });
        expect(await storage.load()).toEqual(before);
        expect(auth.state.status).toBe('signed-in');

        await expect(client(auth).me()).resolves.toBeDefined();
    });

    it('goes on with the token it has when an early refresh gets one, without waiting', async () => {
        const { fake, session, client, signIn, storage, advance } = setup();
        const auth = session();
        await signIn(auth);
        const before = (await storage.load())!;
        // 30 s before the token expires: inside the minute in which a request refreshes it first.
        advance(870_000);
        fake.limitNext('/api/auth/refresh', 40);

        await expect(client(auth).me()).resolves.toBeDefined();
        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(1);
        expect(await storage.load()).toEqual(before);
        expect(auth.state.status).toBe('signed-in');

        // Until the Retry-After has passed, the next requests don't try again.
        await client(auth).listItems();
        await client(auth).me();
        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(1);
        // Once the token has expired, the refresh is tried, as any refresh after a 401.
        advance(30_000);
        fake.expireAccessTokens();
        await expect(client(auth).me()).resolves.toBeDefined();
        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(2);
    });

    it('leaves no failure unhandled when a caller had already given up', async () => {
        const { fake, session, signIn, storage } = setup();
        const auth = session({ refreshRetries: 0 });
        await signIn(auth);
        fake.limitNext('/api/auth/refresh', 5);
        const controller = new AbortController();
        controller.abort();
        await expect(auth.refreshAfter(`Bearer ${(await storage.load())!.accessToken}`, controller.signal)).rejects.toMatchObject({ name: 'AbortError' });
        await tick();
        expect(fake.requests.filter((r) => r === 'POST /api/auth/refresh')).toHaveLength(1);
    });

    it('answers a wait longer than it is willing to wait at once', async () => {
        const { fake, session, client, signIn } = setup();
        const auth = session({ maxRefreshWaitMs: 10_000 });
        await signIn(auth);
        fake.expireAccessTokens();
        fake.limitNext('/api/auth/refresh', 11);
        await expect(client(auth).me()).rejects.toMatchObject({ status: 429, retryAfterMs: 11_000 });
        expect(auth.state.status).toBe('signed-in');
    });

    it('stops waiting for a caller whose signal aborts, and finishes for the others', async () => {
        const { fake, session, client, signIn } = setup();
        const auth = session();
        await signIn(auth);
        fake.expireAccessTokens();
        fake.limitNext('/api/auth/refresh', 5);

        const controller = new AbortController();
        const api = client(auth);
        const aborted = api.me(controller.signal).catch((e: unknown) => e);
        const other = api.listItems();
        await tick();
        controller.abort();
        await expect(aborted).resolves.toMatchObject({ name: 'AbortError' });
        await tick(5_000);
        await expect(other).resolves.toBeDefined();
    });
});

describe('a sign-in refused with 429', () => {
    it('says how long to wait, and signs nothing in', async () => {
        const { session, fake } = setup({ signInsPerMinute: 1 });
        const auth = session();
        await auth.start();
        fake.limitNext('/api/auth/google', 37);
        const nonce = newNonce();
        expect(await signInOutcome(auth, FakePassel.googleIdToken('sam', nonce), nonce)).toEqual({
            kind: 'failed',
            message: 'Too many sign-ins from this network. Try again in 37 s.',
        });
        expect(auth.state.status).toBe('signed-out');
        expect(signInErrorMessage(new ApiError(429, null))).toBe('Too many sign-ins from this network. Try again in 60 s.');
    });
});

describe('the event stream after a 429', () => {
    beforeEach(() => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'Date'] });
    });
    afterEach(() => {
        vi.useRealTimers();
    });

    it('waits at least Retry-After before reconnecting, even past the longest backoff', async () => {
        const fake = new FakePassel({ retryMs: 1000 });
        let refuse = true;
        fake.intercept = (request) => (refuse && path(request) === '/api/events' ? limited(90) : undefined);
        const states: ConnectionState[] = [];
        const stream = new EventStream({ api: new ApiClient({ baseUrl: origin, fetch: fake.fetch }), random: () => 0, onEvent: () => {}, onStateChange: (s) => states.push(s) });
        const connections = () => fake.requests.filter((r) => r === 'GET /api/events').length;

        stream.start();
        await tick();
        expect(connections()).toBe(1);
        expect(states.at(-1)).toBe('waiting');
        refuse = false;
        await tick(Math.max(maxRetryMs, 89_999));
        expect(connections()).toBe(1);
        await tick(1);
        expect(connections()).toBe(2);
        expect(stream.state).toBe('open');
        stream.stop();
    });
});

describe('FeedStore after a 429', () => {
    beforeEach(() => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    });
    afterEach(() => {
        vi.useRealTimers();
    });

    it('pauses sends until Retry-After, refusing them without asking the API, then sends again', async () => {
        const { fake, client, now, advance } = setup({ sendsPerMinute: 1 });
        const store = new FeedStore({ api: client(), now });
        expect(store.state.sendsPausedUntil).toBeNull();
        await store.send({ kind: 'note', text: 'one' });
        advance(20_000);
        await tick(20_000);

        const refused = await store.send({ kind: 'note', text: 'two' });
        expect(refused).toMatchObject({ ok: false, error: { status: 429, retryAfterMs: 40_000 } });
        expect(store.state.sendsPausedUntil).toBe(now() + 40_000);

        advance(10_000);
        await tick(10_000);
        const early = await store.send({ kind: 'note', text: 'two' });
        expect(early).toMatchObject({ ok: false, error: { status: 429, retryAfterMs: 30_000 } });
        expect(fake.requests.filter((r) => r === 'POST /api/items')).toHaveLength(2);

        advance(30_000);
        await tick(30_000);
        expect(store.state.sendsPausedUntil).toBeNull();
        await expect(store.send({ kind: 'note', text: 'two' })).resolves.toMatchObject({ ok: true });
        expect(fake.items('dev').map((item) => item.kind === 'note' && item.text)).toEqual(['two', 'one']);
        // A 429 doesn't sign out.
        expect(store.state.status).not.toBe('signed-out');
    });

    it('waits at least Retry-After before fetching the first page again', async () => {
        const fake = new FakePassel();
        let refuse = true;
        fake.intercept = (request) => (refuse && request.method === 'GET' && path(request) === '/api/items' ? limited(30) : undefined);
        const store = new FeedStore({ api: new ApiClient({ baseUrl: origin, fetch: fake.fetch, retryDelays: [] }), random: () => 0 });
        const pages = () => fake.requests.filter((r) => r.startsWith('GET /api/items')).length;

        store.start();
        await tick();
        expect(pages()).toBe(1);
        expect(store.state.error?.status).toBe(429);
        refuse = false;
        await tick(29_999);
        expect(pages()).toBe(1);
        await tick(1);
        expect(pages()).toBe(2);
        expect(store.state.status).toBe('ready');
        store.stop();
    });
});
