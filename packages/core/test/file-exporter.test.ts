import { crc32 } from 'node:zlib';
import { describe, expect, it, vi } from 'vitest';
import { ApiClient } from '../src/api.ts';
import { AuthSession, localLock, MemoryTokenStorage, newNonce } from '../src/auth.ts';
import { chooseExportTarget, FileExporter, type FilesExport, type SaveFileHandle, type SaveFilePicker } from '../src/file-exporter.ts';
import type { SavedFile } from '../src/files.ts';
import { FakePassel } from '../testing/fake-server.ts';
import { hold, origin, settle, setup } from './helpers.ts';

const route = 'GET /api/me/export/files';
const isExport = (request: Request) => new URL(request.url).pathname === '/api/me/export/files';

/**
 * A file on a disk, as Chrome's picker answers one: empty once chosen, and changed only when what was written beside it
 * is closed.
 */
class DiskFile implements SaveFileHandle {
    readonly name = 'my files.zip';
    /** What is on the disk under the file's name, or `null` when there is no such file. */
    content: Uint8Array | null = new Uint8Array();
    readonly calls: string[] = [];
    readonly chunks: Uint8Array[] = [];
    /** Called before each write, to fail or delay it. */
    onwrite: () => void | Promise<void> = () => {};
    onclose: () => void | Promise<void> = () => {};
    onremove: () => void = () => {};

    getFile() {
        return this.content ? Promise.resolve({ size: this.content.length }) : Promise.reject(new DOMException('Gone', 'NotFoundError'));
    }

    createWritable() {
        this.calls.push('open');
        return Promise.resolve({
            write: async (chunk: Uint8Array) => {
                await this.onwrite();
                this.chunks.push(chunk);
            },
            close: async () => {
                this.calls.push('close');
                await this.onclose();
                this.content = Buffer.concat(this.chunks);
            },
            abort: () => {
                this.calls.push('abort');
                return Promise.resolve();
            },
        });
    }

    remove() {
        this.calls.push('remove');
        this.onremove();
        this.content = null;
        return Promise.resolve();
    }

    get written(): number {
        return this.chunks.reduce((sum, chunk) => sum + chunk.length, 0);
    }
}

function exporting(options: { api?: ApiClient; fake?: FakePassel; picker?: SaveFilePicker | null; now?: () => number } = {}) {
    const { fake, api } = options.fake && options.api ? { fake: options.fake, api: options.api } : setup();
    const disk = new DiskFile();
    const picker = vi.fn<SaveFilePicker>(options.picker ?? (() => Promise.resolve(disk)));
    const downloads: SavedFile[] = [];
    const exporter = new FileExporter({
        api,
        choose: (name) => chooseExportTarget(name, options.picker === null ? undefined : picker, (file) => downloads.push(file)),
        now: options.now,
    });
    const phases: FilesExport['phase'][] = [];
    exporter.subscribe(({ phase }) => {
        if (phases.at(-1) !== phase) phases.push(phase);
    });
    return { fake, disk, picker, downloads, exporter, phases, exports: () => fake.requests.filter((r) => r === route).length };
}

/** Pauses an export once its first bytes are being written, until `resume` is called. */
function pauseWriting(disk: DiskFile) {
    let resume = () => {};
    const paused = new Promise<void>((resolve) => (resume = resolve));
    disk.onwrite = () => paused;
    return () => resume();
}

/** Reads a stored zip by the list at its end, checking each entry against its checksum. */
function unzip(zip: Uint8Array): Record<string, string> {
    const bytes = Buffer.from(zip);
    const end = bytes.length - 22;
    expect(bytes.readUInt32LE(end)).toBe(0x06054b50);
    const files: Record<string, string> = {};
    let at = bytes.readUInt32LE(end + 16);
    for (let i = 0; i < bytes.readUInt16LE(end + 10); i++) {
        expect(bytes.readUInt32LE(at)).toBe(0x02014b50);
        const size = bytes.readUInt32LE(at + 24);
        const nameLength = bytes.readUInt16LE(at + 28);
        const name = bytes.toString('utf8', at + 46, at + 46 + nameLength);
        const local = bytes.readUInt32LE(at + 42);
        expect(bytes.readUInt32LE(local)).toBe(0x04034b50);
        const start = local + 30 + bytes.readUInt16LE(local + 26);
        const content = bytes.subarray(start, start + size);
        expect(crc32(content)).toBe(bytes.readUInt32LE(at + 16));
        files[name] = content.toString('utf8');
        at += 46 + nameLength;
    }
    expect(at).toBe(end);
    return files;
}

