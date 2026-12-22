import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ApiClient } from '../src/api.ts';
import { AuthSession, localLock, MemoryTokenStorage, newNonce } from '../src/auth.ts';
import { FeedStore } from '../src/feed.ts';
import { mayHaveThumbnail, Thumbnails } from '../src/thumbnails.ts';
import type { FileItem } from '../src/types.ts';
import { FakePassel, FakeScreen, heicBytes, pngBytes } from '../testing/fake-server.ts';
import { hold, isDelete, origin, settle, setup } from './helpers.ts';

let screen: FakeScreen;
let made: Thumbnails[] = [];

beforeEach(() => {
    screen = new FakeScreen();
    vi.stubGlobal('URL', screen.URL);
});

afterEach(() => {
    for (const thumbnails of made) thumbnails.stop();
    made = [];
    // Whatever a test did, no picture is left in memory.
    expect([...screen.urls.keys()]).toEqual([]);
    vi.unstubAllGlobals();
    vi.useRealTimers();
});

const isThumbnail = (request: Request) => request.url.endsWith('/thumbnail');

function pictures(options: { memoryLimit?: number; api?: ApiClient; fake?: FakePassel } = {}) {
    const defaults = setup();
    const fake = options.fake ?? defaults.fake;
    const api = options.api ?? defaults.api;
    const feed = new FeedStore({ api, random: () => 0 });
    const thumbnails = new Thumbnails({ api, feed, memoryLimit: options.memoryLimit });
    made.push(thumbnails);

    const names = new Map<string, string>();
    /** Stores an image, whose name is how the test knows it. */
    const image = (name: string, bytes = pngBytes()): FileItem => {
        const item = fake.storeFile('dev', name, bytes);
        names.set(item.id, name);
        return item;
    };
    /** The images a thumbnail was asked for, by name, in order. */
    const asked = () =>
        fake.requests.flatMap((request) => {
            const id = /^GET \/api\/items\/([^/]+)\/thumbnail$/.exec(request)?.[1];
            return id === undefined ? [] : [names.get(id) ?? id];
        });
    /** The images there is a picture of, by name. */
    const shown = () => [...thumbnails.state.keys()].map((id) => names.get(id) ?? id).sort();
    return { fake, api, feed, thumbnails, image, asked, shown };
}

/** Lets promises run while the timers are fake ones: 0 ms for those that wait for no time. */
const pass = (ms = 0) => vi.advanceTimersByTimeAsync(ms);

describe('mayHaveThumbnail', () => {
    const file = (mediaType: string, name = 'a.png') => ({ kind: 'file' as const, id: 'a', createdAt: '', name, size: 1, mediaType });

    it('is true for any image by the API’s type, whatever the format, and for nothing else', () => {
        for (const type of ['image/jpeg', 'image/heic', 'image/something-new']) expect(mayHaveThumbnail(file(type))).toBe(true);
        for (const type of ['text/plain', 'application/octet-stream', 'video/mp4']) expect(mayHaveThumbnail(file(type))).toBe(false);
        expect(mayHaveThumbnail({ kind: 'note', id: 'a', createdAt: '', text: 'image/png' })).toBe(false);
    });
});

