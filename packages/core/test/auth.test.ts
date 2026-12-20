import { describe, expect, it } from 'vitest';
import { ApiClient, ApiError, fullProblemType } from '../src/api.ts';
import { AuthSession, type AuthSessionOptions, localLock, MemoryTokenStorage, newNonce, signInOutcome, webStorageTokens, type SessionState } from '../src/auth.ts';
import { EventStream, type ConnectionState } from '../src/events.ts';
import { parseTokens } from '../src/types.ts';
import { FakePassel } from '../testing/fake-server.ts';
import fullProblem from '../../../docs/api/fixtures/problems/full.json' with { type: 'json' };
import tokensFixture from '../../../docs/api/fixtures/auth/tokens.json' with { type: 'json' };
import { hold, origin, settle } from './helpers.ts';

const isRefresh = (request: Request) => new URL(request.url).pathname === '/api/auth/refresh';

/** A fake API, a clock, and sessions that share one storage and one lock, as a browser's tabs do. */
function setup(options: { accessTokenSeconds?: number; retryMs?: number } = {}) {
    let time = 1_000_000;
    const now = () => time;
    const fake = new FakePassel({ now, accessTokenSeconds: options.accessTokenSeconds, retryMs: options.retryMs });
    const storage = new MemoryTokenStorage();
    const lock = localLock();
    const session = (fetch: typeof globalThis.fetch = fake.fetch, extra: Partial<AuthSessionOptions> = {}) =>
        new AuthSession({ baseUrl: origin, storage, lock, fetch, now, ...extra });
    const client = (credentials: AuthSession) =>
        new ApiClient({ baseUrl: origin, credentials, fetch: fake.fetch, retryDelays: [0, 0, 0], random: () => 0 });
    const signIn = async (auth: AuthSession, subject = 'sam') => {
        const nonce = newNonce();
        return auth.signInWithGoogle(FakePassel.googleIdToken(subject, nonce, 'Sam Example'), nonce);
    };
    return {
        fake,
        storage,
        session,
        client,
        signIn,
        advance: (ms: number) => {
            time += ms;
        },
    };
}

describe('parseTokens', () => {
    it('reads the fixture', () => {
        expect(parseTokens(tokensFixture)).toEqual({
            accessToken: 'EXAMPLE.passel-access-token.NOT-REAL',
            expiresIn: 900,
            refreshToken: '00000000000000000000000000000000.EXAMPLE-refresh-token-NOT-REAL-000000000000',
            user: { id: 'Rb4nT8kWq2Lm9Zx3VcP7sYd', name: 'Test User' },
        });
    });

    it('refuses a response without tokens', () => {
        expect(() => parseTokens({ ...tokensFixture, refreshToken: '' })).toThrow(TypeError);
        expect(() => parseTokens({ ...tokensFixture, expiresIn: '900' })).toThrow(TypeError);
    });
});

describe('newNonce', () => {
    it('is 16 random bytes in hex, new every time', () => {
        const a = newNonce();
        expect(a).toMatch(/^[0-9a-f]{32}$/);
        expect(newNonce()).not.toBe(a);
    });
});

