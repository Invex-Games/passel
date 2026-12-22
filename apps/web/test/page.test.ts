// @vitest-environment jsdom
// The page under the development scheme, as a development build runs it, against the fake API: from the feed to the
// account screen, and through deleting the account.
import { FakePassel, FakeScreen, fakeXhr, pngBytes } from '@passel/core/testing';
import { flushSync, mount, tick, unmount } from 'svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import Page from '../src/routes/+page.svelte';

let fake: FakePassel;
let component: ReturnType<typeof mount> | undefined;

beforeEach(() => {
    fake = new FakePassel({ retryMs: 0 });
    // The page calls relative /api paths, which the fake reads against its own origin.
    const fetch = (input: RequestInfo | URL, init?: RequestInit) =>
        fake.fetch(typeof input === 'string' ? new URL(input, 'http://passel.test') : input, init);
    vi.stubGlobal('fetch', fetch);
    vi.stubGlobal('XMLHttpRequest', fakeXhr(fetch));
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

    it('goes on sending a file while the account screen is open, and stops it when the account is deleted', async () => {
        await render();
        const uploads: Request[] = [];
        let release = () => {};
        fake.intercept = async (request) => {
            if (!request.url.endsWith('/api/uploads')) return undefined;
            uploads.push(request);
            await new Promise<void>((resolve, reject) => {
                release = resolve;
                request.signal.addEventListener('abort', () => reject(request.signal.reason));
            });
            return undefined;
        };
        choose(new File(['a'], 'a.txt'));
        await settle();
        button('Account').click();
        await settle();
        release();
        await settle();
        expect(fake.items('dev')).toEqual([expect.objectContaining({ kind: 'file', name: 'a.txt' })]);

        button('Back to feed').click();
        choose(new File(['b'], 'b.txt'));
        await settle();
        button('Account').click();
        await settle();
        button('Delete account…').click();
        await settle();
        button('Delete for good').click();
        await settle();
        expect(uploads).toHaveLength(2);
        expect(uploads[1]!.signal.aborted).toBe(true);
        expect(visibleHeadings()).toEqual(['Your account is deleted']);
    });

    it('sends a file and saves it, with the sign-in in a header, and its name in no address, log or error', async () => {
        const logged = (['log', 'info', 'warn', 'error', 'debug'] as const).map((level) => vi.spyOn(console, level));
        const unhandled = vi.fn();
        window.addEventListener('error', unhandled);
        window.addEventListener('unhandledrejection', unhandled);
        const requests: Request[] = [];
        fake.intercept = async (request) => void requests.push(request);
        const blobs: Blob[] = [];
        // jsdom's URL makes no object URLs.
        class PageUrl extends URL {
            static override createObjectURL = (blob: Blob) => `blob:${blobs.push(blob)}`;
            static override revokeObjectURL = () => {};
        }
        vi.stubGlobal('URL', PageUrl);
        const clicked: HTMLAnchorElement[] = [];
        const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
            clicked.push(this);
        });
        try {
            await render();
            choose(new File(['<script>alert(1)</script>'], 'Private plans.html', { type: 'text/html' }));
            await settle();
            button('Save').click();
            await settle();

            expect(clicked.map((a) => [a.download, a.getAttribute('href'), a.target])).toEqual([['Private plans.html', 'blob:1', '']]);
            // Whatever the file is, the browser is told only that it is bytes.
            expect(blobs[0]!.type).toBe('application/octet-stream');
            expect(blobs[0]!.size).toBe(25);
            const transfers = requests.filter((r) => r.url.endsWith('/uploads') || r.url.endsWith('/file'));
            expect(transfers).toHaveLength(2);
            for (const request of transfers) expect(request.headers.get('Authorization')).toBe('Dev dev');
            for (const request of requests) expect(decodeURIComponent(request.url)).not.toMatch(/Private|Dev/);
            for (const spy of logged) expect(JSON.stringify(spy.mock.calls)).not.toContain('Private');
            expect(unhandled).not.toHaveBeenCalled();
        } finally {
            click.mockRestore();
            for (const spy of logged) spy.mockRestore();
            window.removeEventListener('error', unhandled);
            window.removeEventListener('unhandledrejection', unhandled);
        }
    });
});

describe('the pictures of images on the page', () => {
    let screen: FakeScreen;
    const asked = () => fake.requests.filter((request) => request.endsWith('/thumbnail')).length;
    const onFeed = (element: Element) => element.closest('.hidden') === null;

    /** A feed with an image, whose picture has arrived. */
    async function start(): Promise<void> {
        screen = new FakeScreen(onFeed);
        vi.stubGlobal('URL', screen.URL);
        vi.stubGlobal('IntersectionObserver', screen.IntersectionObserver);
        fake.storeFile('dev', 'cat.png', pngBytes());
        await render();
        expect(document.querySelectorAll('article img')).toHaveLength(1);
        expect(screen.urls.size).toBe(1);
    }

    it('stay for the way back from the account screen', async () => {
        await start();
        button('Account').click();
        await settle();
        screen.show(onFeed);
        button('Back to feed').click();
        await settle();
        screen.show(onFeed);
        await settle();
        expect(screen.urls.size).toBe(1);
        expect(asked()).toBe(1);
    });

    it('go when the account is deleted, before it is, and come back if it wasn’t', async () => {
        await start();
        let kept = -1;
        let refuse = true;
        fake.intercept = async (request) => {
            if (request.method !== 'DELETE') return undefined;
            kept = screen.urls.size;
            return refuse ? Response.json({ status: 400 }, { status: 400 }) : undefined;
        };
        const deleteAccount = async () => {
            button('Account').click();
            await settle();
            screen.show(onFeed);
            button('Delete account…').click();
            await settle();
            button('Delete for good').click();
            await settle();
        };
        await deleteAccount();
        expect(kept).toBe(0);
        expect(fake.hasUser('dev')).toBe(true);
        button('Back to feed').click();
        await settle();
        screen.show(onFeed);
        await settle();
        expect(screen.urls.size).toBe(1);
        expect(asked()).toBe(2);

        refuse = false;
        await deleteAccount();
        expect(visibleHeadings()).toEqual(['Your account is deleted']);
        expect(screen.urls.size).toBe(0);
    });
});

