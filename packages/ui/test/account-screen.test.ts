// @vitest-environment jsdom
import { ApiClient, ApiError, FileExporter } from '@passel/core';
import { flushSync, mount, tick, unmount } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import AccountDeletedScreen from '../src/components/AccountDeletedScreen.svelte';
import AccountScreen from '../src/components/AccountScreen.svelte';

vi.hoisted(() => {
    window.matchMedia ??= (query: string) =>
        ({
            matches: false,
            media: query,
            onchange: null,
            addEventListener: () => {},
            removeEventListener: () => {},
            addListener: () => {},
            removeListener: () => {},
            dispatchEvent: () => false,
        }) as MediaQueryList;
});

let component: ReturnType<typeof mount> | undefined;

type Handlers = { onback: () => void; onexport: () => Promise<void>; ondelete: () => Promise<void>; onsignout?: () => void };

function render(props: Partial<Handlers> = {}) {
    const target = document.body.appendChild(document.createElement('div'));
    const handlers = {
        onback: vi.fn<() => void>(),
        onexport: vi.fn<() => Promise<void>>(() => Promise.resolve()),
        ondelete: vi.fn<() => Promise<void>>(() => Promise.resolve()),
        ...props,
    };
    // The files' half of the export has tests of its own.
    const exporter = new FileExporter({ api: new ApiClient() });
    component = mount(AccountScreen, { target, props: { user: 'Sam Example', exporter, ...handlers } });
    flushSync();
    return { target, ...handlers };
}

function button(name: string | RegExp, root: ParentNode = document.body): HTMLButtonElement {
    const found = [...root.querySelectorAll('button')].find((b) =>
        typeof name === 'string' ? b.textContent!.trim() === name : name.test(b.textContent!),
    );
    if (!found) throw new Error(`No button ${name}`);
    return found;
}

const dialog = () => document.body.querySelector<HTMLElement>('[role="alertdialog"][data-state="open"]');

async function settle(): Promise<void> {
    for (let i = 0; i < 5; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

describe('AccountScreen', () => {
    it('downloads the items, and says so', async () => {
        const { onexport } = render();
        button('Download items').click();
        await settle();
        expect(onexport).toHaveBeenCalledOnce();
        expect(document.body.textContent).toContain('Your items are downloading.');
    });

    it('says when downloading the items failed', async () => {
        render({ onexport: vi.fn(() => Promise.reject(new ApiError(0, null))) });
        button('Download items').click();
        await settle();
        expect(document.body.textContent).toContain('Couldn’t download your items.');
    });

    it('asks before deleting, and Cancel deletes nothing', async () => {
        const { ondelete } = render();
        expect(dialog()).toBeNull();

        button('Delete account…').click();
        await settle();
        const open = dialog()!;
        expect(open).not.toBeNull();
        expect(open.textContent).toContain('Delete your account?');
        expect(open.textContent).toContain('can’t be undone');

        button('Cancel', open).click();
        await settle();
        expect(dialog()).toBeNull();
        expect(ondelete).not.toHaveBeenCalled();
    });

    it('deletes once the user confirms', async () => {
        const { ondelete } = render();
        button('Delete account…').click();
        await settle();
        button('Delete for good', dialog()!).click();
        await settle();
        expect(ondelete).toHaveBeenCalledOnce();
    });

    it('explains a 400, which means the page is signed in to another account, and closes the dialog', async () => {
        const refused = new ApiError(400, { status: 400, errors: { userId: ['No.'] } });
        render({ ondelete: vi.fn(() => Promise.reject(refused)) });
        button('Delete account…').click();
        await settle();
        button('Delete for good', dialog()!).click();
        await settle();

        expect(dialog()).toBeNull();
        expect(document.body.querySelector('[role="alert"]')!.textContent).toContain('signed in to another account');
    });

    it('says the deletion may not have happened when Passel could not be reached', async () => {
        render({ ondelete: vi.fn(() => Promise.reject(new ApiError(0, null))) });
        button('Delete account…').click();
        await settle();
        button('Delete for good', dialog()!).click();
        await settle();
        expect(document.body.querySelector('[role="alert"]')!.textContent).toContain('may not be deleted yet');
    });

    it('goes back to the feed, and signs out only when it can', async () => {
        const { onback } = render();
        button('Back to feed').click();
        expect(onback).toHaveBeenCalledOnce();
        expect(() => button('Sign out')).toThrow();
    });

    it('signs out', () => {
        const onsignout = vi.fn();
        render({ onsignout });
        button('Sign out').click();
        expect(onsignout).toHaveBeenCalledOnce();
    });
});

describe('AccountDeletedScreen', () => {
    it('says the account is deleted, and leaves with Done', () => {
        const target = document.body.appendChild(document.createElement('div'));
        const ondone = vi.fn();
        component = mount(AccountDeletedScreen, { target, props: { ondone } });
        flushSync();

        expect(target.querySelector('h1')!.textContent).toBe('Your account is deleted');
        expect(target.textContent).toContain('up to 90 days');
        button('Done', target).click();
        expect(ondone).toHaveBeenCalledOnce();
    });
});
