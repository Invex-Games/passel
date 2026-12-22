import { describe, expect, it } from 'vitest';
import { ApiClient, ApiError, isValidDevUser } from '../src/api.ts';
import { origin, setup } from './helpers.ts';

describe('ApiClient', () => {
    it('signs in as dev by default', async () => {
        const { fake, api } = setup();
        let auth: string | null = null;
        fake.intercept = (request) => {
            auth = request.headers.get('Authorization');
            return undefined;
        };
        expect((await api.me()).name).toBe('dev');
        expect(auth).toBe('Dev dev');
    });

    it('signs in as the configured user, who has their own items', async () => {
        const { fake, api } = setup({ user: 'alice' });
        await api.sendItem({ kind: 'note', text: 'mine' });
        expect(fake.items('alice')).toHaveLength(1);
        expect(fake.items('dev')).toHaveLength(0);
    });

    it('calls relative paths when it has no base address', async () => {
        const urls: string[] = [];
        const api = new ApiClient({
            fetch: async (input) => {
                urls.push(String(input));
                return Response.json({ id: 'u1', name: 'dev' });
            },
        });
        await api.me();
        expect(urls).toEqual(['/api/me']);
    });

    it('pages through the feed, newest first', async () => {
        const { fake, api } = setup();
        for (let i = 1; i <= 5; i++) fake.store('dev', { kind: 'note', text: `note ${i}` });

        const first = await api.listItems({ limit: 2 });
        expect(first.items.map((i) => (i.kind === 'note' ? i.text : ''))).toEqual(['note 5', 'note 4']);
        const second = await api.listItems({ limit: 2, cursor: first.nextCursor });
        const third = await api.listItems({ limit: 2, cursor: second.nextCursor });
        expect(third.items).toHaveLength(1);
        expect(third.nextCursor).toBeNull();
    });

    it('skips items of a kind it does not know, and items it cannot read', async () => {
        const api = new ApiClient({
            fetch: async () =>
                Response.json({
                    items: [
                        { kind: 'voice', id: 'v1', createdAt: '2026-12-17T10:15:30.123Z', seconds: 12 },
                        { kind: 'file', id: 'f1', createdAt: '2026-12-17T10:15:30.123Z', name: 'a.pdf' },
                        { kind: 'note', id: 'n1', createdAt: 'not a time', text: 'unreadable' },
                        { kind: 'link', id: 'l1', createdAt: '2026-12-17T10:15:30.123Z', url: 'https://example.com/', title: null, extra: 1 },
                    ],
                    nextCursor: null,
                }),
        });
        const page = await api.listItems();
        expect(page.items).toEqual([{ kind: 'link', id: 'l1', createdAt: '2026-12-17T10:15:30.123Z', url: 'https://example.com/', title: null }]);
    });

    it('sends a note and a link', async () => {
        const { api } = setup();
        const note = await api.sendItem({ kind: 'note', text: 'Pick up milk\nand bread' });
        expect(note).toMatchObject({ kind: 'note', text: 'Pick up milk\nand bread' });
        const link = await api.sendItem({ kind: 'link', url: 'https://example.com/' });
        expect(link).toMatchObject({ kind: 'link', url: 'https://example.com/', title: null });
    });

    it('reports a validation problem with its message', async () => {
        const { api } = setup();
        const error = await api.sendItem({ kind: 'note', text: '   ' }).catch((e: unknown) => e);
        expect(error).toBeInstanceOf(ApiError);
        expect((error as ApiError).status).toBe(400);
        expect((error as ApiError).problem?.errors?.text).toHaveLength(1);
    });

    it('follows .NET on what counts as whitespace only', async () => {
        const { api } = setup();
        await expect(api.sendItem({ kind: 'note', text: '\uFEFF' })).resolves.toMatchObject({ text: '\uFEFF' });
        await expect(api.sendItem({ kind: 'note', text: '\u0085\u2028 ' })).rejects.toMatchObject({ status: 400 });
        await expect(api.sendItem({ kind: 'link', url: 'https://example.com/', title: '\u3000' })).rejects.toMatchObject({ status: 400 });
    });

    it('refuses a body that is JSON but not an object', async () => {
        const { fake } = setup();
        for (const body of ['null', '[]', '42']) {
            const response = await fake.fetch(origin + '/api/items', {
                method: 'POST',
                headers: { Authorization: 'Dev dev', 'Content-Type': 'application/json' },
                body,
            });
            expect(response.status).toBe(400);
        }
    });

    it('reports a send whose success could not be read as an unknown outcome', async () => {
        const { fake, api } = setup();
        fake.intercept = () => new Response('{"kind":', { status: 201, headers: { 'Content-Type': 'application/json' } });
        const error = (await api.sendItem({ kind: 'note', text: 'maybe' }).catch((e: unknown) => e)) as ApiError;
        expect(error).toMatchObject({ status: 201, outcomeUnknown: true });
        expect(new ApiError(400, null).outcomeUnknown).toBe(false);
        expect(new ApiError(503, null).outcomeUnknown).toBe(true);
    });

    it('treats a 401 with an empty body as signed out', async () => {
        const { api } = setup({ user: 'not valid!' });
        const error = (await api.me().catch((e: unknown) => e)) as ApiError;
        expect(error.isUnauthorized).toBe(true);
        expect(error.problem).toBeNull();
    });

    it('retries a GET after a 5xx or no response', async () => {
        const { fake, api } = setup();
        const failures = [503, 0];
        fake.intercept = () => {
            const status = failures.shift();
            if (status === undefined) return undefined;
            if (status === 0) throw new TypeError('Failed to fetch');
            return new Response(null, { status });
        };
        await expect(api.listItems()).resolves.toEqual({ items: [], nextCursor: null });
        expect(fake.requests).toHaveLength(3);
    });

    it('gives up on a GET after its retries', async () => {
        const { fake, api } = setup();
        fake.intercept = () => new Response(null, { status: 500 });
        await expect(api.listItems()).rejects.toMatchObject({ status: 500 });
        expect(fake.requests).toHaveLength(4);
    });

    it('does not retry a GET that got a 4xx', async () => {
        const { fake, api } = setup();
        await expect(api.listItems({ cursor: 'nonsense' })).rejects.toMatchObject({ status: 400 });
        expect(fake.requests).toHaveLength(1);
    });

    it('never retries a send', async () => {
        const { fake, api } = setup();
        fake.intercept = () => new Response(null, { status: 503 });
        await expect(api.sendItem({ kind: 'note', text: 'once' })).rejects.toMatchObject({ status: 503, isTransient: true });
        expect(fake.requests).toEqual(['POST /api/items']);
    });

    it('reports a send with no response as status 0', async () => {
        const { fake, api } = setup();
        fake.intercept = () => {
            throw new TypeError('Failed to fetch');
        };
        await expect(api.sendItem({ kind: 'note', text: 'once' })).rejects.toMatchObject({ status: 0 });
    });

    it('retries a DELETE, and counts a 404 as deleted', async () => {
        const { fake, api } = setup();
        const item = fake.store('dev', { kind: 'note', text: 'bye' });
        let first = true;
        fake.intercept = () => {
            if (!first) return undefined;
            first = false;
            return new Response(null, { status: 502 });
        };
        await api.deleteItem(item.id);
        expect(fake.items('dev')).toEqual([]);
        await expect(api.deleteItem(item.id)).resolves.toBeUndefined();
        await expect(api.deleteItem('not-an-id!')).resolves.toBeUndefined();
    });

    it('sends Last-Event-ID when opening the stream after an id', async () => {
        const { fake, api } = setup();
        let header: string | null = null;
        fake.intercept = (request) => {
            header = request.headers.get('Last-Event-ID');
            return undefined;
        };
        const controller = new AbortController();
        await api.openEvents({ lastEventId: '42', signal: controller.signal });
        controller.abort();
        expect(header).toBe('42');
    });

    it('sends an id with characters past U+00FF as its UTF-8 bytes, as EventSource does', async () => {
        const { fake, api } = setup();
        let header: string | null = null;
        fake.intercept = (request) => {
            header = request.headers.get('Last-Event-ID');
            return undefined;
        };
        const controller = new AbortController();
        await api.openEvents({ lastEventId: '\u4E8B\u4EF617', signal: controller.signal });
        controller.abort();
        const bytes = Uint8Array.from(header!, (c: string) => c.charCodeAt(0));
        expect(new TextDecoder().decode(bytes)).toBe('\u4E8B\u4EF617');
    });

    it('drops trailing slashes from the base address, quickly even for a long run of them', () => {
        expect(new ApiClient({ baseUrl: 'https://passel.link//' }).baseUrl).toBe('https://passel.link');
        expect(new ApiClient({ baseUrl: '/' }).baseUrl).toBe('');
        const started = performance.now();
        expect(new ApiClient({ baseUrl: 'x' + '/'.repeat(100_000) + 'y' }).baseUrl).toHaveLength(100_002);
        expect(performance.now() - started).toBeLessThan(1000);
    });

    it('stops waiting to retry when aborted', async () => {
        const fakeFetch = async () => new Response(null, { status: 503 });
        const api = new ApiClient({ baseUrl: origin, fetch: fakeFetch, retryDelays: [60_000] });
        const controller = new AbortController();
        const result = api.listItems({ signal: controller.signal }).catch((e: unknown) => e);
        controller.abort();
        expect(await result).toMatchObject({ name: 'AbortError' });
    });
});

describe('isValidDevUser', () => {
    it('follows the contract', () => {
        expect(isValidDevUser('dev')).toBe(true);
        expect(isValidDevUser('a.b_c-D9')).toBe(true);
        expect(isValidDevUser('')).toBe(false);
        expect(isValidDevUser('x'.repeat(65))).toBe(false);
        expect(isValidDevUser('no spaces')).toBe(false);
    });
});
