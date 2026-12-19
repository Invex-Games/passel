import { FakePassel } from '@passel/core/testing';
import { describe, expect, it } from 'vitest';
import { extensionId, productionApiOrigin } from '../src/config.ts';
import { startErrorReporting } from '../src/error-reporting.ts';

const origin = `chrome-extension://${extensionId}`;

function setup(production: boolean) {
    const fake = new FakePassel();
    const target = new EventTarget();
    const reporter = startErrorReporting({ production, version: '1.4.0', apiOrigin: productionApiOrigin, origin, target, fetch: fake.fetch });
    return { fake, target, reporter };
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('startErrorReporting', () => {
    it('does nothing in a development build', async () => {
        const { fake, target, reporter } = setup(false);
        expect(reporter).toBeNull();
        target.dispatchEvent(Object.assign(new Event('unhandledrejection'), { reason: new Error('boom') }));
        await settle();
        expect(fake.requests).toEqual([]);
    });

    it('reports to the API origin as the extension client in a production build', async () => {
        const { fake, target, reporter } = setup(true);
        expect(reporter?.endpoint).toBe(`${productionApiOrigin}/api/client-errors`);
        const error = new Error('The event stream closed unexpectedly');
        error.stack = `Error: The event stream closed unexpectedly\n    at read (${origin}/chunks/popup.js?x=1:2:3)`;
        target.dispatchEvent(Object.assign(new Event('error'), { error }));
        await settle();
        expect(fake.clientErrors).toEqual([
            {
                client: 'extension',
                appVersion: '1.4.0',
                message: 'Error: The event stream closed unexpectedly',
                stack: `Error: The event stream closed unexpectedly\n    at read (${origin}/chunks/popup.js:2:3)`,
            },
        ]);
    });
});