describe('exporting the files from the page', () => {
    /** Gives the browser a file picker that answers one file, and holds the export back at its first write. */
    function stubPicker() {
        let release = () => {};
        const held = new Promise<void>((resolve) => (release = resolve));
        const calls: string[] = [];
        const log = (call: string) => () => Promise.resolve(void calls.push(call));
        const handle = {
            name: 'my files.zip',
            getFile: () => Promise.resolve({ size: 0 }),
            createWritable: () => Promise.resolve({ write: () => held, close: log('close'), abort: log('abort') }),
            remove: log('remove'),
        };
        vi.stubGlobal('showSaveFilePicker', () => Promise.resolve(handle));
        return { calls, release };
    }

    function leaving(): boolean {
        const event = new Event('beforeunload', { cancelable: true });
        window.dispatchEvent(event);
        return event.defaultPrevented;
    }

    async function start(): Promise<void> {
        fake.storeFile('dev', 'a.txt', 'soup');
        await render();
        button('Account').click();
        await settle();
        button('Download files').click();
        await settle();
        expect(fake.exportsFiles('dev')).toBe(true);
    }

    it('goes on at the feed, asks before the page is left, and says there that it is saved', async () => {
        const { calls, release } = stubPicker();
        await start();
        button('Back to feed').click();
        await settle();
        expect(fake.exportsFiles('dev')).toBe(true);
        expect(leaving()).toBe(true);
        expect(document.body.textContent).not.toContain('Saved as');

        release();
        await settle();
        expect(calls).toEqual(['close']);
        expect(leaving()).toBe(false);
        expect(document.body.textContent).toContain('Saved as “my files.zip”');
    });

    it('says at the feed that it broke off, and leads to why', async () => {
        const { calls, release } = stubPicker();
        await start();
        button('Back to feed').click();
        await settle();
        fake.breakExports();
        release();
        await settle();
        expect(calls).toEqual(['abort', 'remove']);
        expect(document.body.textContent).toContain('Your files weren’t exported.');

        const notice = [...document.body.querySelectorAll('[role="status"]')].find((s) => s.textContent!.includes('weren’t exported'))!;
        notice.querySelector('button')!.click();
        await settle();
        expect(visibleHeadings()).toEqual(['Account']);
        expect(document.querySelector('[role="alert"]')!.textContent).toContain('The export broke off');
    });

    it('says at the feed that it was stopped, when the user goes back before it has', async () => {
        const { calls, release } = stubPicker();
        await start();
        document.querySelector<HTMLButtonElement>('[aria-label="Cancel downloading your files"]')!.click();
        await settle();
        button('Back to feed').click();
        await settle();
        expect(document.body.textContent).not.toContain('The export was stopped');

        release();
        await settle();
        expect(calls).toEqual(['abort', 'remove']);
        expect(document.body.textContent).toContain('The export was stopped, and nothing was saved.');
    });

    it('says at the feed that there were no files', async () => {
        const { calls } = stubPicker();
        let answer = () => {};
        const held = new Promise<void>((resolve) => (answer = resolve));
        fake.intercept = async (request, next) => {
            if (!request.url.endsWith('/api/me/export/files')) return undefined;
            await held;
            return next();
        };
        await render();
        button('Account').click();
        await settle();
        button('Download files').click();
        await settle();
        button('Back to feed').click();
        await settle();
        expect(document.body.textContent).not.toContain('You have no files to export.');

        answer();
        await settle();
        expect(document.body.textContent).toContain('You have no files to export.');
        expect(calls).toEqual(['abort', 'remove']);
    });

    it('stops when the account is deleted, and leaves no file', async () => {
        const { calls, release } = stubPicker();
        await start();
        button('Delete account…').click();
        await settle();
        let exportingDuringDelete = true;
        fake.intercept = (request) => {
            if (request.method === 'DELETE') exportingDuringDelete = fake.exportsFiles('dev');
            return undefined;
        };
        button('Delete for good').click();
        release();
        await settle();
        expect(exportingDuringDelete).toBe(false);
        expect(calls).toEqual(['abort', 'remove']);
        expect(visibleHeadings()).toEqual(['Your account is deleted']);
        expect(leaving()).toBe(false);
    });
});

/** Chooses files as the file picker would. */
function choose(...files: File[]): void {
    const input = document.querySelector<HTMLInputElement>('input[type=file]')!;
    Object.defineProperty(input, 'files', { value: files, configurable: true });
    input.dispatchEvent(new Event('change', { bubbles: true }));
}
