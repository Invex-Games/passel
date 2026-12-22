// The fake API itself. Node passes an abort on to a Request's own signal through a weak reference, so an abort is lost
// if the Request has been collected by then: the fake must hold each one for as long as an abort can still matter.
import { setFlagsFromString } from 'node:v8';
import { runInNewContext } from 'node:vm';
import { describe, expect, it } from 'vitest';
import { FakePassel } from '../testing/fake-server.ts';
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
