import { describe, expect, it, vi } from 'vitest';
import { FeedStore } from '../src/feed.ts';
import { FileSaver } from '../src/file-saver.ts';
import type { SavedFile } from '../src/files.ts';
import { hold, isDelete, settle, setup } from './helpers.ts';

function saver() {
    const { fake, api } = setup();
    const saved: SavedFile[] = [];
    const feed = new FeedStore({ api, random: () => 0 });
    const files = new FileSaver({ api, feed, save: (file) => saved.push(file) });
    return { fake, feed, files, saved };
}

const isDownload = (request: Request) => new URL(request.url).pathname.endsWith('/file');

describe('FileSaver', () => {
    it('fetches the bytes with the sign-in, and saves them under the item’s name', async () => {
        const { fake, files, saved } = saver();
        const item = fake.storeFile('dev', 'Café menu.txt', 'soup');
        let auth: string | null = null;
        fake.intercept = (request) => {
            auth = request.headers.get('Authorization');
            return undefined;
        };
        const received: number[] = [];
        files.subscribe((state) => received.push(state.get(item.id)?.received ?? -1));
        await files.save(item);
        expect(auth).toBe('Dev dev');
        // The token is never in the address.
        expect(fake.requests).toEqual([`GET /api/items/${item.id}/file`]);
        expect(saved).toHaveLength(1);
        expect(saved[0]!.fileName).toBe('Café menu.txt');
        expect(await saved[0]!.body.text()).toBe('soup');
        expect(files.state.get(item.id)).toEqual({ phase: 'saved', received: 4, message: null });
        expect(received).toContain(4);
    });

    it('saves a file once at a time, and can be cancelled', async () => {
        const { fake, files, saved } = saver();
        const item = fake.storeFile('dev', 'a.txt', 'soup');
        const downloads = hold(fake, isDownload);
        void files.save(item);
        void files.save(item);
        await settle();
        expect(downloads.held).toBe(1);
        expect(files.busy).toBe(true);

        files.cancel(item.id);
        await settle();
        expect(files.busy).toBe(false);
        expect(files.state.has(item.id)).toBe(false);
        // Saving again while the cancelled request winds up is a new save.
        const again = files.save(item);
        await settle();
        downloads.release();
        downloads.release();
        await again;
        expect(saved).toHaveLength(1);
        expect(files.state.get(item.id)).toMatchObject({ phase: 'saved' });
    });

    it('says why a save failed, and saves again when asked', async () => {
        const { fake, files, saved } = saver();
        const item = fake.storeFile('dev', 'a.txt', 'soup');
        fake.intercept = () => {
            throw new TypeError('Failed to fetch');
        };
        await files.save(item);
        expect(files.state.get(item.id)).toMatchObject({ phase: 'failed', message: expect.stringContaining('Check your connection') });
        fake.intercept = null;
        await files.save(item);
        expect(files.state.get(item.id)).toMatchObject({ phase: 'saved', message: null });
        expect(saved).toHaveLength(1);
    });

    describe('when the file is deleted', () => {
        /** A file that is being saved, in a feed on screen. */
        async function saving() {
            const all = saver();
            const item = all.fake.storeFile('dev', 'a.txt', 'soup');
            all.feed.start();
            await settle();
            const downloads = hold(all.fake, isDownload, 'after');
            const save = all.files.save(item);
            await settle();
            expect(all.files.busy).toBe(true);
            return { ...all, item, downloads, save };
        }

        const stopped = { phase: 'deleted', received: 0, message: '“a.txt” was deleted before it was saved.' };

        it('stops saving it, and says so until that is dismissed', async () => {
            const { fake, feed, files, saved, item, downloads, save } = await saving();
            fake.remove('dev', item.id);
            await settle();
            expect(files.busy).toBe(false);
            expect(files.state.get(item.id)).toEqual(stopped);

            // The API lets the download go on to its end, and nothing is saved from it.
            downloads.release();
            await save;
            expect(saved).toEqual([]);
            expect(files.state.get(item.id)).toEqual(stopped);
            files.dismiss(item.id);
            expect(files.state.size).toBe(0);
            feed.stop();
        });

        it('goes on saving it while this client’s deletion may still fail, and stops once it is confirmed', async () => {
            const { fake, feed, files, saved, item, downloads, save } = await saving();
            const inner = fake.intercept;
            fake.intercept = (request, next) => (isDelete(request) ? new Response(null, { status: 403 }) : inner!(request, next));
            await feed.delete(item.id);
            expect(files.busy).toBe(true);

            fake.intercept = inner;
            await feed.delete(item.id);
            expect(files.busy).toBe(false);
            expect(files.state.get(item.id)).toEqual(stopped);
            downloads.release();
            await save;
            expect(saved).toEqual([]);
            feed.stop();
        });

        it('has nothing to say about a file that was saved before, or that a dropped page left out', async () => {
            const { fake, feed, files, saved, item, downloads, save } = await saving();
            // A resync whose page doesn't have the file says nothing about whether it is deleted.
            const inner = fake.intercept;
            fake.intercept = (request, next) =>
                request.url.endsWith('/api/items') ? Response.json({ items: [], nextCursor: null }) : inner!(request, next);
            fake.emit('dev', 'resync', {});
            await settle();
            expect(feed.state.items).toEqual([]);
            expect(files.busy).toBe(true);
            downloads.release();
            await save;
            expect(saved).toHaveLength(1);

            fake.remove('dev', item.id);
            await settle();
            expect(files.state.size).toBe(0);
            feed.stop();
        });
    });

    describe('when the API has no such file', () => {
        const lost = { phase: 'failed', received: 0, message: 'Couldn’t save it. Passel no longer has this file.' };
        const deleted = { phase: 'deleted', received: 0, message: '“a.txt” was deleted before it was saved.' };

        /** A file on screen whose save ended with a 404: the server lost its bytes, or its deletion isn’t announced yet. */
        async function missing() {
            const all = saver();
            const item = all.fake.storeFile('dev', 'a.txt', 'soup');
            all.feed.start();
            await settle();
            all.fake.intercept = (request) => (isDownload(request) ? Response.json({ status: 404 }, { status: 404 }) : undefined);
            await all.files.save(item);
            return { ...all, item };
        }

        it('says that Passel no longer has it while its item is in the feed', async () => {
            const { fake, feed, files, saved, item } = await missing();
            expect(files.state.get(item.id)).toEqual(lost);
            // News of another item changes nothing.
            const other = fake.storeFile('dev', 'b.txt', 'bread');
            fake.remove('dev', other.id);
            await settle();
            expect(feed.state.items.map(({ id }) => id)).toEqual([item.id]);
            expect(files.state.get(item.id)).toEqual(lost);
            expect(files.busy).toBe(false);
            expect(saved).toEqual([]);
            feed.stop();
        });

        it('says that it was deleted once the feed does, until that is dismissed', async () => {
            const { fake, feed, files, item } = await missing();
            fake.remove('dev', item.id);
            await settle();
            expect(files.state.get(item.id)).toEqual(deleted);
            // The next news from the feed doesn't take the message away.
            fake.storeFile('dev', 'b.txt', 'bread');
            await settle();
            expect(files.state.get(item.id)).toEqual(deleted);
            files.dismiss(item.id);
            expect(files.state.size).toBe(0);
            feed.stop();
        });

        it('says that it was deleted when the feed said so before it was saved', async () => {
            const { fake, feed, files, saved } = saver();
            const item = fake.storeFile('dev', 'a.txt', 'soup');
            feed.start();
            await settle();
            fake.remove('dev', item.id);
            await settle();
            await files.save(item);
            expect(files.state.get(item.id)).toEqual(deleted);
            expect(saved).toEqual([]);
            feed.stop();
        });

        it.each([
            ['failed for another reason', { phase: 'failed', message: expect.stringContaining('Check your connection') }, () => { throw new TypeError('Failed to fetch'); }],
            ['worked', { phase: 'saved' }, null],
        ])('goes by the last try: one that %s is forgotten when the file is deleted', async (_, last, intercept) => {
            const { fake, feed, files, item } = await missing();
            fake.intercept = intercept && ((request) => (isDownload(request) ? intercept() : undefined));
            await files.save(item);
            expect(files.state.get(item.id)).toMatchObject(last);
            fake.remove('dev', item.id);
            await settle();
            expect(feed.state.deleted.has(item.id)).toBe(true);
            expect(files.state.size).toBe(0);
            feed.stop();
        });

        it('has nothing more to say once it is dismissed or cancelled', async () => {
            const { fake, feed, files, item } = await missing();
            files.dismiss(item.id);
            expect(files.state.size).toBe(0);

            await files.save(item);
            expect(files.state.get(item.id)).toEqual(lost);
            hold(fake, isDownload);
            void files.save(item);
            await settle();
            files.cancel(item.id);
            fake.remove('dev', item.id);
            await settle();
            expect(files.state.size).toBe(0);
            feed.stop();
        });
    });

    it('stops every save', async () => {
        const { fake, files, saved } = saver();
        const downloads = hold(fake, isDownload, 'after');
        const item = fake.storeFile('dev', 'a.txt', 'soup');
        const save = files.save(item);
        await settle();
        files.stop();
        downloads.release();
        await save;
        expect(files.state.size).toBe(0);
        expect(saved).toEqual([]);
    });

    it('fails quietly when the browser refuses the download', async () => {
        const { fake, api } = setup();
        const item = fake.storeFile('dev', 'a.txt', 'soup');
        const files = new FileSaver({ api, feed: new FeedStore({ api }), save: vi.fn(() => { throw new Error('no'); }) });
        await files.save(item);
        expect(files.state.get(item.id)).toMatchObject({ phase: 'failed' });
    });
});
