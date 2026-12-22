// @vitest-environment jsdom
// The files' half of the export on the account screen, with a real exporter against the fake API.
import { ApiClient, FileExporter, type ExportTarget } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { createRawSnippet, flushSync, mount, tick, unmount } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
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

async function settle(): Promise<void> {
    for (let i = 0; i < 8; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

/** The account screen of a user with one file of 300 KB, and what happened to the place the user chose for the export. */
function render({ files = true }: { files?: boolean } = {}) {
    const fake = new FakePassel();
    if (files) fake.store('dev', { kind: 'file', name: 'big.bin', size: 307_200, mediaType: 'application/octet-stream' });
    const outcome: string[] = [];
    const place = { write: () => Promise.resolve() };
    const target: ExportTarget = {
        name: 'my files.zip',
        write: () => place.write(),
        keep: () => Promise.resolve(void outcome.push('kept')),
        discard: () => {
            outcome.push('discarded');
            return Promise.resolve(true);
        },
    };
    const exporter = new FileExporter({
        api: new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, retryDelays: [] }),
        choose: () => Promise.resolve(target),
        // Every piece shows.
        now: (() => {
            let time = Date.now();
            return () => (time += 1000);
        })(),
    });
    let note: () => string | null = () => null;
    const devices = createRawSnippet<[string | null]>((signOutNote) => {
        note = signOutNote;
        return { render: () => '<p>Devices</p>' };
    });
    component = mount(AccountScreen, {
        target: document.body.appendChild(document.createElement('div')),
        props: { user: 'Sam', onback: () => {}, onexport: () => Promise.resolve(), exporter, ondelete: () => Promise.resolve(), onsignout: () => {}, devices },
    });
    flushSync();
    /** Holds the export back at its next write, until the function it answers is called. */
    const hold = () => {
        let release = () => {};
        const held = new Promise<void>((resolve) => (release = resolve));
        place.write = () => held;
        return () => {
            place.write = () => Promise.resolve();
            release();
        };
    };
    return { fake, exporter, outcome, hold, note: () => note() };
}

/** A button by what a screen reader calls it. */
function button(name: string): HTMLButtonElement {
    const found = [...document.body.querySelectorAll('button')].find((b) => (b.getAttribute('aria-label') ?? b.textContent!).trim() === name);
    if (!found) throw new Error(`No button “${name}” in: ${document.body.textContent}`);
    return found;
}

const cancel = 'Cancel downloading your files';
const bar = () => document.body.querySelector('[role="progressbar"]');
const alert = () => document.body.querySelector('[role="alert"]')?.textContent;
const statuses = () => [...document.body.querySelectorAll('[role="status"]')].map((s) => s.textContent!.trim()).filter(Boolean);
const dialog = () => document.body.querySelector<HTMLElement>('[role="alertdialog"][data-state="open"]');

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

describe('exporting the files', () => {
    it('shows how far it is, then that the zip is saved', async () => {
        const { hold, outcome } = render();
        expect(bar()).toBeNull();
        const release = hold();
        const start = button('Download files');
        start.focus();
        start.click();
        await settle();

        expect(bar()!.getAttribute('aria-label')).toBe('Downloading your files');
        expect(bar()!.getAttribute('aria-valuetext')).toBe('0 bytes of 300 KB');
        expect(statuses()).toEqual(['Downloading your files.']);
        // The button keeps the focus, and does nothing meanwhile.
        expect(document.activeElement).toBe(button('Downloading…'));
        expect(button('Downloading…').getAttribute('aria-disabled')).toBe('true');
        button('Downloading…').click();

        release();
        await settle();
        expect(outcome).toEqual(['kept']);
        expect(bar()).toBeNull();
        expect(statuses()).toEqual(['Saved as “my files.zip” (300 KB).']);
        expect(document.activeElement).toBe(button('Download files'));
    });

    it('can be cancelled, which gives the focus back to the button that starts it', async () => {
        const { hold, outcome, fake } = render();
        const release = hold();
        button('Download files').click();
        await settle();
        button(cancel).focus();
        button(cancel).click();
        await settle();
        expect(fake.exportsFiles('dev')).toBe(false);
        expect(bar()!.getAttribute('aria-valuetext')).toBe('Stopping…');
        expect(() => button(cancel)).toThrow();

        release();
        await settle();
        expect(outcome).toEqual(['discarded']);
        expect(statuses()).toEqual(['The export was stopped, and nothing was saved.']);
        expect(document.activeElement).toBe(button('Download files'));
    });

    it('says when it breaks off, and starts again only when asked', async () => {
        const { hold, outcome, fake } = render();
        const release = hold();
        button('Download files').click();
        await settle();
        button(cancel).focus();
        fake.breakExports();
        release();
        await settle();
        expect(outcome).toEqual(['discarded']);
        expect(alert()).toContain('The export broke off, so nothing was saved.');
        // An alert speaks for itself.
        expect(statuses()).toEqual([]);
        expect(document.activeElement).toBe(button('Start again'));
        expect(fake.requests).toHaveLength(1);

        button('Start again').click();
        await settle();
        expect(alert()).toBeUndefined();
        expect(outcome).toEqual(['discarded', 'kept']);
    });

    it('says when there are no files, and when another export is running', async () => {
        const { fake } = render({ files: false });
        button('Download files').click();
        await settle();
        expect(statuses()).toEqual(['You have no files to export.']);

        fake.storeFile('dev', 'a.txt', 'soup');
        const elsewhere = await fake.fetch('http://passel.test/api/me/export/files', { headers: { Authorization: 'Dev dev' } });
        button('Download files').click();
        await settle();
        expect(alert()).toContain('Your files are being exported already');
        expect(button('Start again').getAttribute('aria-disabled')).toBe('false');
        await elsewhere.body!.cancel();
    });

    it('says that signing out and deleting the account stop it, only while it runs', async () => {
        const { hold, exporter, note } = render();
        const text = () => document.body.textContent!;
        button('Delete account…').click();
        await settle();
        expect(dialog()!.textContent).toContain('every link, note and file you’ve sent');
        expect(dialog()!.textContent).not.toContain('still being exported');
        expect(note()).toBeNull();
        expect(text()).not.toContain('Signing out stops');

        const release = hold();
        void exporter.start();
        await settle();
        expect(dialog()!.textContent).toContain('Your files are still being exported. Deleting your account stops that');
        expect(note()).toBe('It also stops the export of your files.');
        expect(text()).toContain('Signing out stops the export of your files.');

        release();
        await settle();
        expect(dialog()!.textContent).not.toContain('still being exported');
        expect(text()).not.toContain('Signing out stops');
    });
});
