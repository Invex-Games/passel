// @vitest-environment jsdom
// The page with Google sign-in, against the fake API, with tokens in localStorage as a production build keeps them.
import { AuthSession, localLock, newNonce, webStorageTokens } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { flushSync, mount, tick, unmount } from 'svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import Page from '../src/routes/+page.svelte';

let fake: FakePassel;
let component: ReturnType<typeof mount> | undefined;

const toFake = (input: RequestInfo | URL, init?: RequestInit) =>
    fake.fetch(typeof input === 'string' ? new URL(input, 'http://passel.test') : input, init);

beforeEach(() => {
    fake = new FakePassel({ retryMs: 0 });
    localStorage.clear();
    vi.stubEnv('VITE_PASSEL_AUTH', 'google');
    vi.stubGlobal('fetch', toFake);
});

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
    localStorage.clear();
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
});

async function settle(): Promise<void> {
    for (let i = 0; i < 10; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

function button(name: string): HTMLButtonElement {
    const found = [...document.body.querySelectorAll('button')].find((b) => b.textContent!.trim() === name);
    if (!found) throw new Error(`No button “${name}” in: ${document.body.textContent}`);
    return found;
}

/** Signs in as another tab would: through the same localStorage, then telling this tab with a storage event. */
async function signInElsewhere(subject: string): Promise<void> {
    const tab = new AuthSession({ storage: webStorageTokens(localStorage, 'passel.session'), lock: localLock(), fetch: toFake });
    const nonce = newNonce();
    await tab.signInWithGoogle(FakePassel.googleIdToken(subject, nonce, subject), nonce);
    window.dispatchEvent(new StorageEvent('storage', { key: 'passel.session' }));
}

describe('the page with Google sign-in', () => {
    it('does not restart the earlier account’s feed when another tab switched accounts during a failed deletion', async () => {
        await signInElsewhere('ada');
        component = mount(Page, { target: document.body.appendChild(document.createElement('div')) });
        await settle();
        expect(fake.openStreams('google:ada')).toBe(1);

        let release!: () => void;
        const held = new Promise<void>((resolve) => (release = resolve));
        fake.intercept = async (request) => {
            if (request.method !== 'DELETE') return undefined;
            await held;
            return Response.json({ status: 400, errors: { userId: ['Not yours.'] } }, { status: 400 });
        };

        button('Account').click();
        await settle();
        button('Delete account…').click();
        await settle();
        button('Delete for good').click();
        await settle();

        // Another tab signs in as someone else while the deletion is in flight, and then the deletion fails.
        await signInElsewhere('bo');
        await settle();
        release();
        await settle();

        expect(fake.hasUser('google:ada')).toBe(true);
        // Only the feed on screen, the new account's, holds a stream.
        expect(fake.openStreams('google:bo')).toBe(1);
        expect(fake.openStreams()).toBe(1);
    });
});
