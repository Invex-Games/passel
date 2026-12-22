import { afterEach, describe, expect, it, vi } from 'vitest';
import { buildReport } from '../src/client-errors.ts';
import { FeedStore } from '../src/feed.ts';
import { FileSender, uploadKeptMs } from '../src/file-sender.ts';
import { maxFileSize } from '../src/files.ts';
import type { FakePasselOptions } from '../testing/fake-server.ts';
import { hold, isSend, settle, setup } from './helpers.ts';

const isUpload = (request: Request) => new URL(request.url).pathname === '/api/uploads';

let feed: FeedStore | undefined;

afterEach(() => {
    feed?.stop();
    feed = undefined;
});

async function sender(options: FakePasselOptions = {}) {
    const clock = { now: 1_800_000_000_000 };
    const now = () => clock.now;
    const { fake, api } = setup({ now, ...options });
    feed = new FeedStore({ api, random: () => 0, now });
    feed.start();
    await settle();
    const files = new FileSender({ api, feed, now });
    const only = () => {
        expect(files.state.sends).toHaveLength(1);
        return files.state.sends[0]!;
    };
    return { fake, api, feed, files, clock, only };
}

const file = (name: string, content = 'hello') => new File([content], name);

/** A file that says it is `size` bytes, without holding them. */
function sized(name: string, size: number): File {
    const f = file(name);
    Object.defineProperty(f, 'size', { value: size });
    return f;
}