describe('AuthSession', () => {
    it('starts signed out with nothing stored, and signs in with a Google ID token', async () => {
        const { session, signIn, storage } = setup();
        const auth = session();
        const states: SessionState[] = [];
        auth.subscribe((state) => states.push(state));
        await auth.start();
        expect(auth.state).toEqual({ status: 'signed-out' });

        const user = await signIn(auth);
        expect(user.name).toBe('Sam Example');
        expect(auth.state).toEqual({ status: 'signed-in', user });
        expect(states.map((s) => s.status)).toEqual(['loading', 'signed-out', 'signed-in']);
        expect((await storage.load())?.refreshToken).toMatch(/^rt-/);
    });

    it('sends the ID token and the nonce, and requests carry the access token', async () => {
        const { fake, session, client, signIn } = setup();
        const bodies: unknown[] = [];
        const headers: Array<string | null> = [];
        fake.intercept = async (request) => {
            if (new URL(request.url).pathname === '/api/auth/google') bodies.push(await request.clone().json());
            else headers.push(request.headers.get('Authorization'));
            return undefined;
        };
        const auth = session();
        await signIn(auth);
        await client(auth).sendItem({ kind: 'note', text: 'Hello' });

        expect(bodies).toEqual([{ idToken: expect.stringMatching(/^fake-google\./), nonce: expect.stringMatching(/^[0-9a-f]{32}$/) }]);
        expect(headers).toEqual([expect.stringMatching(/^Bearer at-/)]);
        expect(fake.items('google:sam')).toHaveLength(1);
    });

    it('answers a sign-in past the signup cap with an ApiError that isFull, and stores nothing', async () => {
        const { fake, session, signIn, storage } = setup();
        fake.capacity = 0;
        const auth = session();
        await auth.start();

        const error = await signIn(auth).catch((e: unknown) => e);
        expect(error).toBeInstanceOf(ApiError);
        expect((error as ApiError).isFull).toBe(true);
        expect((error as ApiError).problem?.type).toBe(fullProblemType);
        expect(await storage.load()).toBeNull();
        expect(auth.state.status).toBe('signed-out');
    });

    it('tells the full problem apart from any other 403', () => {
        expect(new ApiError(403, fullProblem).isFull).toBe(true);
        expect(new ApiError(403, { ...fullProblem, type: 'https://tools.ietf.org/html/rfc9110#section-15.5.4' }).isFull).toBe(false);
        expect(new ApiError(403, null).isFull).toBe(false);
    });

    it('lets an existing account sign in again when Passel is full', async () => {
        const { fake, session, signIn } = setup();
        await signIn(session());
        fake.capacity = 1;
        await expect(signIn(session())).resolves.toMatchObject({ name: 'Sam Example' });
        await expect(signIn(session(), 'someone-new')).rejects.toMatchObject({ isFull: true });
    });

    it('refuses an ID token whose nonce is not the one sent', async () => {
        const { session } = setup();
        const auth = session();
        const error = await auth.signInWithGoogle(FakePassel.googleIdToken('sam', 'one'), 'another').catch((e: unknown) => e);
        expect(error).toMatchObject({ status: 401, isFull: false });
        expect(auth.state.status).toBe('signed-out');
    });

    it('refreshes after a 401, stores the rotated refresh token, and retries the request once', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        const first = (await storage.load())!;

        fake.expireAccessTokens();
        await client(auth).sendItem({ kind: 'note', text: 'After expiry' });

        const second = (await storage.load())!;
        expect(second.refreshToken).not.toBe(first.refreshToken);
        expect(second.accessToken).not.toBe(first.accessToken);
        expect(fake.authRequests).toEqual([{ kind: 'refresh', refreshToken: first.refreshToken }]);
        expect(fake.items('google:sam')).toHaveLength(1);
    });

    it('refreshes before a request when the access token is about to expire', async () => {
        const { fake, session, client, signIn, advance } = setup();
        const auth = session();
        await signIn(auth);
        advance(900_000 - 30_000);

        const seen: string[] = [];
        fake.intercept = (request) => {
            seen.push(new URL(request.url).pathname);
            return undefined;
        };
        await client(auth).me();
        expect(seen).toEqual(['/api/auth/refresh', '/api/me']);
    });

    it('runs one refresh for requests that get a 401 at the same time', async () => {
        const { fake, session, client, signIn } = setup();
        const auth = session();
        await signIn(auth);
        fake.expireAccessTokens();

        const api = client(auth);
        await Promise.all([api.me(), api.listItems(), api.sendItem({ kind: 'note', text: 'One' })]);
        expect(fake.authRequests.filter((r) => r.kind === 'refresh')).toHaveLength(1);
        expect(fake.installations()).toBe(1);
    });

    it('lets tabs that share the storage take turns, so the second adopts the first one’s refresh', async () => {
        const { fake, session, client, signIn } = setup();
        const tabA = session();
        await signIn(tabA);
        const tabB = session();
        await tabB.start();
        expect(tabB.state.status).toBe('signed-in');

        fake.expireAccessTokens();
        const refresh = hold(fake, isRefresh, 'after');
        const a = client(tabA).me();
        const b = client(tabB).me();
        await settle();
        expect(refresh.held).toBe(1);
        refresh.release();
        await Promise.all([a, b]);

        expect(fake.authRequests.filter((r) => r.kind === 'refresh')).toHaveLength(1);
        expect(fake.installations()).toBe(1);
        expect(tabB.state.status).toBe('signed-in');
    });

    it('signs out when a rotated refresh token is used again, as a stolen copy would be', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        const stolen = (await storage.load())!.refreshToken;
        fake.expireAccessTokens();
        await client(auth).me();

        // The thief presents the old token: the API revokes the installation.
        await fake.fetch(`${origin}/api/auth/refresh`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ refreshToken: stolen }),
        });
        expect(fake.installations()).toBe(0);

        const error = await client(auth).me().catch((e: unknown) => e);
        expect(error).toMatchObject({ status: 401 });
        expect(auth.state.status).toBe('signed-out');
        expect(await storage.load()).toBeNull();
    });

    it('signs out when a refresh gets a 401, such as after 90 days unused', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        fake.expireAccessTokens();
        fake.intercept = (request) => (isRefresh(request) ? new Response(null, { status: 401 }) : undefined);

        await expect(client(auth).me()).rejects.toMatchObject({ status: 401, isUnauthorized: true });
        expect(auth.state.status).toBe('signed-out');
        expect(await storage.load()).toBeNull();
        await expect(auth.authorization()).rejects.toMatchObject({ status: 401 });
    });

    it('never retries a request as another account that signed in meanwhile', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const tabA = session();
        await signIn(tabA, 'alice');
        const tabB = session();
        await tabB.start();

        // Alice's send is held until after tab B signs out and signs in as Bob.
        const send = hold(fake, (request) => request.method === 'POST' && new URL(request.url).pathname === '/api/items');
        const sending = client(tabA).sendItem({ kind: 'note', text: 'Alice’s note' });
        await settle();
        await tabB.signOut();
        await signIn(tabB, 'bob');
        storage.notify();
        await settle();
        send.release();

        await expect(sending).rejects.toMatchObject({ status: 401 });
        expect(fake.items('google:bob')).toHaveLength(0);
        expect(fake.items('google:alice')).toHaveLength(0);
        // Bob's sign-in is left as it is, and tab A follows it.
        const bob = (await storage.load())!.user;
        expect(tabA.state).toEqual({ status: 'signed-in', user: bob });
        expect(fake.installations('google:bob')).toBe(1);
    });

    it('never hands a late 401 another account’s refresh that is already running', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth, 'alice');
        const alice = (await storage.load())!;

        // Bob signs in, in this context, and his refresh is held in flight.
        await auth.signOut();
        await signIn(auth, 'bob');
        fake.expireAccessTokens();
        const refresh = hold(fake, isRefresh);
        const bobRequest = client(auth).me();
        await settle();
        expect(refresh.held).toBe(1);

        // Alice's send, made before the switch, gets its 401 now and joins the refresh that is running.
        const late = auth.refreshAfter(`Bearer ${alice.accessToken}`);
        refresh.release();
        await expect(late).resolves.toBeNull();
        await expect(bobRequest).resolves.toMatchObject({ id: expect.any(String) });
    });

    it('signs in a Google account whose name is outside Latin-1', async () => {
        const { session } = setup();
        const nonce = newNonce();
        const user = await session().signInWithGoogle(FakePassel.googleIdToken('li', nonce, '李明 🙂'), nonce);
        expect(user.name).toBe('李明 🙂');
    });

    it('gives up a refresh that gets no answer, so the lock is released and sign-out still works', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session(fake.fetch, { requestTimeoutMs: 20 });
        await signIn(auth);
        fake.expireAccessTokens();
        fake.intercept = (request) => (isRefresh(request) ? new Promise<Response>(() => {}) : undefined);

        await expect(client(auth).me()).rejects.toMatchObject({ status: 0, isTransient: true });
        expect(await storage.load()).not.toBeNull();
        await auth.signOut();
        expect(auth.state.status).toBe('signed-out');
    });

    it('signs out when the request is refused again with the refreshed token', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        fake.expireAccessTokens();
        // The installation is revoked between the refresh and the retry.
        fake.intercept = async (request, next) => {
            if (!isRefresh(request)) return undefined;
            const response = await next();
            fake.expireAccessTokens();
            return response;
        };

        await expect(client(auth).me()).rejects.toMatchObject({ status: 401 });
        expect(auth.state.status).toBe('signed-out');
        expect(await storage.load()).toBeNull();
    });

    it('keeps the tokens when a refresh gets no answer, and refreshes once it does', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        const before = (await storage.load())!;
        fake.expireAccessTokens();
        let down = true;
        fake.intercept = (request) => {
            if (down && isRefresh(request)) throw new TypeError('Failed to fetch');
            return undefined;
        };

        const error = await client(auth).sendItem({ kind: 'note', text: 'Offline' }).catch((e: unknown) => e);
        expect(error).toMatchObject({ status: 0, isTransient: true });
        expect(await storage.load()).toEqual(before);
        expect(auth.state.status).toBe('signed-in');

        down = false;
        await client(auth).me();
        expect((await storage.load())!.refreshToken).not.toBe(before.refreshToken);
    });

    it('signs out: forgets the tokens, revokes the installation, and refuses its access token from then on', async () => {
        const { fake, session, client, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        const stored = (await storage.load())!;

        await auth.signOut();
        expect(auth.state.status).toBe('signed-out');
        expect(await storage.load()).toBeNull();
        expect(fake.authRequests).toEqual([{ kind: 'sign-out', refreshToken: stored.refreshToken }]);
        expect(fake.installations()).toBe(0);

        const response = await fake.fetch(`${origin}/api/me`, { headers: { Authorization: `Bearer ${stored.accessToken}` } });
        expect(response.status).toBe(401);
        await expect(client(auth).me()).rejects.toMatchObject({ status: 401 });
    });

    it('signs out locally even when the API can’t be reached', async () => {
        const { fake, session, signIn, storage } = setup();
        const auth = session();
        await signIn(auth);
        fake.intercept = () => {
            throw new TypeError('Failed to fetch');
        };
        await auth.signOut();
        expect(auth.state.status).toBe('signed-out');
        expect(await storage.load()).toBeNull();
    });

    it('hears another context sign out through the storage', async () => {
        const { session, signIn, storage } = setup();
        const tabA = session();
        await signIn(tabA);
        const tabB = session();
        await tabB.start();

        await tabA.signOut();
        storage.notify();
        await settle();
        expect(tabB.state.status).toBe('signed-out');
    });

    it('lets no stale storage read undo a newer session', async () => {
        const { session, signIn, storage } = setup();
        const auth = session();
        await auth.start();
        // The first read after a change is slow and sees no session; the second, and a sign-in, are newer.
        const load = storage.load.bind(storage);
        let slow: (() => void) | null = null;
        storage.load = () => {
            if (slow === null) {
                const stale = Promise.resolve(null);
                return new Promise((resolve) => (slow = () => resolve(stale)));
            }
            return load();
        };
        storage.notify();
        await signIn(auth);
        slow!();
        await settle();
        expect(auth.state.status).toBe('signed-in');
    });

    it('signs out an earlier installation when it signs in over it', async () => {
        const { fake, session, signIn } = setup();
        const auth = session();
        await signIn(auth);
        await signIn(auth);
        await settle();
        expect(fake.installations()).toBe(1);
    });
});

