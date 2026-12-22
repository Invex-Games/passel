import { describe, expect, it, vi } from 'vitest';
import { FileSaver } from '../src/file-saver.ts';
import type { SavedFile } from '../src/files.ts';
import { hold, settle, setup } from './helpers.ts';

function saver() {
    const { fake, api } = setup();
    const saved: SavedFile[] = [];
    const files = new FileSaver({ api, save: (file) => saved.push(file) });
    return { fake, files, saved };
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

        fake.remove('dev', item.id);
        await files.save(item);
        expect(files.state.get(item.id)?.message).toContain('isn’t in Passel any more');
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
        const files = new FileSaver({ api, save: vi.fn(() => { throw new Error('no'); }) });
        await files.save(item);
        expect(files.state.get(item.id)).toMatchObject({ phase: 'failed' });
    });
});