describe('FileExporter', () => {
    it('chooses the place first, and keeps the zip there once all of it is written', async () => {
        const { fake, disk, picker, exporter, phases } = exporting({ now: () => Date.parse('2026-12-22T23:30:00Z') });
        const a = fake.storeFile('dev', 'a.txt', 'soup');
        fake.store('dev', { kind: 'note', text: 'not a file' });
        const b = fake.storeFile('dev', 'b.txt', '');
        fake.storeFile('alice', 'c.txt', 'not mine');
        let atRequest: string[] = [];
        let auth: string | null = null;
        fake.intercept = (request) => {
            atRequest = [...disk.calls];
            auth = request.headers.get('Authorization');
            return undefined;
        };

        await exporter.start();

        expect(picker).toHaveBeenCalledOnce();
        expect(picker.mock.calls[0]![0]).toMatchObject({ suggestedName: 'passel-files-2026-12-22.zip' });
        // The API gives an export up that nobody reads, so the file is open before the API is asked.
        expect(atRequest).toEqual(['open']);
        expect(auth).toBe('Dev dev');
        expect(fake.requests).toEqual([route]);
        expect(disk.calls).toEqual(['open', 'close']);
        expect(unzip(disk.content!)).toEqual({ [b.id]: '', [a.id]: 'soup' });
        expect(phases).toEqual(['idle', 'starting', 'receiving', 'finishing', 'saved']);
        const size = disk.content!.length;
        expect(exporter.state).toMatchObject({ received: size, size, message: `Saved as “my files.zip” (${size} bytes).` });
        expect(exporter.busy).toBe(false);
        expect(fake.exportsFiles('dev')).toBe(false);
    });

    it('asks nothing of the API when the user closes the picker', async () => {
        const { fake, exporter, phases } = exporting({ picker: () => Promise.reject(new DOMException('Closed', 'AbortError')) });
        fake.storeFile('dev', 'a.txt', 'soup');
        await exporter.start();
        expect(fake.requests).toEqual([]);
        expect(phases).toEqual(['idle', 'starting', 'idle']);
        expect(exporter.state.message).toBeNull();
    });

    it('says when there are no files, and leaves no file', async () => {
        const { fake, disk, exporter } = exporting();
        fake.store('dev', { kind: 'note', text: 'not a file' });
        await exporter.start();
        expect(exporter.state).toMatchObject({ phase: 'empty', message: 'You have no files to export.' });
        expect(disk.calls).toEqual(['open', 'abort', 'remove']);
        expect(disk.content).toBeNull();
    });

    it('runs one at a time, says when another device’s is running, and asks once', async () => {
        const { fake, api } = setup();
        const first = exporting({ fake, api });
        const second = exporting({ fake, api });
        fake.storeFile('dev', 'a.txt', 'soup');
        const resume = pauseWriting(first.disk);
        const running = first.exporter.start();
        void first.exporter.start();
        await settle();
        expect(first.picker).toHaveBeenCalledOnce();
        expect(first.exporter.busy).toBe(true);

        await second.exporter.start();
        expect(second.exporter.state).toMatchObject({ phase: 'failed', message: expect.stringContaining('being exported already'), retryAt: null });
        expect(second.disk.content).toBeNull();
        expect(second.exports()).toBe(2);

        resume();
        await running;
        expect(first.exporter.state.phase).toBe('saved');
        await second.exporter.start();
        expect(second.exporter.state.phase).toBe('saved');
    });

    describe('when the export breaks off', () => {
        /** An export with its first bytes written and more to come. */
        async function halfway() {
            const all = exporting();
            // Newest first, so the zip reaches the older file last.
            const older = all.fake.storeFile('dev', 'older.txt', 'older');
            all.fake.store('dev', { kind: 'file', name: 'big.bin', size: 300_000, mediaType: 'application/octet-stream' });
            const resume = pauseWriting(all.disk);
            const done = all.exporter.start();
            await settle();
            expect(all.exporter.state).toMatchObject({ phase: 'receiving', size: expect.any(Number) });
            return { ...all, older, resume, done };
        }

        function expectNothingKept({ disk, exporter, fake, exports }: Awaited<ReturnType<typeof halfway>>) {
            expect(disk.calls).toEqual(['open', 'abort', 'remove']);
            expect(disk.content).toBeNull();
            expect(exporter.busy).toBe(false);
            expect(fake.exportsFiles('dev')).toBe(false);
            // Unlike any other GET, it isn't repeated by itself.
            expect(exports()).toBe(1);
        }

        it('throws away what it wrote when the connection is lost, and starts again only when asked', async () => {
            const all = await halfway();
            all.fake.breakExports();
            all.resume();
            await all.done;
            expect(all.exporter.state).toMatchObject({ phase: 'failed', message: expect.stringContaining('broke off, so nothing was saved') });
            expectNothingKept(all);

            all.disk.content = new Uint8Array();
            all.disk.chunks.length = 0;
            await all.exporter.start();
            expect(all.exporter.state.phase).toBe('saved');
            expect(Object.keys(unzip(all.disk.content))).toHaveLength(2);
        });

        it('does so when a file is deleted before the zip has reached it', async () => {
            const all = await halfway();
            all.fake.remove('dev', all.older.id);
            all.resume();
            await all.done;
            expect(all.disk.written).toBeGreaterThan(300_000);
            expect(all.exporter.state).toMatchObject({ phase: 'failed', message: expect.stringContaining('one of your files was deleted') });
            expectNothingKept(all);
        });

        it('does so when the account is deleted elsewhere', async () => {
            const all = await halfway();
            const elsewhere = new ApiClient({ baseUrl: origin, fetch: all.fake.fetch });
            await elsewhere.deleteAccount((await elsewhere.me()).id);
            all.resume();
            await all.done;
            expect(all.exporter.state.phase).toBe('failed');
            expectNothingKept(all);
        });

        it('can be stopped, which frees the user’s one place at the API', async () => {
            const all = await halfway();
            all.exporter.stop();
            expect(all.exporter.state.phase).toBe('stopping');
            expect(all.exporter.busy).toBe(true);
            expect(all.fake.exportsFiles('dev')).toBe(false);
            all.resume();
            await all.done;
            expect(all.exporter.state).toMatchObject({ phase: 'stopped', message: 'The export was stopped, and nothing was saved.' });
            expect(all.phases).toEqual(['idle', 'starting', 'receiving', 'stopping', 'stopped']);
            expectNothingKept(all);
        });

        it('stops the API when the file can’t be written', async () => {
            const all = await halfway();
            all.disk.onwrite = () => Promise.reject(new DOMException('Full', 'QuotaExceededError'));
            all.resume();
            await all.done;
            await settle();
            expect(all.exporter.state).toMatchObject({ phase: 'failed', message: expect.stringMatching(/couldn’t save the export, which is 293 KB\. Check that there’s room/) });
            expectNothingKept(all);
        });
    });

    it('keeps nothing when the body ends early without an error, as behind a proxy, or has no length', async () => {
        for (const headers of [{ 'Content-Length': '10' }, {}] as Record<string, string>[]) {
            const { fake, disk, exporter } = exporting();
            fake.intercept = () => new Response('only 9 by', { headers });
            await exporter.start();
            expect(exporter.state.phase).toBe('failed');
            expect(disk.calls).toEqual(['open', 'abort', 'remove']);
        }
    });

    it('gives up a connection that was lost without a word after two minutes, but not a slow disk', async () => {
        vi.useFakeTimers();
        try {
            const { fake, disk, exporter } = exporting();
            let cancelled = false;
            let send!: ReadableStreamDefaultController<Uint8Array>;
            const body = new ReadableStream<Uint8Array>({ start: (controller) => void (send = controller), cancel: () => void (cancelled = true) });
            fake.intercept = () => new Response(body, { headers: { 'Content-Length': '10' } });
            const resume = pauseWriting(disk);
            const done = exporter.start();
            send.enqueue(new Uint8Array(4));
            await vi.advanceTimersByTimeAsync(300_000);
            expect(exporter.state.phase).toBe('receiving');

            resume();
            await vi.advanceTimersByTimeAsync(119_000);
            send.enqueue(new Uint8Array(4));
            await vi.advanceTimersByTimeAsync(119_000);
            expect(disk.written).toBe(8);
            expect(exporter.state.phase).toBe('receiving');

            await vi.advanceTimersByTimeAsync(1_000);
            await done;
            expect(cancelled).toBe(true);
            expect(exporter.state).toMatchObject({ phase: 'failed', message: expect.stringContaining('broke off') });
            expect(disk.content).toBeNull();
        } finally {
            vi.useRealTimers();
        }
    });

    it('doesn’t ask again by itself after a server fault or no response', async () => {
        for (const answer of [() => new Response(null, { status: 503 }), () => Promise.reject(new TypeError('Failed to fetch'))]) {
            const { fake, disk, exporter, exports } = exporting();
            fake.intercept = answer;
            await exporter.start();
            expect(exporter.state).toMatchObject({ phase: 'failed', message: expect.stringContaining('Check your connection, then start again') });
            expect(exports()).toBe(1);
            expect(disk.content).toBeNull();
        }
    });

    it('stopped while the picker is open, asks nothing and leaves no file', async () => {
        const disk = new DiskFile();
        let choose = () => {};
        const { fake, exporter } = exporting({ picker: () => new Promise((resolve) => (choose = () => resolve(disk))) });
        fake.storeFile('dev', 'a.txt', 'soup');
        const done = exporter.start();
        exporter.stop();
        choose();
        await done;
        expect(exporter.state.phase).toBe('stopped');
        expect(fake.requests).toEqual([]);
        expect(disk.content).toBeNull();
    });

    it('stopped before the API has answered, gives the request up', async () => {
        const { fake, disk, exporter } = exporting();
        fake.storeFile('dev', 'a.txt', 'soup');
        const requests = hold(fake, isExport);
        const done = exporter.start();
        await settle();
        exporter.stop();
        await done;
        expect(exporter.state.phase).toBe('stopped');
        expect(disk.content).toBeNull();
        requests.release();
    });

    it('keeps a zip that has all arrived, even when it is stopped then', async () => {
        const { fake, disk, exporter } = exporting();
        fake.storeFile('dev', 'a.txt', 'soup');
        disk.onclose = () => {
            expect(exporter.state.phase).toBe('finishing');
            exporter.stop();
        };
        await exporter.start();
        expect(exporter.state.phase).toBe('saved');
        expect(Object.values(unzip(disk.content!))).toEqual(['soup']);
    });

    it('takes a browser that won’t keep the file for a failure, though it says AbortError', async () => {
        const { fake, disk, exporter } = exporting();
        fake.storeFile('dev', 'a.txt', 'soup');
        disk.onclose = () => Promise.reject(new DOMException('Blocked by Safe Browsing', 'AbortError'));
        await exporter.start();
        expect(exporter.state).toMatchObject({ phase: 'failed', message: expect.stringContaining('couldn’t save the export') });
        expect(disk.content).toBeNull();
    });

    it('never deletes a file that has something in it, and says when it couldn’t delete the empty one', async () => {
        const kept = exporting();
        kept.disk.content = new Uint8Array([1, 2, 3]);
        await kept.exporter.start();
        expect(kept.disk.calls).toEqual(['open', 'abort']);
        expect(kept.disk.content).toHaveLength(3);
        expect(kept.exporter.state.message).toBe('You have no files to export.');

        const stuck = exporting();
        stuck.disk.onremove = () => {
            throw new DOMException('No', 'NotAllowedError');
        };
        await stuck.exporter.start();
        expect(stuck.exporter.state.message).toBe('You have no files to export. An empty file may be left where you chose to save it.');
    });

    it('says when the chosen place can’t be written to, and asks nothing', async () => {
        const { fake, disk, exporter } = exporting();
        disk.createWritable = () => Promise.reject(new DOMException('No', 'NotAllowedError'));
        await exporter.start();
        expect(exporter.state).toMatchObject({ phase: 'failed', message: expect.stringMatching(/choose another place\.$/) });
        expect(fake.requests).toEqual([]);
        expect(disk.content).toBeNull();
    });

    it('says when that leaves an empty file it couldn’t delete', async () => {
        const { fake, disk, exporter } = exporting();
        disk.createWritable = () => Promise.reject(new DOMException('No', 'NotAllowedError'));
        disk.onremove = () => {
            throw new DOMException('No', 'NotAllowedError');
        };
        await exporter.start();
        expect(exporter.state).toMatchObject({
            phase: 'failed',
            message: expect.stringMatching(/choose another place\. An empty file may be left where you chose to save it\.$/),
        });
        expect(fake.requests).toEqual([]);
    });

    it('tells how far it is at most ten times a second', async () => {
        let time = 0;
        const { fake, disk, exporter } = exporting({ now: () => time });
        // 16 pieces of 64 KB, one every 25 ms.
        fake.store('dev', { kind: 'file', name: 'big.bin', size: 1024 * 1024, mediaType: 'application/octet-stream' });
        disk.onwrite = () => void (time += 25);
        const received: number[] = [];
        exporter.subscribe((state) => {
            if (state.phase === 'receiving') received.push(state.received);
        });
        await exporter.start();
        expect(received.length).toBeGreaterThan(3);
        expect(received.length).toBeLessThan(7);
        expect(received).toEqual([...received].sort((a, b) => a - b));
    });

    describe('in a browser without a file picker', () => {
        it('gathers the zip, and downloads it under the API’s name once it is whole', async () => {
            const { fake, downloads, exporter, picker } = exporting({ picker: null });
            const a = fake.storeFile('dev', 'a.txt', 'soup');
            await exporter.start();
            expect(picker).not.toHaveBeenCalled();
            expect(downloads).toHaveLength(1);
            const { body, fileName } = downloads[0]!;
            expect(fileName).toMatch(/^passel-files-\d{4}-\d{2}-\d{2}\.zip$/);
            expect(body.type).toBe('application/octet-stream');
            expect(unzip(await body.bytes())).toEqual({ [a.id]: 'soup' });
            expect(exporter.state).toMatchObject({ phase: 'saved', message: expect.stringContaining(`Your browser is saving “${fileName}”`) });
        });

        it('downloads nothing when there are no files, or the zip breaks off', async () => {
            const { fake, downloads, exporter } = exporting({ picker: null });
            await exporter.start();
            expect(exporter.state).toMatchObject({ phase: 'empty', message: 'You have no files to export.' });

            fake.intercept = () => new Response('only 9 by', { headers: { 'Content-Length': '10' } });
            await exporter.start();
            expect(exporter.state.phase).toBe('failed');
            expect(downloads).toEqual([]);
        });

        it('is what a browser that won’t show its picker does too', async () => {
            const { fake, downloads, exporter } = exporting({ picker: () => Promise.reject(new DOMException('No', 'SecurityError')) });
            fake.storeFile('dev', 'a.txt', 'soup');
            await exporter.start();
            expect(downloads).toHaveLength(1);
        });
    });

    describe('with Google sign-in', () => {
        async function signedIn(now: () => number) {
            const fake = new FakePassel({ now });
            const auth = new AuthSession({ baseUrl: origin, storage: new MemoryTokenStorage(), lock: localLock(), fetch: fake.fetch, now });
            const nonce = newNonce();
            await auth.signInWithGoogle(FakePassel.googleIdToken('sam', nonce), nonce);
            fake.storeFile('google:sam', 'a.txt', 'soup');
            fake.requests.length = 0;
            return { fake, auth, api: new ApiClient({ baseUrl: origin, credentials: auth, fetch: fake.fetch, retryDelays: [0, 0, 0] }) };
        }

        it('refreshes a token that is close to its end first, once the place is chosen', async () => {
            let time = Date.parse('2026-12-22T12:00:00Z');
            const { fake, api } = await signedIn(() => time);
            const { exporter } = exporting({
                fake,
                api,
                picker: () => {
                    // The user takes their time over it: the token has half a minute left by then.
                    time += 870_000;
                    return Promise.resolve(new DiskFile());
                },
            });
            await exporter.start();
            expect(exporter.state.phase).toBe('saved');
            expect(fake.requests).toEqual(['POST /api/auth/refresh', route]);
        });

        it('tells a refresh refused for coming too often from an export that is running', async () => {
            let time = Date.parse('2026-12-22T12:00:00Z');
            const { fake, api } = await signedIn(() => time);
            time += 3_600_000;
            const { exporter } = exporting({ fake, api, now: () => time });
            fake.limitNext('/api/auth/refresh', 90);
            await exporter.start();
            expect(exporter.state).toMatchObject({ phase: 'failed', message: 'Slow down, try again in 90 s.', retryAt: time + 90_000 });
            expect(fake.requests).toEqual(['POST /api/auth/refresh']);
        });

        it('says when the sign-in is gone', async () => {
            const { fake, auth, api } = await signedIn(Date.now);
            await auth.signOut();
            const { exporter, disk } = exporting({ fake, api });
            await exporter.start();
            expect(exporter.state).toMatchObject({ phase: 'failed', message: expect.stringContaining('refused your sign-in') });
            expect(disk.content).toBeNull();
        });
    });
});
