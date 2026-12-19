import { FakePassel } from '@passel/core/testing';
import { describe, expect, it } from 'vitest';
import { startErrorReporting } from '../src/lib/error-reporting.ts';

const origin = 'https://passel.link';

function setup(production: boolean) {
    const fake = new FakePassel();
    const target = new EventTarget();
    // The web app posts to the relative path; resolve it against the page's origin, as a browser does.
    const fetch: typeof globalThis.fetch = (input, init) => fake.fetch(new URL(String(input), origin), init);
    const reporter = startErrorReporting({ production, version: '1.4.0', origin, target, fetch });
    return { fake, target, reporter };
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('startErrorReporting', () => {
    it('does nothing in a development build', async () => {
        const { fake, target, reporter } = setup(false);
        expect(reporter).toBeNull();
        target.dispatchEvent(Object.assign(new Event('error'), { error: new Error('boom') }));
        await settle();
        expect(fake.requests).toEqual([]);
    });

    it('reports unhandled errors and rejections as the web client in a production build', async () => {
        const { fake, target, reporter } = setup(true);
        expect(reporter).not.toBeNull();
        const error = new Error('boom');
        error.stack = `Error: boom\n    at f (${origin}/_app/immutable/chunks/feed.js?v=1:1:20)\n    at g (https://example.com/x.js:1:1)`;
        target.dispatchEvent(Object.assign(new Event('error'), { error }));
        target.dispatchEvent(Object.assign(new Event('unhandledrejection'), { reason: new TypeError('rejected') }));
        await settle();
        expect(fake.requests).toEqual(['POST /api/client-errors', 'POST /api/client-errors']);
        expect(fake.clientErrors).toEqual([
            {
                client: 'web',
                appVersion: '1.4.0',
                message: 'Error: boom',
                stack: `Error: boom\n    at f (${origin}/_app/immutable/chunks/feed.js:1:20)\n    at g ([url])`,
            },
            expect.objectContaining({ client: 'web', message: 'TypeError: rejected' }),
        ]);
    });
});
