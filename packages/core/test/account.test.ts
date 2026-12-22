import { describe, expect, it } from 'vitest';
import { ApiClient, ApiError, attachmentFileName, defaultExportFileName, defaultFilesExportName } from '../src/api.ts';
import { AuthSession, localLock, MemoryTokenStorage, newNonce } from '../src/auth.ts';
import { FeedStore } from '../src/feed.ts';
import { FakePassel } from '../testing/fake-server.ts';
import deleteFixture from '../../../docs/api/fixtures/account/delete.json' with { type: 'json' };
import exportFixture from '../../../docs/api/fixtures/account/export.json' with { type: 'json' };
import { origin, settle, setup } from './helpers.ts';

const isDeleteMe = (request: Request) => request.method === 'DELETE' && new URL(request.url).pathname === '/api/me';

/** A fake API, and a Google sign-in on one device with a client of it. */
async function signedIn(fake = new FakePassel({ retryMs: 0 }), subject = 'sam', now: () => number = Date.now) {
    const storage = new MemoryTokenStorage();
    const auth = new AuthSession({ baseUrl: origin, storage, lock: localLock(), fetch: fake.fetch, now });
    const api = new ApiClient({ baseUrl: origin, credentials: auth, fetch: fake.fetch, retryDelays: [0, 0, 0], random: () => 0 });
    const nonce = newNonce();
    const user = await auth.signInWithGoogle(FakePassel.googleIdToken(subject, nonce, 'Sam Example'), nonce);
    return { fake, storage, auth, api, user };
}