describe('the event stream with Google sign-in', () => {
    it('reconnects with a fresh token after the access token’s expiry ends the stream', async () => {
        const { fake, session, client, signIn } = setup({ retryMs: 1 });
        const auth = session();
        await signIn(auth);
        const states: ConnectionState[] = [];
        const tokens: string[] = [];
        fake.intercept = (request) => {
            if (new URL(request.url).pathname === '/api/events') tokens.push(request.headers.get('Authorization')!);
            return undefined;
        };
        const stream = new EventStream({ api: client(auth), onEvent: () => {}, onStateChange: (s) => states.push(s), random: () => 0 });
        stream.start();
        await settle();
        expect(fake.openStreams('google:sam')).toBe(1);

        fake.expireAccessTokens();
        await settle(30);
        expect(fake.openStreams('google:sam')).toBe(1);
        // The expired token once more, refused with a 401, then the refreshed one.
        expect(tokens).toEqual([tokens[0], tokens[0], expect.not.stringMatching(tokens[0]!)]);
        expect(states).not.toContain('signed-out');
        stream.stop();
    });

    it('stops as signed out when the refresh is refused', async () => {
        const { fake, session, client, signIn } = setup();
        const auth = session();
        await signIn(auth);
        fake.expireAccessTokens();
        fake.intercept = (request) => (isRefresh(request) ? new Response(null, { status: 401 }) : undefined);

        const states: ConnectionState[] = [];
        const stream = new EventStream({ api: client(auth), onEvent: () => {}, onStateChange: (s) => states.push(s) });
        stream.start();
        await settle();
        expect(stream.state).toBe('signed-out');
        expect(auth.state.status).toBe('signed-out');
    });
});

