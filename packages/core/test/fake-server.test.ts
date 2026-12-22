// The fake API itself. Node passes an abort on to a Request's own signal through a weak reference, so an abort is lost
// if the Request has been collected by then: the fake must hold each one for as long as an abort can still matter.
import { setFlagsFromString } from 'node:v8';
import { runInNewContext } from 'node:vm';
import { describe, expect, it } from 'vitest';
import { FakePassel, heicBytes, pngBytes } from '../testing/fake-server.ts';
import { origin, settle } from './helpers.ts';

setFlagsFromString('--expose-gc');
const gc = runInNewContext('gc') as () => void;

/** Collects the garbage, and proves that it did: a Request that nothing holds is gone afterwards. */
async function collectGarbage(): Promise<void> {
    const unheld = new WeakRef(new Request(origin));
    // What a WeakRef refers to stays until the current job has ended.
    await settle(1);
    gc();
    expect(unheld.deref()).toBeUndefined();
}

function get(fake: FakePassel, path: string) {
    const controller = new AbortController();
    const response = fake.fetch(`${origin}${path}`, { headers: { Authorization: 'Dev dev' }, signal: controller.signal });
    return { controller, response };
}

describe('the fake API, when a request is aborted after a garbage collection', () => {
    it('ends an open stream', async () => {
        const fake = new FakePassel();
        const { controller, response } = get(fake, '/api/events');
        const reader = (await response).body!.getReader();
        await reader.read();
        expect(fake.openStreams('dev')).toBe(1);

        await collectGarbage();
        controller.abort();
        expect(fake.openStreams('dev')).toBe(0);
        await expect(reader.read()).rejects.toMatchObject({ name: 'AbortError' });
    });

    it('gives up a request that an intercept never answers', async () => {
        const fake = new FakePassel();
        fake.intercept = () => new Promise<Response>(() => {});
        const { controller, response } = get(fake, '/api/items');
        let error: unknown;
        response.catch((e: unknown) => (error = e));

        await collectGarbage();
        controller.abort();
        await settle(1);
        expect(error).toMatchObject({ name: 'AbortError' });
    });

    it('breaks off an export of files', async () => {
        const fake = new FakePassel();
        fake.storeFile('dev', 'notes.txt', 'Pick up milk');
        const { controller, response } = get(fake, '/api/me/export/files');
        const reader = (await response).body!.getReader();
        await reader.read();
        expect(fake.exportsFiles('dev')).toBe(true);

        await collectGarbage();
        controller.abort();
        expect(fake.exportsFiles('dev')).toBe(false);
        await expect(reader.read()).rejects.toMatchObject({ name: 'AbortError' });
    });
});

describe('the fake API’s thumbnails', () => {
    const bytes = (...start: Array<number | string>) =>
        new Uint8Array(start.flatMap((part) => (typeof part === 'number' ? [part] : [...new TextEncoder().encode(part)])));

    it('has one of a JPEG, PNG, GIF or WebP image, with the headers of the contract', async () => {
        const fake = new FakePassel();
        const images = [bytes(0xff, 0xd8, 0xff), pngBytes(), bytes('GIF89a'), bytes('RIFF', 0, 0, 0, 0, 'WEBPVP8 ')];
        const types = images.map((image, i) => fake.storeFile('dev', `${i}`, image).mediaType);
        expect(types).toEqual(['image/jpeg', 'image/png', 'image/gif', 'image/webp']);
        for (const item of fake.items('dev')) {
            const response = await get(fake, `/api/items/${item.id}/thumbnail`).response;
            expect(response.status).toBe(200);
            expect(Object.fromEntries(response.headers)).toEqual({
                'cache-control': 'no-store',
                'content-security-policy': 'sandbox',
                'content-type': 'image/webp',
                'x-content-type-options': 'nosniff',
            });
        }
    });

    it('has none of anything else, nor for anyone else', async () => {
        const fake = new FakePassel();
        const none = [
            fake.storeFile('dev', 'photo.heic', heicBytes()),
            fake.storeFile('dev', 'a.txt', 'soup'),
            fake.store('dev', { kind: 'note', text: 'soup' }),
            fake.store('dev', { kind: 'file', name: 'damaged.png', size: 9, mediaType: 'image/png' }),
            fake.storeFile('ada', 'cat.png', pngBytes()),
        ];
        for (const { id } of none) expect((await get(fake, `/api/items/${id}/thumbnail`).response).status).toBe(404);
    });

    it('can be made to refuse the next one with a 429', async () => {
        const fake = new FakePassel();
        const { id } = fake.storeFile('dev', 'cat.png', pngBytes());
        fake.limitNext('/api/items/{id}/thumbnail', 7);
        const refused = await get(fake, `/api/items/${id}/thumbnail`).response;
        expect([refused.status, refused.headers.get('Retry-After')]).toEqual([429, '7']);
        expect((await get(fake, `/api/items/${id}/thumbnail`).response).status).toBe(200);
    });
});