describe('deleting the account', () => {
    it('sends the fixture’s body with the caller’s own id, and the fake deletes the user and their items', async () => {
        const { fake, api } = setup();
        fake.store('dev', { kind: 'note', text: 'mine' });
        const me = await api.me();
        let body: unknown;
        fake.intercept = async (request) => {
            if (isDeleteMe(request)) body = await request.clone().json();
            return undefined;
        };

        await api.deleteAccount(me.id);
        expect(body).toEqual({ ...deleteFixture, userId: me.id });
        expect(fake.hasUser('dev')).toBe(false);
    });

    it('answers 400 and deletes nothing when the id is not the caller’s', async () => {
        const { fake, api } = setup();
        fake.store('dev', { kind: 'note', text: 'mine' });
        await api.me();

        const error = await api.deleteAccount(deleteFixture.userId).catch((e: unknown) => e);
        expect(error).toBeInstanceOf(ApiError);
        expect(error).toMatchObject({ status: 400, problem: { errors: { userId: expect.any(Array) } } });
        expect(fake.items('dev')).toHaveLength(1);
    });

    it('under the development scheme, the next request creates a new, empty user', async () => {
        const { fake, api } = setup();
        fake.store('dev', { kind: 'note', text: 'mine' });
        const before = await api.me();
        await api.deleteAccount(before.id);

        const after = await api.me();
        expect(after.id).not.toBe(before.id);
        expect((await api.listItems()).items).toEqual([]);
    });

    it('revokes every token of the account, on every device, and frees its place', async () => {
        const fake = new FakePassel({ retryMs: 0 });
        const phone = await signedIn(fake);
        const laptop = await signedIn(fake);
        fake.capacity = 1;
        expect(fake.installations('google:sam')).toBe(2);

        await laptop.api.deleteAccount(laptop.user.id);
        expect(fake.installations('google:sam')).toBe(0);

        // The other device's access token is refused, and so is its refresh: it signs out.
        await expect(phone.api.me()).rejects.toMatchObject({ status: 401 });
        expect(phone.auth.state.status).toBe('signed-out');
        expect(await phone.storage.load()).toBeNull();

        // The place is free, and signing in again makes a new, empty account.
        const again = await signedIn(fake);
        expect(again.user.id).not.toBe(laptop.user.id);
        expect((await again.api.listItems()).items).toEqual([]);
    });

    it('ends the account’s open streams, and a feed elsewhere, such as the extension’s, shows it signed out', async () => {
        const fake = new FakePassel({ retryMs: 0 });
        const extension = await signedIn(fake);
        const web = await signedIn(fake);
        const feed = new FeedStore({ api: extension.api, random: () => 0 });
        feed.start();
        await settle();
        expect(feed.state.status).toBe('ready');
        expect(fake.openStreams('google:sam')).toBe(1);

        await web.api.deleteAccount(web.user.id);
        expect(fake.openStreams('google:sam')).toBe(0);
        await settle(30);

        expect(feed.state.status).toBe('signed-out');
        expect(extension.auth.state.status).toBe('signed-out');
        expect(await extension.storage.load()).toBeNull();
        feed.stop();
    });

    it('retries after no response, and counts the retry’s 401 as done', async () => {
        const { fake, api } = await signedIn();
        let attempts = 0;
        fake.intercept = async (request, next) => {
            if (!isDeleteMe(request)) return undefined;
            attempts++;
            // The first attempt deletes the account, but its answer is lost.
            if (attempts === 1) {
                await next();
                return new Response(null, { status: 503 });
            }
            return undefined;
        };

        await expect(api.deleteAccount((await api.me()).id)).resolves.toBeUndefined();
        expect(attempts).toBe(2);
        expect(fake.hasUser('google:sam')).toBe(false);
    });

    it('does not count a 401 as done when only the refresh failed, and no DELETE was sent', async () => {
        // The client's clock moves past the access token's expiry, so it refreshes before sending anything.
        let time = Date.now();
        const { fake, api, user } = await signedIn(undefined, 'sam', () => time);
        time += 3_600_000;
        let refreshes = 0;
        fake.intercept = (request) => {
            if (new URL(request.url).pathname !== '/api/auth/refresh') return undefined;
            // The first refresh gets no answer; the next is refused, as after a sign-out elsewhere.
            return ++refreshes === 1 ? new Response(null, { status: 503 }) : new Response(null, { status: 401 });
        };

        await expect(api.deleteAccount(user.id)).rejects.toMatchObject({ status: 401 });
        expect(fake.requests.filter((r) => r === 'DELETE /api/me')).toEqual([]);
        expect(fake.hasUser('google:sam')).toBe(true);
    });

    it('does not count a 401 as done after a DELETE that was refused, not lost', async () => {
        const { fake, api, user } = await signedIn();
        let deletes = 0;
        fake.intercept = (request) => {
            if (!isDeleteMe(request)) return undefined;
            // The first DELETE is refused before it acts; then the refresh gets no answer, then it is refused.
            deletes++;
            return new Response(null, { status: 401 });
        };
        let refreshes = 0;
        const previous = fake.intercept;
        fake.intercept = (request, next) => {
            if (new URL(request.url).pathname === '/api/auth/refresh')
                return ++refreshes === 1 ? new Response(null, { status: 503 }) : new Response(null, { status: 401 });
            return previous(request, next);
        };

        await expect(api.deleteAccount(user.id)).rejects.toMatchObject({ status: 401 });
        expect(deletes).toBeGreaterThan(0);
        expect(fake.hasUser('google:sam')).toBe(true);
    });

    it('counts a retry’s 401 as done without refreshing, when the refresh would get no answer', async () => {
        const { fake, storage, api, user } = await signedIn();
        let deletes = 0;
        let refreshes = 0;
        fake.intercept = async (request, next) => {
            const path = new URL(request.url).pathname;
            if (path === '/api/auth/refresh') {
                refreshes++;
                return new Response(null, { status: 503 });
            }
            if (isDeleteMe(request) && ++deletes === 1) {
                await next();
                return new Response(null, { status: 503 });
            }
            return undefined;
        };

        await expect(api.deleteAccount(user.id)).resolves.toBeUndefined();
        expect(deletes).toBe(2);
        expect(refreshes).toBe(0);
        // The tokens are the caller's to forget, as the web app does with forgetDeleted.
        expect(await storage.load()).not.toBeNull();
    });

    it('forgets the deleted account’s tokens, but not another account’s that signed in meanwhile', async () => {
        const { auth, storage, user } = await signedIn();
        const nonce = newNonce();
        const other = await auth.signInWithGoogle(FakePassel.googleIdToken('alex', nonce, 'Alex'), nonce);

        await auth.forgetDeleted(user.id);
        expect(auth.state).toMatchObject({ status: 'signed-in', user: { id: other.id } });
        expect((await storage.load())?.user.id).toBe(other.id);

        await auth.forgetDeleted(other.id);
        expect(auth.state.status).toBe('signed-out');
        expect(await storage.load()).toBeNull();
    });

    it('does not count a 401 on the first attempt as done', async () => {
        const { fake, auth, api, user } = await signedIn();
        await auth.signOut();
        await expect(api.deleteAccount(user.id)).rejects.toMatchObject({ status: 401 });
        expect(fake.hasUser('google:sam')).toBe(true);
    });
});