describe('the development scheme', () => {
    it('never refreshes: a 401 stands', async () => {
        const fake = new FakePassel();
        const api = new ApiClient({ baseUrl: origin, user: 'not a valid name', fetch: fake.fetch, retryDelays: [] });
        await expect(api.me()).rejects.toMatchObject({ status: 401 });
        expect(fake.requests).toEqual(['GET /api/me']);
    });
});

describe('webStorageTokens', () => {
    function memoryStorage(): Storage {
        const map = new Map<string, string>();
        return {
            get length() {
                return map.size;
            },
            clear: () => map.clear(),
            getItem: (k) => map.get(k) ?? null,
            key: (i) => [...map.keys()][i] ?? null,
            removeItem: (k) => void map.delete(k),
            setItem: (k, v) => void map.set(k, v),
        };
    }

    it('keeps the session as JSON under one key, and reads nothing it can’t parse', async () => {
        const raw = memoryStorage();
        const tokens = webStorageTokens(raw);
        const session = { accessToken: 'a', accessTokenExpiresAt: 5, refreshToken: 'r', user: { id: 'u', name: null } };
        await tokens.save(session);
        expect(JSON.parse(raw.getItem('passel.session')!)).toEqual(session);
        expect(await tokens.load()).toEqual(session);

        raw.setItem('passel.session', '{not json');
        expect(await tokens.load()).toBeNull();
        raw.setItem('passel.session', JSON.stringify({ accessToken: 'a' }));
        expect(await tokens.load()).toBeNull();

        await tokens.clear();
        expect(raw.getItem('passel.session')).toBeNull();
    });

    it('hears the storage event for its key only', () => {
        const target = new EventTarget();
        const tokens = webStorageTokens(memoryStorage(), 'passel.session', target as unknown as Window);
        let heard = 0;
        const stop = tokens.watch!(() => heard++);
        const fire = (key: string | null) => {
            const event = new Event('storage') as Event & { key: string | null };
            Object.defineProperty(event, 'key', { value: key });
            target.dispatchEvent(event);
        };
        fire('passel.session');
        fire('something-else');
        fire(null);
        stop();
        fire('passel.session');
        expect(heard).toBe(2);
    });
});

