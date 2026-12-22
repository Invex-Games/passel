// @vitest-environment jsdom
// The page with Google sign-in, against the fake API, with tokens in localStorage as a production build keeps them.
import { AuthSession, browserDeviceName, localLock, newNonce, webStorageTokens } from '@passel/core';
import { FakePassel, FakeScreen, pngBytes } from '@passel/core/testing';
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

    it('stops an export of the files when this browser signs out, here or in another tab', async () => {
        const removed: string[] = [];
        vi.stubGlobal('showSaveFilePicker', () =>
            Promise.resolve({
                name: 'my files.zip',
                getFile: () => Promise.resolve({ size: 0 }),
                // The disk never finishes a write.
                createWritable: () => Promise.resolve({ write: () => new Promise(() => {}), close: () => {}, abort: () => Promise.resolve() }),
                remove: () => Promise.resolve(void removed.push('removed')),
            }),
        );
        for (const signOut of [
            () => [...document.body.querySelectorAll('button')].filter((b) => b.textContent!.trim() === 'Sign out').at(-1)!.click(),
            () => {
                localStorage.clear();
                window.dispatchEvent(new StorageEvent('storage', { key: null }));
            },
        ]) {
            await signInElsewhere('ada');
            fake.storeFile('google:ada', 'a.txt', 'soup');
            component = mount(Page, { target: document.body.appendChild(document.createElement('div')) });
            await settle();
            button('Account').click();
            await settle();
            button('Download files').click();
            await settle();
            expect(fake.exportsFiles('google:ada')).toBe(true);

            signOut();
            await settle();
            expect(fake.exportsFiles('google:ada')).toBe(false);
            expect(document.body.textContent).not.toContain('Export your data');
            await unmount(component);
            component = undefined;
        }
    });

    it('forgets the pictures of one user when another signs in, and all of them on sign-out', async () => {
        const screen = new FakeScreen();
        vi.stubGlobal('URL', screen.URL);
        vi.stubGlobal('IntersectionObserver', screen.IntersectionObserver);
        fake.storeFile('google:ada', 'ada.png', pngBytes(20));
        fake.storeFile('google:bo', 'bo.png', pngBytes(30));
        const sizes = () => [...screen.urls.values()].map((blob) => blob.size);
        const pictures = () => [...document.querySelectorAll<HTMLImageElement>('article img')].map((img) => img.src);
        const names = () => [...document.querySelectorAll('article bdi')].map((name) => name.textContent);

        await signInElsewhere('ada');
        component = mount(Page, { target: document.body.appendChild(document.createElement('div')) });
        await settle();
        expect(names()).toEqual(['ada.png']);
        const [ada] = pictures();
        expect([...screen.urls.keys()]).toEqual([ada]);

        await signInElsewhere('bo');
        await settle();
        expect(names()).toEqual(['bo.png']);
        expect(pictures()).not.toContain(ada);
        expect([...screen.urls.keys()]).toEqual(pictures());
        expect(sizes()).toHaveLength(1);

        localStorage.clear();
        window.dispatchEvent(new StorageEvent('storage', { key: null }));
        await settle();
        expect(document.querySelector('article')).toBeNull();
        expect(sizes()).toEqual([]);
    });

    it('lists the devices on the account screen, names this browser, and signs another device out', async () => {
        await signInElsewhere('ada');
        const phone = fake.addDevice('google:ada', { name: 'Pixel 8', kind: 'android', lastSeenAt: '2026-01-01T00:00:00.000Z' });
        component = mount(Page, { target: document.body.appendChild(document.createElement('div')) });
        await settle();

        button('Account').click();
        await settle();
        // Signed in by another tab before it could describe itself, this browser describes itself now.
        const name = browserDeviceName();
        expect(fake.devices('google:ada').map((d) => [d.name, d.kind])).toEqual([
            [name, 'web'],
            ['Pixel 8', 'android'],
        ]);
        const rows = () => [...document.body.querySelectorAll('li')].map((li) => li.textContent!);
        expect(rows()[0]).toContain('This device');
        expect(rows()[1]).toContain('Pixel 8');

        document.body.querySelector<HTMLButtonElement>('button[aria-label="Sign out Pixel 8"]')!.click();
        await settle();
        const dialog = document.body.querySelector('[role="alertdialog"]')!;
        [...dialog.querySelectorAll('button')].find((b) => b.textContent!.trim() === 'Sign out')!.click();
        await settle();
        expect(fake.devices('google:ada').map((d) => d.id)).not.toContain(phone);
        expect(rows()).toHaveLength(1);
    });

    it('signs this browser out from its own row in the device list, as Sign out does', async () => {
        await signInElsewhere('ada');
        component = mount(Page, { target: document.body.appendChild(document.createElement('div')) });
        await settle();
        button('Account').click();
        await settle();

        document.body.querySelector<HTMLButtonElement>('li button')!.click();
        await settle();
        const dialog = document.body.querySelector('[role="alertdialog"]')!;
        expect(dialog.textContent).toContain('Sign out this device?');
        [...dialog.querySelectorAll('button')].find((b) => b.textContent!.trim() === 'Sign out')!.click();
        await settle();

        expect(localStorage.getItem('passel.session')).toBeNull();
        expect(fake.devices('google:ada')).toEqual([]);
        expect(document.body.textContent).toContain('Send links, notes and files between your own devices.');
    });

    it('signs out from the account screen’s Sign out, with no error as the feed under it goes', async () => {
        await signInElsewhere('ada');
        component = mount(Page, { target: document.body.appendChild(document.createElement('div')) });
        await settle();
        button('Account').click();
        await settle();
        [...document.querySelectorAll('section button')].find((b) => b.textContent!.trim() === 'Sign out' && !b.getAttribute('aria-label'))!.click();
        await settle();
        expect(localStorage.getItem('passel.session')).toBeNull();
    });
});