describe('exporting the account', () => {
    it('answers the export as the API sent it, with the API’s file name', async () => {
        const { fake, api } = setup();
        fake.store('dev', { kind: 'link', url: 'https://example.com/article?id=42', title: 'An example article' });
        fake.store('dev', { kind: 'note', text: 'Pick up milk' });
        const me = await api.me();

        const { body, fileName } = await api.exportAccount();
        expect(fileName).toMatch(/^passel-export-\d{4}-\d{2}-\d{2}\.json$/);
        expect(body.type).toBe('application/json');
        const document = JSON.parse(await body.text()) as typeof exportFixture;
        expect(Object.keys(document).sort()).toEqual(Object.keys(exportFixture).sort());
        expect(document.user).toEqual({ id: me.id, name: 'dev' });
        expect(document.items.map((i) => i.kind)).toEqual(exportFixture.items.map((i) => i.kind));
    });

    it('holds only the caller’s own items', async () => {
        const { fake, api } = setup();
        fake.store('alice', { kind: 'note', text: 'not mine' });
        const { body } = await api.exportAccount();
        expect(JSON.parse(await body.text())).toMatchObject({ items: [] });
    });

    it('names the file by today’s UTC date when the API gives no usable name', async () => {
        const api = new ApiClient({
            fetch: async () => new Response('{}', { headers: { 'Content-Disposition': 'attachment; filename="../../evil.sh"' } }),
        });
        expect((await api.exportAccount()).fileName).toBe(defaultExportFileName(new Date()));
    });

    it('retries a server fault, as any GET', async () => {
        const { fake, api } = setup();
        let attempts = 0;
        fake.intercept = (request) =>
            new URL(request.url).pathname === '/api/me/export' && ++attempts === 1 ? new Response(null, { status: 502 }) : undefined;
        await api.exportAccount();
        expect(attempts).toBe(2);
    });
});

describe('attachmentFileName', () => {
    it('reads a quoted or a bare export file name', () => {
        expect(attachmentFileName('attachment; filename="passel-export-2026-12-21.json"')).toBe('passel-export-2026-12-21.json');
        expect(attachmentFileName('attachment; filename=passel-export-2026-12-21.json')).toBe('passel-export-2026-12-21.json');
        expect(attachmentFileName("attachment; filename=passel-export-2026-12-21.json; filename*=UTF-8''x")).toBe(
            'passel-export-2026-12-21.json',
        );
    });

    it('refuses anything that is not an export’s name', () => {
        expect(attachmentFileName(null)).toBeNull();
        expect(attachmentFileName('attachment')).toBeNull();
        expect(attachmentFileName('attachment; filename="report.exe"')).toBeNull();
        expect(attachmentFileName('attachment; filename="passel-export-../x.json"')).toBeNull();
    });

    it('names the default file by the UTC date', () => {
        expect(defaultExportFileName(new Date('2026-12-21T23:30:00-05:00'))).toBe('passel-export-2026-12-22.json');
        expect(defaultFilesExportName(new Date('2026-12-21T23:30:00-05:00'))).toBe('passel-files-2026-12-22.zip');
    });
});