describe('Thumbnails', () => {
    it('asks for the picture of a card on the screen only, with the sign-in in a header, and answers an object URL', async () => {
        const { fake, thumbnails, image, asked } = pictures();
        const item = image('cat.png');
        image('unseen.png');
        let auth: string | null = null;
        fake.intercept = (request) => {
            auth = request.headers.get('Authorization');
            return undefined;
        };
        const states: number[] = [];
        thumbnails.subscribe((state) => states.push(state.size));
        thumbnails.show(item.id);
        await settle();
        expect(auth).toBe('Dev dev');
        expect(asked()).toEqual(['cat.png']);
        expect(states).toEqual([0, 1]);

        const blob = screen.urls.get(thumbnails.state.get(item.id)!)!;
        expect(blob.size).toBe(8);
        expect(blob.type).toBe('image/webp');
    });

    it('never lets a picture be more than one, whatever type the response claims', async () => {
        const { fake, thumbnails, image } = pictures();
        const item = image('cat.png');
        fake.intercept = () => new Response('<script>alert(1)</script>', { headers: { 'Content-Type': 'text/html' } });
        thumbnails.show(item.id);
        await settle();
        expect(screen.urls.get(thumbnails.state.get(item.id)!)!.type).toBe('image/webp');
    });

    it('asks for four at a time, those shown first before the others', async () => {
        const { fake, thumbnails, image, asked, shown } = pictures();
        const names = ['1', '2', '3', '4', '5', '6'];
        const items = names.map((name) => image(name));
        const requests = hold(fake, isThumbnail);
        for (const { id } of items) thumbnails.show(id);
        await settle();
        expect(asked()).toEqual(['1', '2', '3', '4']);

        requests.release();
        await settle();
        expect(asked()).toEqual(['1', '2', '3', '4', '5']);
        expect(shown()).toEqual(['1']);
        for (let i = 0; i < 5; i++) {
            requests.release();
            await settle();
        }
        expect(asked()).toEqual(names);
        expect(shown()).toEqual(names);
    });

    it('keeps the picture of a card that leaves and comes back, without asking again', async () => {
        const { thumbnails, image, asked } = pictures();
        const item = image('cat.png');
        const hide = thumbnails.show(item.id);
        await settle();
        const url = thumbnails.state.get(item.id);
        hide();
        thumbnails.show(item.id);
        await settle();
        expect(thumbnails.state.get(item.id)).toBe(url);
        expect(asked()).toEqual(['cat.png']);
    });

    it('never asks again after a 404, as for a HEIC photo, a damaged image or an API from before thumbnails', async () => {
        const { thumbnails, image, asked, shown } = pictures();
        const item = image('photo.heic', heicBytes());
        expect(item.mediaType).toBe('image/heic');
        const hide = thumbnails.show(item.id);
        await settle();
        hide();
        thumbnails.show(item.id);
        await settle();
        thumbnails.stop();
        thumbnails.show(item.id);
        await settle();
        expect(asked()).toEqual(['photo.heic']);
        expect(shown()).toEqual([]);
    });

    it('asks for nothing after a 429 until Retry-After has passed, and then for what is still on the screen', async () => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
        const { fake, thumbnails, image, asked, shown } = pictures();
        fake.limitNext('/api/items/{id}/thumbnail', 5);
        thumbnails.show(image('first').id);
        await pass();
        expect(asked()).toEqual(['first']);

        // Neither another card, nor one that comes back, nor starting again gets round it.
        const hide = thumbnails.show(image('gone by then').id);
        const second = image('second');
        thumbnails.show(second.id)();
        thumbnails.show(second.id);
        await pass(4_000);
        hide();
        await pass(999);
        expect(asked()).toEqual(['first']);
        await pass(1);
        await pass();
        expect(asked()).toEqual(['first', 'first', 'second']);
        expect(shown()).toEqual(['first', 'second']);
    });

    it('waits for the longest of several 429s, and out a stop', async () => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
        const { fake, thumbnails, image, asked } = pictures();
        fake.limitNext('/api/items/{id}/thumbnail', 30);
        fake.limitNext('/api/items/{id}/thumbnail', 10);
        const items = [image('1'), image('2')];
        for (const { id } of items) thumbnails.show(id);
        await pass();
        expect(asked()).toEqual(['1', '2']);
        thumbnails.stop();
        for (const { id } of items) thumbnails.show(id);
        await pass(29_999);
        expect(asked()).toEqual(['1', '2']);
        await pass(1);
        await pass();
        expect(asked()).toEqual(['1', '2', '1', '2']);
    });

    it.each([
        ['no response', () => { throw new TypeError('Failed to fetch'); }],
        ['a 500', () => new Response(null, { status: 500 })],
        ['a 503', () => new Response(null, { status: 503 })],
        ['a 401 that stands', () => new Response(null, { status: 401 })],
        ['a picture that breaks off', () => new Response(new ReadableStream({ start: (c) => c.error(new TypeError('network error')) }))],
    ])('asks once more after %s only when the card is next shown', async (_, fail) => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
        const { fake, thumbnails, image, asked, shown } = pictures();
        const item = image('cat.png');
        fake.intercept = fail;
        const hide = thumbnails.show(item.id);
        await pass(600_000);
        // One request, though the client repeats any other GET, and other cards that come and go don't ask for it.
        thumbnails.show(image('dog.png').id)();
        await pass(600_000);
        expect(asked()).toEqual(['cat.png']);
        expect(shown()).toEqual([]);

        fake.intercept = null;
        hide();
        await pass(600_000);
        expect(asked()).toEqual(['cat.png']);
        thumbnails.show(item.id);
        await pass();
        expect(asked()).toEqual(['cat.png', 'cat.png']);
        expect(shown()).toEqual(['cat.png']);
    });

    describe('when a card leaves the screen', () => {
        it('gives its request up, and asks for another’s in its place', async () => {
            const { fake, thumbnails, image, asked, shown } = pictures();
            const requests = hold(fake, isThumbnail, 'after');
            const signals: AbortSignal[] = [];
            const inner = fake.intercept!;
            fake.intercept = (request, next) => {
                signals.push(request.signal);
                return inner(request, next);
            };
            const hides = ['1', '2', '3', '4', '5'].map((name) => thumbnails.show(image(name).id));
            await settle();
            hides[1]!();
            await settle();
            expect(signals.map((signal) => signal.aborted)).toEqual([false, true, false, false, false]);
            expect(asked()).toEqual(['1', '2', '3', '4', '5']);

            for (let i = 0; i < 5; i++) requests.release();
            await settle();
            expect(shown()).toEqual(['1', '3', '4', '5']);
        });

        it('doesn’t ask for one that only passed by', async () => {
            const { thumbnails, image, asked } = pictures();
            thumbnails.show(image('passing').id)();
            await settle();
            expect(asked()).toEqual([]);
        });

        it('asks again when it comes back before the first request has wound up', async () => {
            const { fake, thumbnails, image, asked, shown } = pictures();
            const requests = hold(fake, isThumbnail, 'after');
            const item = image('cat.png');
            thumbnails.show(item.id);
            await settle();
            thumbnails.stop();
            thumbnails.show(item.id);
            await settle();
            requests.release();
            requests.release();
            await settle();
            expect(asked()).toEqual(['cat.png', 'cat.png']);
            expect(shown()).toEqual(['cat.png']);
        });

        it('goes on for another card of the same item', async () => {
            const { fake, thumbnails, image, asked, shown } = pictures();
            const requests = hold(fake, isThumbnail);
            const item = image('cat.png');
            const hides = [thumbnails.show(item.id), thumbnails.show(item.id)];
            await settle();
            hides[0]!();
            // Said twice, it still counts once.
            hides[0]!();
            requests.release();
            await settle();
            expect(asked()).toEqual(['cat.png']);
            expect(shown()).toEqual(['cat.png']);
        });
    });

    describe('with an access token that has expired', () => {
        async function signedIn() {
            const fake = new FakePassel();
            const storage = new MemoryTokenStorage();
            const session = new AuthSession({ baseUrl: origin, storage, lock: localLock(), fetch: fake.fetch });
            const nonce = newNonce();
            await session.signInWithGoogle(FakePassel.googleIdToken('ada', nonce), nonce);
            const item = fake.storeFile('google:ada', 'cat.png', pngBytes());
            const api = new ApiClient({ baseUrl: origin, credentials: session, fetch: fake.fetch, retryDelays: [0, 0, 0] });
            fake.expireAccessTokens();
            const sent = () => fake.requests.filter((request) => /thumbnail|refresh/.test(request)).map((request) => request.split('/').at(-1));
            return { ...pictures({ fake, api }), fake, item, sent };
        }

        it('refreshes it once and asks again, as every call does', async () => {
            const { thumbnails, item, sent } = await signedIn();
            thumbnails.show(item.id);
            await settle();
            expect(sent()).toEqual(['thumbnail', 'refresh', 'thumbnail']);
            expect(thumbnails.state.has(item.id)).toBe(true);
        });

        it('sends nothing more for a card that left meanwhile', async () => {
            const { fake, thumbnails, item, sent } = await signedIn();
            const refreshes = hold(fake, (request) => request.url.endsWith('/refresh'));
            const hide = thumbnails.show(item.id);
            await settle();
            hide();
            refreshes.release();
            await settle();
            expect(sent()).toEqual(['thumbnail', 'refresh']);
        });

        it('asks for nothing until a refresh’s own 429 has passed', async () => {
            vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
            const { fake, thumbnails, item, sent } = await signedIn();
            fake.limitNext('/api/auth/refresh', 90);
            thumbnails.show(item.id);
            await pass(89_999);
            expect(sent()).toEqual(['thumbnail', 'refresh']);
            await pass(1);
            await pass();
            expect(thumbnails.state.has(item.id)).toBe(true);
        });
    });

    describe('when an item goes', () => {
        /** A feed with two images, whose pictures have arrived. */
        async function shownFeed() {
            const all = pictures();
            const items = [all.image('cat.png'), all.image('dog.png')] as const;
            all.feed.start();
            const hides = items.map(({ id }) => all.thumbnails.show(id));
            await settle();
            expect(all.shown()).toEqual(['cat.png', 'dog.png']);
            expect(screen.urls.size).toBe(2);
            return { ...all, items, hides, [Symbol.dispose]: () => all.feed.stop() };
        }

        it('forgets the picture once another device has deleted it', async () => {
            using all = await shownFeed();
            all.hides[0]!();
            all.fake.remove('dev', all.items[0].id);
            await settle();
            expect(all.shown()).toEqual(['dog.png']);
            expect(screen.urls.size).toBe(1);
        });

        it('forgets it once this client’s deletion is confirmed, and not while that may still fail', async () => {
            using all = await shownFeed();
            const { fake, feed, items, shown } = all;
            fake.intercept = (request) => (isDelete(request) ? new Response(null, { status: 403 }) : undefined);
            await feed.delete(items[0].id);
            expect(shown()).toEqual(['cat.png', 'dog.png']);
            fake.intercept = null;
            all.hides[0]!();
            await feed.delete(items[0].id);
            expect(shown()).toEqual(['dog.png']);
            expect(screen.urls.size).toBe(1);
        });

        it('forgets one that a resync no longer finds', async () => {
            using all = await shownFeed();
            const { fake, feed, shown } = all;
            // Deleted while the stream was down: no event says so.
            all.hides[0]!();
            fake.intercept = (request) =>
                request.url.endsWith('/api/items') ? Response.json({ items: [all.items[1]], nextCursor: null }) : undefined;
            fake.emit('dev', 'resync', {});
            await settle();
            expect(feed.state.deleted.size).toBe(0);
            expect(shown()).toEqual(['dog.png']);
            expect(screen.urls.size).toBe(1);
        });

        it('gives up a request on its way, and keeps nothing of a late answer', async () => {
            const { fake, feed, thumbnails, image, asked, shown } = pictures();
            const item = image('cat.png');
            feed.start();
            await settle();
            const requests = hold(fake, isThumbnail, 'after');
            const hide = thumbnails.show(item.id);
            await settle();
            fake.remove('dev', item.id);
            await settle(1);
            hide();
            requests.release();
            await settle();
            expect(asked()).toEqual(['cat.png']);
            expect(shown()).toEqual([]);
            feed.stop();
        });

        it('asks again for one with a card still outside the list, which a 404 then settles', async () => {
            using all = await shownFeed();
            const { fake, items, asked, shown } = all;
            fake.intercept = (request) =>
                request.url.endsWith('/api/items') ? Response.json({ items: [], nextCursor: null })
                : request.url.includes(items[0].id) ? Response.json({ status: 404 }, { status: 404 })
                : undefined;
            fake.emit('dev', 'resync', {});
            await settle();
            expect(asked()).toEqual(['cat.png', 'dog.png', 'cat.png', 'dog.png']);
            expect(shown()).toEqual(['dog.png']);
            expect(screen.urls.size).toBe(1);
        });

        it('keeps one that was never in the feed, as when it is opened by its id, until it is deleted', async () => {
            const { fake, feed, thumbnails, image, asked, shown } = pictures();
            const old = image('old.png');
            fake.intercept = (request) => (request.url.endsWith('/api/items') ? Response.json({ items: [], nextCursor: null }) : undefined);
            feed.start();
            const hide = thumbnails.show(old.id);
            await settle();
            fake.create('dev', { kind: 'note', text: 'hello' });
            await settle();
            expect(feed.state.items).toHaveLength(1);
            expect(shown()).toEqual(['old.png']);
            expect(asked()).toEqual(['old.png']);
            hide();
            fake.remove('dev', old.id);
            await settle();
            expect(shown()).toEqual([]);
            feed.stop();
        });

        it('forgets every picture when the API refuses the sign-in, and asks for no more', async () => {
            using all = await shownFeed();
            const { fake, feed, asked, shown } = all;
            fake.intercept = () => new Response(null, { status: 401 });
            fake.emit('dev', 'resync', {});
            await settle();
            expect(feed.state.status).toBe('signed-out');
            expect(shown()).toEqual([]);
            expect(screen.urls.size).toBe(0);
            expect(asked()).toHaveLength(2);
        });
    });

    it('forgets everything when stopped, and works again for a card shown after that', async () => {
        const { fake, thumbnails, image, asked, shown } = pictures();
        const [cat, dog] = [image('cat.png'), image('dog.png')];
        const hide = thumbnails.show(cat.id);
        await settle();
        const requests = hold(fake, isThumbnail, 'after');
        thumbnails.show(dog.id);
        await settle();
        thumbnails.stop();
        expect(thumbnails.state.size).toBe(0);
        expect(screen.urls.size).toBe(0);
        requests.release();
        await settle();
        expect(thumbnails.state.size).toBe(0);
        expect(asked()).toEqual(['cat.png', 'dog.png']);

        fake.intercept = null;
        thumbnails.show(cat.id);
        // The card from before is not this one.
        hide();
        await settle();
        expect(shown()).toEqual(['cat.png']);
    });

    describe('over its memory limit', () => {
        it('forgets the pictures shown longest ago first', async () => {
            const { thumbnails, image, asked, shown } = pictures({ memoryLimit: 30 });
            const items = ['1', '2', '3'].map((name) => image(name, pngBytes(10)));
            for (const { id } of items) {
                const hide = thumbnails.show(id);
                await settle();
                hide();
            }
            expect(shown()).toEqual(['1', '2', '3']);
            thumbnails.show(items[0]!.id)();
            const hide = thumbnails.show(image('4', pngBytes(10)).id);
            await settle();
            expect(shown()).toEqual(['1', '3', '4']);
            expect(screen.urls.size).toBe(3);
            hide();

            thumbnails.show(items[1]!.id);
            await settle();
            expect(asked()).toEqual(['1', '2', '3', '4', '2']);
        });

        it('never forgets one that is on the screen, and makes room once it leaves', async () => {
            const { thumbnails, image, shown } = pictures({ memoryLimit: 15 });
            const hides = ['1', '2', '3'].map((name) => thumbnails.show(image(name, pngBytes(10)).id));
            await settle();
            expect(shown()).toEqual(['1', '2', '3']);
            hides[1]!();
            expect(shown()).toEqual(['1', '3']);
            hides[2]!();
            expect(shown()).toEqual(['1']);
            hides[0]!();
            expect(shown()).toEqual(['1']);
        });
    });
});
