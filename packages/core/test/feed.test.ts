import { afterEach, describe, expect, it, vi } from 'vitest';
import { FeedStore, type FeedState } from '../src/feed.ts';
import type { Item } from '../src/types.ts';
import { ApiClient } from '../src/api.ts';
import { hold, isDelete, isFirstPage, isOlderPage, isSend, isStream, origin, settle, setup } from './helpers.ts';

function feed(options: { user?: string; pageSize?: number; now?: () => number } = {}) {
    const { fake, api } = setup({ user: options.user });
    const store = new FeedStore({ api, pageSize: options.pageSize, random: () => 0, now: options.now });
    const texts = () => store.state.items.map((item) => (item.kind === 'note' ? item.text : (item.kind === 'link' ? item.url : item.name)));
    return { fake, api, store, texts };
}

const note = (text: string) => ({ kind: 'note' as const, text });

const page = (items: readonly Item[], nextCursor: string | null = null) => Response.json({ items, nextCursor });

describe('FeedStore', () => {
    afterEach(() => {
        vi.useRealTimers();
    });

    it('opens the stream first, and loads the feed when resync arrives', async () => {
        const { fake, store, texts } = feed();
        fake.store('dev', note('older'));
        fake.store('dev', note('newer'));
        expect(store.state.status).toBe('loading');

        store.start();
        await settle();
        expect(fake.requests.slice(0, 2)).toEqual(['GET /api/events', 'GET /api/items']);
        expect(store.state.status).toBe('ready');
        expect(store.state.connection).toBe('open');
        expect(texts()).toEqual(['newer', 'older']);
        store.stop();
    });

    it('follows the store contract', async () => {
        const { store } = feed();
        const seen: FeedState[] = [];
        const unsubscribe = store.subscribe((state) => seen.push(state));
        expect(seen).toHaveLength(1);
        store.start();
        await settle();
        unsubscribe();
        const count = seen.length;
        store.stop();
        expect(seen.length).toBe(count);
        expect(seen.at(-1)?.status).toBe('ready');
    });

    it('adds created items at the top and removes deleted ones', async () => {
        const { fake, store, texts } = feed();
        const first = fake.store('dev', note('first'));
        store.start();
        await settle();

        fake.create('dev', note('second'));
        await settle();
        expect(texts()).toEqual(['second', 'first']);

        fake.remove('dev', first.id);
        fake.emit('dev', 'item-deleted', { id: 'already-gone' });
        await settle();
        expect(texts()).toEqual(['second']);
        store.stop();
    });

    it('shows its own send once, in whichever order the response and the event arrive', async () => {
        const { fake, store, texts } = feed();
        store.start();
        await settle();

        const result = await store.send(note('mine'));
        await settle();
        expect(result.ok).toBe(true);
        expect(texts()).toEqual(['mine']);

        const held = hold(fake, isSend, 'after');
        const sending = store.send(note('again'));
        await settle();
        expect(texts()).toEqual(['again', 'mine']);
        held.release();
        await sending;
        expect(texts()).toEqual(['again', 'mine']);
        store.stop();
    });

    it('reports a failed send without retrying it', async () => {
        const { fake, store } = feed();
        store.start();
        await settle();
        fake.intercept = (request) => (isSend(request) ? new Response(null, { status: 503 }) : undefined);
        const result = await store.send(note('lost?'));
        expect(result).toMatchObject({ ok: false, error: { status: 503 } });
        expect(fake.requests.filter((r) => r === 'POST /api/items')).toHaveLength(1);
        store.stop();
    });

    describe('resync', () => {
        it('holds back events during the fetch, then applies them over the page', async () => {
            const { fake, store, texts } = feed();
            const kept = fake.store('dev', note('kept'));
            const gone = fake.store('dev', note('gone'));
            const created = { kind: 'note', id: 'c1', createdAt: '2026-12-17T10:15:30.123Z', text: 'created' } as const;

            // The page is read before the events happen, so it still has `gone` and already has `created`.
            const stale = [created, gone, kept];
            const held = hold(fake, isFirstPage);
            fake.intercept = ((inner) => async (request, next) => {
                const response = await inner!(request, next);
                return isFirstPage(request) ? page(stale) : response;
            })(fake.intercept);

            store.start();
            await settle();
            fake.emit('dev', 'item-created', created);
            fake.emit('dev', 'item-deleted', { id: gone.id });
            await settle();
            expect(store.state.status).toBe('loading');
            expect(texts()).toEqual([]);

            held.release();
            await settle();
            expect(texts()).toEqual(['created', 'kept']);
            store.stop();
        });

        it('starts again when another resync arrives during the fetch', async () => {
            const { fake, store, texts } = feed();
            fake.store('dev', note('one'));
            const held = hold(fake, isFirstPage);
            store.start();
            await settle();
            expect(held.held).toBe(1);

            fake.create('dev', note('two'));
            fake.emit('dev', 'resync', {});
            await settle();
            expect(held.held).toBe(2);

            held.release(); // the abandoned fetch
            held.release();
            await settle();
            expect(texts()).toEqual(['two', 'one']);
            expect(store.state.status).toBe('ready');
            store.stop();
        });

        it('discards the events held back before a second resync', async () => {
            const { fake, store, texts } = feed();
            let pages = 0;
            const held = hold(fake, isFirstPage);
            fake.intercept = ((inner) => async (request, next) => {
                const response = await inner!(request, next);
                return isFirstPage(request) && ++pages === 2 ? page([]) : response;
            })(fake.intercept);

            store.start();
            await settle();
            // An event the second page doesn't have: held back by the first resync, then discarded by the second.
            fake.emit('dev', 'item-created', { kind: 'note', id: 'x1', createdAt: '2026-12-17T10:15:30.123Z', text: 'stale' });
            fake.emit('dev', 'resync', {});
            await settle();
            held.release();
            held.release();
            await settle();
            expect(texts()).toEqual([]);
            store.stop();
        });

        it('retries a failed fetch with backoff, still holding events back', async () => {
            vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
            const { fake, store, texts } = feed();
            let failing = true;
            fake.intercept = (request) => (isFirstPage(request) && failing ? new Response(null, { status: 500 }) : undefined);

            const flush = async () => {
                for (let i = 0; i < 10; i++) await vi.advanceTimersByTimeAsync(1);
            };
            store.start();
            await flush();
            expect(store.state.error?.status).toBe(500);
            fake.create('dev', note('during'));
            await flush();
            expect(texts()).toEqual([]);

            failing = false;
            await vi.advanceTimersByTimeAsync(1000);
            expect(store.state.status).toBe('ready');
            expect(store.state.error).toBeNull();
            expect(texts()).toEqual(['during']);
            store.stop();
        });

        it('applies a fetch that finishes after the stream dropped', async () => {
            const { fake, store, texts } = feed();
            fake.store('dev', note('there'));
            const held = hold(fake, isFirstPage);
            store.start();
            await settle();
            fake.closeStreams();
            await settle();
            expect(store.state.connection).toBe('waiting');
            held.release();
            await settle();
            expect(texts()).toEqual(['there']);
            expect(store.state.status).toBe('ready');
            store.stop();
        });
    });

    describe('late responses', () => {
        it('leaves out a sent item that was deleted before the response arrived', async () => {
            const { fake, store, texts } = feed();
            store.start();
            await settle();

            const held = hold(fake, isSend, 'after');
            const sending = store.send(note('short-lived'));
            await settle();
            const [item] = fake.items('dev');
            fake.remove('dev', item!.id);
            await settle();
            held.release();
            expect(await sending).toMatchObject({ ok: true });
            expect(texts()).toEqual([]);
            store.stop();
        });

        it('reports a send across a resync, but lets the resync decide the list', async () => {
            const { fake, store, texts } = feed();
            store.start();
            await settle();

            // The item was stored, then deleted by another client while this one's stream was down.
            const orphan = { kind: 'note', id: 'o1', createdAt: '2026-12-17T10:15:30.123Z', text: 'orphan' } as const;
            const sent = hold(fake, isSend);
            fake.intercept = ((inner) => async (request, next) => {
                await inner!(request, next);
                return isSend(request) ? Response.json(orphan, { status: 201 }) : undefined;
            })(fake.intercept);

            const sending = store.send(note('orphan'));
            await settle();
            fake.emit('dev', 'resync', {});
            await settle();
            sent.release();
            expect(await sending).toMatchObject({ ok: true, item: orphan });
            expect(texts()).toEqual([]);
            store.stop();
        });

        it('discards an older page when a resync arrives', async () => {
            const { fake, store, texts } = feed({ pageSize: 2 });
            for (const text of ['1', '2', '3', '4']) fake.store('dev', note(text));
            store.start();
            await settle();
            expect(texts()).toEqual(['4', '3']);

            const held = hold(fake, isOlderPage);
            const loading = store.loadOlder();
            await settle();
            expect(store.state.loadingOlder).toBe(true);
            fake.emit('dev', 'resync', {});
            await settle();
            held.release();
            await loading;
            await settle();
            expect(store.state.loadingOlder).toBe(false);
            expect(texts()).toEqual(['4', '3']);
            store.stop();
        });
    });

    describe('older pages', () => {
        it('appends the next page until the last', async () => {
            const { fake, store, texts } = feed({ pageSize: 2 });
            for (const text of ['1', '2', '3']) fake.store('dev', note(text));
            store.start();
            await settle();
            await store.loadOlder();
            expect(texts()).toEqual(['3', '2', '1']);
            expect(store.state.nextCursor).toBeNull();
            await store.loadOlder();
            expect(fake.requests.filter((r) => r.includes('cursor='))).toHaveLength(1);
            store.stop();
        });

        it('replaces items it already has, and leaves out items deleted during the fetch', async () => {
            const { fake, store, texts } = feed({ pageSize: 2 });
            for (const text of ['1', '2', '3', '4']) fake.store('dev', note(text));
            store.start();
            await settle();
            const [four, three, two, one] = fake.items('dev');

            const held = hold(fake, isOlderPage);
            fake.intercept = ((inner) => async (request, next) => {
                await inner!(request, next);
                return isOlderPage(request) ? page([{ ...three!, text: '3 again' } as Item, two!, one!]) : undefined;
            })(fake.intercept);

            const loading = store.loadOlder();
            await settle();
            fake.remove('dev', two!.id);
            await settle();
            held.release();
            await loading;
            expect(texts()).toEqual(['4', '3 again', '1']);
            expect(four).toBeDefined();
            store.stop();
        });
    });

    describe('deleting', () => {
        /** A feed on screen with two notes, the newer one first. */
        async function twoNotes(options: { pageSize?: number; now?: () => number } = {}) {
            const { fake, store, texts } = feed(options);
            const kept = fake.store('dev', note('kept'));
            const item = fake.store('dev', note('unwanted'));
            store.start();
            await settle();
            return { fake, store, texts, kept, item };
        }

        const deletes = (requests: readonly string[]) => requests.filter((r) => r.startsWith('DELETE'));

        it('keeps the item, marked, until the API confirms, and asks only once', async () => {
            const { fake, store, texts, item } = await twoNotes();
            const held = hold(fake, isDelete);
            const deleting = store.delete(item.id);
            void store.delete(item.id);
            await settle();
            expect(texts()).toEqual(['unwanted', 'kept']);
            expect(store.state.deletions.get(item.id)).toEqual({ phase: 'deleting', message: null, retryAt: null });
            expect(held.held).toBe(1);

            held.release();
            await deleting;
            expect(texts()).toEqual(['kept']);
            expect(store.state.deletions.size).toBe(0);
            expect(store.state.deleted.has(item.id)).toBe(true);

            // Gone already: there is nothing to ask for.
            await store.delete(item.id);
            expect(deletes(fake.requests)).toHaveLength(1);
            store.stop();
        });

        it('removes the item on the API’s word alone while the stream is down', async () => {
            const { fake, store, texts, item } = await twoNotes();
            fake.intercept = (request) => (isStream(request) ? new Response(null, { status: 503 }) : undefined);
            fake.closeStreams();
            await settle();
            expect(store.state.connection).toBe('waiting');
            const pages = fake.requests.filter((r) => r === 'GET /api/items').length;

            await store.delete(item.id);
            expect(texts()).toEqual(['kept']);
            expect(fake.openStreams()).toBe(0);
            expect(fake.requests.filter((r) => r === 'GET /api/items')).toHaveLength(pages);
            store.stop();
        });

        it('removes the item on the stream’s word, whatever becomes of the answer', async () => {
            const { fake, store, texts, item } = await twoNotes();
            const held = hold(fake, isDelete, 'after');
            fake.intercept = ((inner) => async (request, next) => {
                await inner!(request, next);
                if (isDelete(request)) throw new TypeError('Failed to fetch');
                return undefined;
            })(fake.intercept);

            const deleting = store.delete(item.id);
            await settle();
            // The API deleted it, but its answer isn't here yet, and never will be.
            expect(texts()).toEqual(['kept']);
            for (let i = 0; i < 4; i++) {
                held.release();
                await settle();
            }
            await deleting;
            expect(store.state.deletions.size).toBe(0);
            expect(texts()).toEqual(['kept']);
            store.stop();
        });

        it('counts an item that is already gone as deleted', async () => {
            const { fake, store, texts, item } = await twoNotes();
            fake.intercept = (request) => (isDelete(request) ? Response.json({ status: 404 }, { status: 404 }) : undefined);
            await store.delete(item.id);
            expect(texts()).toEqual(['kept']);
            store.stop();
        });

        it.each([
            ['no connection', () => { throw new TypeError('Failed to fetch'); }, 'Couldn’t delete it. Check your connection, then try again.', 4],
            ['a server fault', () => new Response(null, { status: 503 }), 'Couldn’t delete it. Check your connection, then try again.', 4],
            ['any other refusal', () => new Response(null, { status: 403 }), 'Couldn’t delete it. Try again.', 1],
        ])('keeps the item after %s, says so, and deletes it when asked again', async (_, answer: () => Response, message, requests) => {
            const { fake, store, texts, item } = await twoNotes();
            fake.intercept = (request) => (isDelete(request) ? answer() : undefined);
            await store.delete(item.id);
            expect(deletes(fake.requests)).toHaveLength(requests);
            expect(texts()).toEqual(['unwanted', 'kept']);
            expect(store.state.deletions.get(item.id)).toEqual({ phase: 'failed', message, retryAt: null });

            fake.intercept = null;
            await store.delete(item.id);
            expect(texts()).toEqual(['kept']);
            expect(store.state.deletions.size).toBe(0);
            store.stop();
        });

        it('says how long to wait after a 429', async () => {
            const { fake, store, texts, item } = await twoNotes({ now: () => 1_000_000 });
            fake.intercept = (request) => (isDelete(request) ? new Response(null, { status: 429, headers: { 'Retry-After': '42' } }) : undefined);
            await store.delete(item.id);
            expect(deletes(fake.requests)).toHaveLength(1);
            expect(texts()).toEqual(['unwanted', 'kept']);
            expect(store.state.deletions.get(item.id)).toEqual({
                phase: 'failed',
                message: 'Couldn’t delete it. Slow down, try again in 42 s.',
                retryAt: 1_042_000,
            });
            store.stop();
        });

        it('forgets a failed deletion once another client deletes the item', async () => {
            const { fake, store, texts, item } = await twoNotes();
            fake.intercept = (request) => (isDelete(request) ? new Response(null, { status: 403 }) : undefined);
            await store.delete(item.id);
            expect(store.state.deletions.size).toBe(1);
            fake.remove('dev', item.id);
            await settle();
            expect(texts()).toEqual(['kept']);
            expect(store.state.deletions.size).toBe(0);
            store.stop();
        });

        it('signs out on a 401', async () => {
            const { fake, store, item } = await twoNotes();
            fake.intercept = (request) => (isDelete(request) ? new Response(null, { status: 401 }) : undefined);
            await store.delete(item.id);
            expect(store.state.status).toBe('signed-out');
            expect(store.state.deletions.size).toBe(0);
        });

        it('gives up a deletion under way when it stops, so a late 401 signs nobody out, and can delete it after a new start', async () => {
            const { fake, store, texts, item } = await twoNotes();
            const held = hold(fake, isDelete);
            const inner = fake.intercept!;
            fake.intercept = async (request, next) => (await inner(request, next)) ?? (isDelete(request) ? new Response(null, { status: 401 }) : undefined);
            const deleting = store.delete(item.id);
            await settle();
            expect(held.held).toBe(1);

            store.stop();
            expect(store.state.deletions.size).toBe(0);
            held.release();
            await deleting;
            expect(store.state.status).toBe('ready');
            expect(texts()).toEqual(['unwanted', 'kept']);

            fake.intercept = null;
            store.start();
            await settle();
            await store.delete(item.id);
            expect(texts()).toEqual(['kept']);
            store.stop();
        });

        it('asks no more for a deletion that was waiting to be retried when it stops', async () => {
            const { fake, api } = setup({});
            const waits: (() => void)[] = [];
            const slow = new ApiClient({
                baseUrl: api.baseUrl,
                fetch: fake.fetch,
                random: () => 0,
                timers: { setTimeout: (go) => waits.push(go), clearTimeout: () => {} },
            });
            const store = new FeedStore({ api: slow, random: () => 0 });
            const item = fake.store('dev', note('unwanted'));
            fake.intercept = (request) => (isDelete(request) ? new Response(null, { status: 503 }) : undefined);
            const deleting = store.delete(item.id);
            await settle();
            expect(waits).toHaveLength(1);

            store.stop();
            await deleting;
            waits[0]!();
            await settle();
            expect(deletes(fake.requests)).toHaveLength(1);
            expect(store.state.deletions.size).toBe(0);
        });

        it('leaves the item out of a first page that was read before it was deleted', async () => {
            const { fake, store, texts, item } = await twoNotes();
            const held = hold(fake, isFirstPage, 'after');
            fake.emit('dev', 'resync', {});
            await settle();
            expect(held.held).toBe(1);

            // It goes at once, not when the page arrives.
            await store.delete(item.id);
            expect(texts()).toEqual(['kept']);
            held.release();
            await settle();
            expect(texts()).toEqual(['kept']);
            store.stop();
        });

        it('leaves the item out of an older page, and never lets a late event bring it back', async () => {
            const { fake, store, texts, kept } = await twoNotes({ pageSize: 1 });
            const held = hold(fake, isOlderPage, 'after');
            const loading = store.loadOlder();
            await settle();
            await store.delete(kept.id);
            held.release();
            await loading;
            expect(texts()).toEqual(['unwanted']);

            fake.emit('dev', 'item-created', kept);
            await settle();
            expect(texts()).toEqual(['unwanted']);
            store.stop();
        });

        it('tells a deleted item from one that a resync dropped with the older pages', async () => {
            const { fake, store, texts, kept } = await twoNotes({ pageSize: 1 });
            await store.loadOlder();
            expect(texts()).toEqual(['unwanted', 'kept']);
            fake.emit('dev', 'resync', {});
            await settle();
            expect(texts()).toEqual(['unwanted']);
            expect(store.state.deleted.has(kept.id)).toBe(false);
            store.stop();
        });
    });

    it('ignores a first page that arrives after a sign-out, even once its fetch can no longer be aborted', async () => {
        const { fake } = setup();
        // A fetch that ignores the abort signal stands in for a response that had already arrived.
        const api = new ApiClient({
            baseUrl: origin,
            fetch: (input, init) => fake.fetch(input, { ...init, signal: undefined }),
            retryDelays: [0, 0, 0],
            random: () => 0,
        });
        const store = new FeedStore({ api, random: () => 0 });
        fake.store('dev', note('one'));
        const held = hold(fake, isFirstPage, 'after');
        const previous = fake.intercept;
        fake.intercept = (request, next) => (isSend(request) ? new Response(null, { status: 401 }) : previous!(request, next));

        store.start();
        await settle();
        expect(held.held).toBe(1);
        await store.send(note('rejected'));
        expect(store.state.status).toBe('signed-out');

        held.release();
        await settle();
        expect(store.state.status).toBe('signed-out');
        expect(store.state.items).toEqual([]);
    });

    it('signs out on a 401 and stops', async () => {
        const { fake, store } = feed({ user: 'bad!user' });
        store.start();
        await settle();
        expect(store.state.status).toBe('signed-out');
        const count = fake.requests.length;
        store.start();
        await settle();
        expect(fake.requests.length).toBe(count);
    });

    it('starts from resync again after a stop and a start, as a reopened popup does', async () => {
        const { fake, store, texts } = feed();
        store.start();
        await settle();
        store.stop();
        expect(fake.openStreams()).toBe(0);
        fake.store('dev', note('while closed'));
        store.start();
        await settle();
        expect(texts()).toEqual(['while closed']);
        store.stop();
    });
});