describe('FileSender', () => {
    it('uploads and sends files in order, and each joins the feed as it leaves the list', async () => {
        const { fake, feed, files } = await sender();
        const phases: string[] = [];
        files.subscribe(({ sends }) => phases.push(sends.map((s) => `${s.name}:${s.phase}`).join(' ')));
        files.add([file('a.txt'), file('b.txt')]);
        expect(files.busy).toBe(true);
        await settle();

        expect(files.state.sends).toEqual([]);
        expect(files.busy).toBe(false);
        expect(files.state.lastSent?.name).toBe('b.txt');
        expect(feed.state.items.map((i) => (i.kind === 'file' ? i.name : ''))).toEqual(['b.txt', 'a.txt']);
        expect(phases).toContain('a.txt:uploading b.txt:waiting');
        expect(phases).toContain('a.txt:sending b.txt:waiting');
        expect(fake.requests.filter((r) => r.startsWith('POST'))).toHaveLength(4);
    });

    it('says how much has gone', async () => {
        const { fake, files, only } = await sender();
        hold(fake, isSend);
        files.add([file('a.txt', 'twelve bytes')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'sending', uploaded: 12, size: 12, message: null });
    });

    it('never uploads a file that is too large, and sends the one after it', async () => {
        const { fake, feed, files, only } = await sender();
        files.add([sized('huge.iso', maxFileSize + 1), file('small.txt')]);
        await settle();
        expect(only()).toMatchObject({ name: 'huge.iso', phase: 'failed', retry: null });
        expect(only().message).toContain('at most 100 MB');
        expect(feed.state.items).toHaveLength(1);
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(1);
        files.cancel(only().id);
        expect(files.state.sends).toEqual([]);
    });

    it('cancels an upload, and goes on with the next file', async () => {
        const { fake, feed, files } = await sender();
        const uploads = hold(fake, isUpload);
        files.add([file('a.txt'), file('b.txt')]);
        await settle();
        files.cancel(files.state.sends[0]!.id);
        await settle();
        expect(files.state.sends).toMatchObject([{ name: 'b.txt', phase: 'uploading' }]);
        // The first request was aborted; this lets the second go.
        uploads.release();
        uploads.release();
        await settle();
        expect(feed.state.items).toMatchObject([{ name: 'b.txt' }]);
    });

    it('starts a failed upload again from the beginning', async () => {
        const { fake, feed, files, only } = await sender();
        fake.intercept = (request) => {
            if (isUpload(request)) throw new TypeError('Failed to fetch');
            return undefined;
        };
        files.add([file('a.txt')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'upload' });
        expect(only().message).toContain('stopped before it finished');
        expect(files.busy).toBe(false);

        fake.intercept = null;
        files.retry(only().id);
        await settle();
        expect(files.state.sends).toEqual([]);
        expect(feed.state.items).toHaveLength(1);
    });

    it('says so when the file itself can no longer be read', async () => {
        const { fake, files, only } = await sender();
        fake.intercept = (request) => {
            if (isUpload(request)) throw new TypeError('Failed to fetch');
            return undefined;
        };
        const gone = file('moved.txt');
        gone.slice = () => ({ arrayBuffer: () => Promise.reject(new DOMException('', 'NotReadableError')) }) as unknown as Blob;
        files.add([gone]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: null });
        expect(only().message).toContain('choose it again');
    });

    it('has a message of its own for each refusal', async () => {
        const { fake, files } = await sender({ maxFileBytes: 10, maxUserBytes: 12 });
        const refusal = async (size: number) => {
            files.add([file('a.txt', 'x'.repeat(size))]);
            await settle();
            const { id, message, retry } = files.state.sends[0]!;
            files.cancel(id);
            return { message, retry };
        };
        const tooLarge = await refusal(11);
        expect(tooLarge.message).toContain('100 MB');
        expect(tooLarge.retry).toBeNull();
        fake.storeFile('dev', 'old.txt', 'x'.repeat(10));
        const full = await refusal(5);
        expect(full.message).toContain('1 GB');
        expect(full.retry).toBe('upload');
        fake.diskFull = true;
        const server = await refusal(1);
        expect(server.message).toContain('Passel’s server is short of space');
        expect(server.retry).toBe('upload');
    });

    it('says to delete files when the storage is full, and has room for the file once one is deleted', async () => {
        const { fake, feed, files, only } = await sender({ maxUserBytes: 10 });
        const old = fake.create('dev', { kind: 'file', name: 'old.bin', size: 8, mediaType: 'application/octet-stream' });
        await settle();
        files.add([file('new.txt')]);
        await settle();
        expect(only()).toMatchObject({
            phase: 'failed',
            message: 'Your files fill your 1 GB of storage, so this one doesn’t fit. Delete files you don’t need, then try again.',
            retry: 'upload',
        });

        await feed.delete(old.id);
        files.retry(only().id);
        await settle();
        expect(files.state.sends).toEqual([]);
        expect(feed.state.items).toEqual([expect.objectContaining({ name: 'new.txt' })]);
        expect(fake.storedBytes('dev')).toBe(5);
    });

    it('says so at the item limit, and starts the upload again once something is deleted', async () => {
        const { fake, feed, files, only } = await sender({ maxItems: 1 });
        const old = fake.create('dev', { kind: 'note', text: 'old' });
        await settle();
        files.add([file('new.txt')]);
        await settle();
        const refused = {
            phase: 'failed',
            message: 'You can keep at most 1 items in Passel. Delete something to make room for this one.',
            retry: 'upload',
        };
        expect(only()).toMatchObject(refused);
        // Still no room.
        files.retry(only().id);
        await settle();
        expect(only()).toMatchObject(refused);

        await feed.delete(old.id);
        files.retry(only().id);
        await settle();
        expect(files.state.sends).toEqual([]);
        expect(feed.state.items).toEqual([expect.objectContaining({ name: 'new.txt' })]);
    });

    it('repeats only the send when the item limit was reached after the upload', async () => {
        const { fake, feed, files, only } = await sender({ maxItems: 1 });
        const sends = hold(fake, isSend);
        files.add([file('new.txt')]);
        await settle();
        const other = fake.create('dev', { kind: 'note', text: 'from another device' });
        sends.release();
        await settle();
        expect(only()).toMatchObject({
            phase: 'failed',
            message:
                'It’s uploaded, but Passel couldn’t send it: You can keep at most 1 items in Passel. Delete something to make room for this one.',
            retry: 'send',
        });

        await feed.delete(other.id);
        files.retry(only().id);
        await settle();
        sends.release();
        await settle();
        expect(files.state.sends).toEqual([]);
        expect(feed.state.items).toEqual([expect.objectContaining({ name: 'new.txt' })]);
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(1);
    });

    it('takes the last file that fits as sent when its answer was lost', async () => {
        const { fake, files, only } = await sender({ maxItems: 1 });
        fake.intercept = async (request, next) => {
            if (!isSend(request)) return undefined;
            await next();
            throw new TypeError('Failed to fetch');
        };
        // The file never reaches the feed, as when the event stream is down.
        fake.emit = () => {};
        files.add([file('last.txt')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'send' });
        expect(fake.items('dev')).toHaveLength(1);

        // The API is at the limit now, but it says first that the upload was sent.
        fake.intercept = null;
        files.retry(only().id);
        await settle();
        expect(files.state.sends).toEqual([]);
        expect(files.state.lastSent?.name).toBe('last.txt');
    });

    it('explains storage that an upload which broke off may still take', async () => {
        const { fake, files, only } = await sender({ maxUserBytes: 6 });
        fake.intercept = (request) => {
            if (isUpload(request)) throw new TypeError('Failed to fetch');
            return undefined;
        };
        files.add([file('a.txt')]);
        await settle();
        fake.intercept = null;
        fake.storeFile('dev', 'half.txt', 'xxxxx');
        files.retry(only().id);
        await settle();
        expect(only().message).toContain('two more minutes');
    });

    it('waits out an upload limit without retrying, holds the other files back, then goes on with them', async () => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
        try {
            const clock = { now: 0 };
            const { fake, api } = setup({ now: () => clock.now });
            const store = new FeedStore({ api, now: () => clock.now });
            const files = new FileSender({ api, feed: store, now: () => clock.now });
            fake.limitNext('/api/uploads', 30);
            files.add([file('a.txt'), file('b.txt')]);
            await vi.advanceTimersByTimeAsync(0);
            expect(files.state).toMatchObject({
                uploadsPausedUntil: 30_000,
                sends: [
                    { name: 'a.txt', phase: 'failed', retry: 'upload', message: 'Slow down, try again in 30 s.' },
                    { name: 'b.txt', phase: 'waiting' },
                ],
            });
            // The sends have a limit of their own.
            expect(store.state.sendsPausedUntil).toBeNull();
            expect(fake.requests).toEqual(['POST /api/uploads']);

            clock.now = 30_000;
            await vi.advanceTimersByTimeAsync(30_000);
            // Reading an upload's body takes real turns of the event loop, which these fake timers leave alone.
            for (let i = 0; i < 20; i++) await new Promise((resolve) => setImmediate(resolve));
            expect(files.state).toMatchObject({ uploadsPausedUntil: null, sends: [{ name: 'a.txt', phase: 'failed' }] });
            expect(fake.items('dev')).toMatchObject([{ name: 'b.txt' }]);
        } finally {
            vi.useRealTimers();
        }
    });

    it('repeats only the send when a rate limit refused it', async () => {
        const { fake, feed, files, clock, only } = await sender();
        fake.limitNext('/api/items', 1);
        files.add([file('a.txt')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'send', message: 'Slow down, try again in 1 s.' });
        expect(feed.state.sendsPausedUntil).toBe(clock.now + 1000);

        clock.now += 1000;
        files.retry(only().id);
        await settle();
        expect(feed.state.items).toHaveLength(1);
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(1);
    });

    /** Loses the answer to the next send: `stored` says whether the API got it. */
    function loseNextSend(fake: Awaited<ReturnType<typeof sender>>['fake'], stored: boolean) {
        let lost = false;
        fake.intercept = async (request, next) => {
            if (!isSend(request) || lost) return undefined;
            lost = true;
            if (stored) await next();
            throw new TypeError('Failed to fetch');
        };
    }

    it('repeats a send whose request was lost, without uploading again', async () => {
        const { fake, feed, files, only } = await sender();
        loseNextSend(fake, false);
        files.add([file('a.txt')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'send' });
        expect(only().message).toContain('never sends it twice');
        files.retry(only().id);
        await settle();
        expect(files.state.sends).toEqual([]);
        expect(feed.state.items).toHaveLength(1);
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(1);
    });

    it('takes a send whose answer was lost as sent when the upload turns out to be used up', async () => {
        const { fake, feed, files, only } = await sender();
        // No stream, so the feed can't show that it arrived.
        feed.stop();
        loseNextSend(fake, true);
        files.add([file('a.txt')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'send' });
        files.retry(only().id);
        await settle();
        expect(files.state).toMatchObject({ sends: [], lastSent: { name: 'a.txt' } });
        expect(fake.items('dev')).toHaveLength(1);
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(1);
    });

    it('asks the API when a file like one whose answer was lost turns up from elsewhere, and so still sends it', async () => {
        const { fake, files, only } = await sender();
        loseNextSend(fake, false);
        files.add([file('a.txt')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'send' });

        // Another device's file, of the same name and size.
        const { size } = file('a.txt');
        fake.create('dev', { kind: 'file', name: 'a.txt', size, mediaType: 'text/plain' });
        await settle();
        expect(files.state).toMatchObject({ sends: [], lastSent: { name: 'a.txt' } });
        expect(fake.items('dev')).toHaveLength(2);
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(1);
    });

    it('asks once for each file that turns up, not over and over', async () => {
        const { fake, files, only } = await sender();
        fake.intercept = (request) => {
            if (isSend(request)) throw new TypeError('Failed to fetch');
            return undefined;
        };
        files.add([file('a.txt')]);
        await settle();
        fake.create('dev', { kind: 'file', name: 'a.txt', size: 5, mediaType: 'text/plain' });
        await settle();
        fake.create('dev', { kind: 'note', text: 'Another change of the feed' });
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'send' });
        expect(fake.requests.filter((r) => r === 'POST /api/items')).toHaveLength(2);
    });

    it('holds files back while sends are paused, and goes on with them by itself', async () => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
        const turns = async () => {
            for (let i = 0; i < 40; i++) {
                await vi.advanceTimersByTimeAsync(0);
                await new Promise((resolve) => setImmediate(resolve));
            }
        };
        try {
            const clock = { now: 0 };
            const { fake, api } = setup({ now: () => clock.now });
            const store = new FeedStore({ api, now: () => clock.now });
            const files = new FileSender({ api, feed: store, now: () => clock.now });
            const uploads = hold(fake, isUpload);
            files.add([file('a.txt'), file('b.txt'), file('c.txt')]);
            await turns();
            expect(uploads.held).toBe(1);

            // A note meets the limit while the first file is uploading.
            fake.limitNext('/api/items', 30);
            await store.send({ kind: 'note', text: 'One too many' });
            expect(store.state.sendsPausedUntil).toBe(30_000);
            uploads.release();
            await turns();
            expect(files.state.sends).toMatchObject([
                { name: 'a.txt', phase: 'waiting', uploaded: 5 },
                { name: 'b.txt', phase: 'waiting', uploaded: 0 },
                { name: 'c.txt', phase: 'waiting', uploaded: 0 },
            ]);
            expect(uploads.held).toBe(1);

            clock.now = 30_000;
            await vi.advanceTimersByTimeAsync(30_000);
            for (let i = 0; i < 2; i++) {
                await turns();
                uploads.release();
            }
            await turns();
            expect(files.state.sends).toEqual([]);
            expect(fake.items('dev')).toMatchObject([{ name: 'c.txt' }, { name: 'b.txt' }, { name: 'a.txt' }]);
            expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(3);
        } finally {
            vi.useRealTimers();
        }
    });

    it('drops a file whose answer was lost once it turns up in the feed', async () => {
        const { fake, files } = await sender();
        fake.storeFile('dev', 'a.txt', 'hello');
        fake.emit('dev', 'resync', {});
        await settle();
        loseNextSend(fake, true);
        files.add([file('a.txt')]);
        await settle();
        expect(files.state).toMatchObject({ sends: [], lastSent: { name: 'a.txt' } });
        expect(fake.items('dev')).toHaveLength(2);
    });

    it('is not misled by a file of the same name that was in the feed before', async () => {
        const { fake, files, only } = await sender();
        fake.storeFile('dev', 'a.txt', 'hello');
        fake.emit('dev', 'resync', {});
        await settle();
        loseNextSend(fake, false);
        files.add([file('a.txt')]);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'send' });
    });

    it('uploads again, once asked, when the upload has expired', async () => {
        const { fake, feed, files, clock, only } = await sender();
        fake.limitNext('/api/items', 1);
        files.add([file('a.txt')]);
        await settle();
        clock.now += 61 * 60_000;
        files.retry(only().id);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'upload' });
        expect(only().message).toContain('gone');
        expect(feed.state.items).toEqual([]);
        files.retry(only().id);
        await settle();
        expect(feed.state.items).toHaveLength(1);
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(2);
    });

    it('asks the user to look in the feed when it can no longer tell whether the file arrived', async () => {
        const { fake, feed, files, clock, only } = await sender();
        feed.stop();
        loseNextSend(fake, true);
        files.add([file('a.txt')]);
        await settle();
        clock.now += uploadKeptMs;
        files.retry(only().id);
        await settle();
        expect(only()).toMatchObject({ phase: 'failed', retry: 'upload' });
        expect(only().message).toContain('look for it in the feed');
        expect(fake.requests.filter((r) => r === 'POST /api/uploads')).toHaveLength(1);
    });

    it('stops everything when the user signs out', async () => {
        const { fake, files } = await sender();
        const uploads = hold(fake, isUpload);
        files.add([file('a.txt'), file('b.txt')]);
        await settle();
        files.stop();
        await settle();
        uploads.release();
        await settle();
        expect(files.state.sends).toEqual([]);
        expect(files.busy).toBe(false);
        expect(fake.items('dev')).toEqual([]);
        expect(uploads.held).toBe(1);
    });

    it('sends a name the API takes, whatever the file was called', async () => {
        const { fake, files } = await sender();
        files.add([file('a\\b\u0007.txt')]);
        await settle();
        expect(fake.items('dev')).toMatchObject([{ name: 'a_b_.txt' }]);
    });

    it('keeps the name out of errors, reports and logs', async () => {
        const spies = (['log', 'warn', 'error', 'debug', 'info'] as const).map((m) => vi.spyOn(console, m).mockImplementation(() => {}));
        try {
            const { fake, api, files, only } = await sender({ maxUserBytes: 1 });
            files.add([file('secret-plans.txt')]);
            await settle();
            expect(only().message).not.toContain('secret-plans');
            expect(fake.requests.join('\n')).not.toContain('secret');

            const refused = await api.sendItem({ kind: 'file', uploadId: 'gone', name: 'secret-plans.txt' }).catch((e: unknown) => e);
            expect(JSON.stringify(buildReport(refused, 'web', '1.0.0'))).not.toContain('secret');
            expect((refused as Error).message).not.toContain('secret');
            for (const spy of spies) expect(spy).not.toHaveBeenCalled();
        } finally {
            for (const spy of spies) spy.mockRestore();
        }
    });
});