describe('signInOutcome', () => {
    it('answers full for the signup cap’s 403, so the client shows the "Passel is full" page', async () => {
        const { fake, session } = setup();
        fake.capacity = 0;
        const nonce = newNonce();
        expect(await signInOutcome(session(), FakePassel.googleIdToken('sam', nonce), nonce)).toEqual({ kind: 'full' });
    });

    it('answers failed with a message for any other refusal, and signed-in with the user', async () => {
        const { session } = setup();
        const auth = session();
        expect(await signInOutcome(auth, 'not-a-google-token', newNonce())).toEqual({
            kind: 'failed',
            message: 'Passel didn’t accept the sign-in from Google. Try again.',
        });
        const nonce = newNonce();
        expect(await signInOutcome(auth, FakePassel.googleIdToken('sam', nonce, 'Sam'), nonce)).toMatchObject({
            kind: 'signed-in',
            user: { name: 'Sam' },
        });
    });

    it('says when Passel can’t be reached', async () => {
        const storage = new MemoryTokenStorage();
        const auth = new AuthSession({ storage, fetch: () => Promise.reject(new TypeError('Failed to fetch')) });
        expect(await signInOutcome(auth, 'token', 'nonce')).toEqual({ kind: 'failed', message: 'Can’t reach Passel. Try again in a moment.' });
    });
});
