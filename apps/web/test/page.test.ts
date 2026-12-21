// @vitest-environment jsdom
// The page under the development scheme, as a development build runs it, against the fake API: from the feed to the
// account screen, and through deleting the account.
import { FakePassel } from '@passel/core/testing';
import { flushSync, mount, tick, unmount } from 'svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import Page from '../src/routes/+page.svelte';

let fake: FakePassel;
let component: ReturnType<typeof mount> | undefined;

beforeEach(() => {
    fake = new FakePassel({ retryMs: 0 });
    // The page calls relative /api paths, which the fake reads against its own origin.
    vi.stubGlobal('fetch', (input: RequestInfo | URL, init?: RequestInit) =>
        fake.fetch(typeof input === 'string' ? new URL(input, 'http://passel.test') : input, init),
    );
});

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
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

/** The page's headings, but those inside a hidden part. */
function visibleHeadings(): string[] {
    return [...document.querySelectorAll('h1')].filter((h) => !h.closest('.hidden')).map((h) => h.textContent!);
}

async function render(): Promise<void> {
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(Page, { target });
    await settle();
}

describe('the page', () => {
    it('opens the account screen from the feed, and goes back', async () => {
        fake.store('dev', { kind: 'note', text: 'Pick up milk' });
        await render();
        expect(document.body.textContent).toContain('Pick up milk');

        button('Account').click();
        await settle();
        expect(visibleHeadings()).toEqual(['Account']);

        button('Back to feed').click();
        await settle();
        expect(visibleHeadings()).toEqual(['Passel']);
        expect(document.body.textContent).toContain('Pick up milk');
    });

    it('lists the development user’s devices on the account screen, but never describes one', async () => {
        fake.addDevice('dev', { name: 'Pixel 8', kind: 'android' });
        await render();
        button('Account').click();
        await settle();
        expect(document.body.querySelector('li')?.textContent).toContain('Pixel 8');
        expect(document.body.textContent).not.toContain('This device');
        expect(fake.requests).not.toContain('PUT /api/devices/current');
    });

    it('keeps a note being written while the account screen is open', async () => {
        await render();
        const field = document.querySelector('textarea')!;
        field.value = 'Half a thought';
        field.dispatchEvent(new Event('input', { bubbles: true }));

        button('Account').click();
        await settle();
        button('Back to feed').click();
        await settle();
        expect(document.querySelector('textarea')!.value).toBe('Half a thought');
    });

    it('pauses the feed while deleting, and restarts it when nothing was deleted', async () => {
        await render();
        expect(fake.openStreams('dev')).toBe(1);
        let streamsDuringDelete = -1;
        fake.intercept = async (request) => {
            if (request.method !== 'DELETE') return undefined;
            streamsDuringDelete = fake.openStreams('dev');
            return Response.json({ status: 400, errors: { userId: ['Not yours.'] } }, { status: 400 });
        };
        button('Account').click();
        await settle();
        button('Delete account…').click();
        await settle();
        button('Delete for good').click();
        await settle();

        expect(streamsDuringDelete).toBe(0);
        expect(fake.hasUser('dev')).toBe(true);
        expect(document.querySelector('[role="alert"]')!.textContent).toContain('signed in to another account');
        expect(fake.openStreams('dev')).toBe(1);
    });

    it('deletes the account once confirmed, shows that it is deleted, then starts again empty', async () => {
        fake.store('dev', { kind: 'note', text: 'Pick up milk' });
        await render();
        button('Account').click();
        await settle();

        button('Delete account…').click();
        await settle();
        expect(fake.hasUser('dev')).toBe(true);
        button('Delete for good').click();
        await settle();

        expect(fake.requests).toContain('DELETE /api/me');
        expect(visibleHeadings()).toEqual(['Your account is deleted']);
        expect(fake.openStreams()).toBe(0);

        // Under the development scheme the next request makes a new, empty user.
        button('Done').click();
        await settle();
        expect(document.body.textContent).toContain('Nothing here yet');
        expect(document.body.textContent).not.toContain('Pick up milk');
    });
});
