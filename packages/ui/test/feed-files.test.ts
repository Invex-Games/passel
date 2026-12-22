// @vitest-environment jsdom
// Files on the feed screen: sending them, with their progress, and saving them.
import { ApiClient, FeedStore, FileSaver, FileSender, maxFileSize, xhrUpload, type SavedFile } from '@passel/core';
import { FakePassel, fakeXhr } from '@passel/core/testing';
import { flushSync, mount, tick, unmount, type ComponentProps } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import FeedScreen from '../src/components/FeedScreen.svelte';
import { transferEvent, type TransferContent } from './transfer.ts';

vi.hoisted(() => {
    window.matchMedia ??= (query: string) =>
        ({ matches: false, media: query, addEventListener: () => {}, removeEventListener: () => {} }) as unknown as MediaQueryList;
});

let component: ReturnType<typeof mount> | undefined;

afterEach(async () => {
    if (component) await unmount(component);
    component = undefined;
    document.body.innerHTML = '';
    vi.unstubAllGlobals();
});

async function settle(): Promise<void> {
    for (let i = 0; i < 12; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

async function render(props: Partial<ComponentProps<typeof FeedScreen>> = {}, prepare: (fake: FakePassel) => void = () => {}) {
    const fake = new FakePassel();
    prepare(fake);
    vi.stubGlobal('XMLHttpRequest', fakeXhr(fake.fetch));
    const api = new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, upload: xhrUpload, retryDelays: [0], random: () => 0 });
    const store = new FeedStore({ api, random: () => 0 });
    const files = new FileSender({ api, feed: store });
    const saved: SavedFile[] = [];
    const saver = new FileSaver({ api, feed: store, save: (file) => saved.push(file) });
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(FeedScreen, { target, props: { store, user: 'dev', files, saver, ...props } });
    await settle();
    return { fake, files, saver, saved, store, target };
}

/** Holds the requests a test picks until it lets them go. */
function hold(fake: FakePassel, path: string): () => void {
    let release = () => {};
    const released = new Promise<void>((resolve) => (release = resolve));
    fake.intercept = async (request) => {
        if (new URL(request.url).pathname === path) await Promise.race([released, aborted(request.signal)]);
        return undefined;
    };
    return release;
}

const aborted = (signal: AbortSignal) =>
    new Promise<never>((_, reject) => signal.addEventListener('abort', () => reject(signal.reason), { once: true }));

const file = (name: string, content = 'hello') => new File([content], name);

function button(name: string): HTMLButtonElement {
    const found = [...document.querySelectorAll('button')].find((b) => (b.getAttribute('aria-label') ?? b.textContent!.trim()) === name);
    if (!found) throw new Error(`No button “${name}” in: ${document.body.textContent}`);
    return found;
}

const has = (name: string) => {
    try {
        return Boolean(button(name));
    } catch {
        return false;
    }
};

const sendingList = () => document.querySelector('ul[aria-label="Files being sent"]');

function choose(...files: File[]): void {
    const input = document.querySelector<HTMLInputElement>('input[type=file]')!;
    Object.defineProperty(input, 'files', { value: files, configurable: true });
    input.dispatchEvent(new Event('change', { bubbles: true }));
}

function fire(type: 'dragover' | 'drop' | 'paste', content: TransferContent, on: EventTarget = document.body): Event {
    const event = transferEvent(type, content);
    on.dispatchEvent(event);
    flushSync();
    return event;
}

describe('sending files from the feed screen', () => {
    it('opens the file picker, and sends what was chosen into the feed', async () => {
        const { fake, target } = await render();
        const input = document.querySelector<HTMLInputElement>('input[type=file]')!;
        const click = vi.spyOn(input, 'click').mockImplementation(() => {});
        button('Send a file').click();
        expect(click).toHaveBeenCalledOnce();
        expect(input.multiple).toBe(true);

        choose(file('a.txt'), file('b.pdf'));
        await settle();
        expect(fake.items('dev').map((i) => i.kind === 'file' && i.name)).toEqual(['b.pdf', 'a.txt']);
        expect(sendingList()).toBeNull();
        expect([...target.querySelectorAll('article')].map((a) => a.querySelector('bdi')!.textContent)).toEqual(['b.pdf', 'a.txt']);
        expect(target.querySelector('[role=status].sr-only')!.textContent).toBe('Sent b.pdf.');
    });

    it('shows an upload’s progress to everyone, and cancels it', async () => {
        const { fake, files } = await render();
        hold(fake, '/api/uploads');
        choose(file('film.mp4', 'x'.repeat(2048)));
        await settle();

        const bar = sendingList()!.querySelector('[role=progressbar]')!;
        expect(bar.getAttribute('aria-label')).toBe('Sending film.mp4');
        expect(bar.getAttribute('aria-valuenow')).toBe('50');
        expect(bar.getAttribute('aria-valuetext')).toBe('1 KB of 2 KB');
        expect(document.querySelector('[role=status].sr-only')!.textContent).toBe('Sending film.mp4.');

        button('Cancel sending film.mp4').focus();
        button('Cancel sending film.mp4').click();
        await settle();
        expect(files.busy).toBe(false);
        expect(sendingList()).toBeNull();
        // The focused button went with its card, so the focus goes to the button that sends another.
        expect(document.activeElement).toBe(button('Send a file'));
        expect(fake.items('dev')).toEqual([]);
    });

    it('says why a file wasn’t sent, and starts it again, keeping the keyboard focus on its card', async () => {
        const { fake } = await render();
        let refuse = true;
        fake.intercept = async (request) => {
            if (refuse && new URL(request.url).pathname === '/api/uploads') throw new TypeError('offline');
            return undefined;
        };
        choose(file('a.txt'));
        await settle();
        expect(sendingList()!.querySelector('[role=alert]')!.textContent).toContain('The upload stopped before it finished');

        refuse = false;
        hold(fake, '/api/uploads');
        button('Try again: a.txt').focus();
        button('Try again: a.txt').click();
        await settle();
        expect(document.activeElement).toBe(sendingList()!.querySelector('li'));
        expect(has('Cancel sending a.txt')).toBe(true);
    });

    it('refuses a file that is too large before uploading it, with nothing to try again', async () => {
        const { fake } = await render();
        const huge = file('huge.iso');
        Object.defineProperty(huge, 'size', { value: maxFileSize + 1 });
        choose(huge);
        await settle();
        expect(sendingList()!.querySelector('[role=alert]')!.textContent).toBe('It’s too large. A file can be at most 100 MB.');
        expect(has('Try again: huge.iso')).toBe(false);
        expect(fake.requests).not.toContain('POST /api/uploads');
        button('Remove huge.iso').click();
        await settle();
        expect(sendingList()).toBeNull();
    });

    it('counts down an upload limit on Try again', async () => {
        const { fake } = await render();
        fake.limitNext('/api/uploads', 30);
        choose(file('a.txt'));
        await settle();
        const wait = [...sendingList()!.querySelectorAll('button')].find((b) => b.textContent!.includes('Wait'))!;
        expect(wait.textContent).toMatch(/Wait (30|29) s/);
        expect(wait.disabled).toBe(true);
    });

    it('counts down on the files that a send limit holds back', async () => {
        const { fake, store } = await render();
        fake.limitNext('/api/items', 30);
        await store.send({ kind: 'note', text: 'One too many' });
        choose(file('a.txt'));
        await settle();
        expect(sendingList()!.textContent).toMatch(/Waiting (30|29) s/);
        expect(fake.requests).not.toContain('POST /api/uploads');
    });

    it('sends files dropped anywhere on the page, and says a folder can’t be sent', async () => {
        const { fake } = await render();
        const over = fire('dragover', { files: [file('a.txt')] }) as DragEvent;
        expect(over.defaultPrevented).toBe(true);
        expect(over.dataTransfer!.dropEffect).toBe('copy');
        expect(document.body.textContent).toContain('Drop to send');

        const drop = fire('drop', { files: [file('a.txt'), file('Holiday')], folders: ['Holiday'] });
        expect(drop.defaultPrevented).toBe(true);
        expect(document.body.textContent).not.toContain('Drop to send');
        await settle();
        expect(fake.items('dev').map((i) => i.kind === 'file' && i.name)).toEqual(['a.txt']);
        expect(document.body.textContent).toContain('Passel can’t send a folder');
    });

    it('leaves a drag of text to the browser', async () => {
        await render();
        expect(fire('dragover', { text: 'hello' }).defaultPrevented).toBe(false);
        expect(fire('drop', { text: 'hello' }).defaultPrevented).toBe(false);
    });

    it('sends a pasted picture, and leaves pasted text to the field', async () => {
        const { fake, target } = await render();
        const field = target.querySelector('textarea')!;
        expect(fire('paste', { text: 'hello' }, field).defaultPrevented).toBe(false);
        expect(fire('paste', { files: [file('image.png')], text: 'Total 42' }, field).defaultPrevented).toBe(false);
        expect(fire('paste', { files: [file('image.png')] }, field).defaultPrevented).toBe(true);
        await settle();
        expect(fake.items('dev')).toHaveLength(1);
    });

    it('takes nothing while another screen covers it, but still keeps a dropped file from opening', async () => {
        const { fake } = await render({ active: false });
        const over = fire('dragover', { files: [file('a.txt')] }) as DragEvent;
        expect(over.dataTransfer!.dropEffect).toBe('none');
        expect(fire('drop', { files: [file('a.txt')] }).defaultPrevented).toBe(true);
        expect(fire('paste', { files: [file('a.txt')] }).defaultPrevented).toBe(false);
        await settle();
        expect(fake.requests).not.toContain('POST /api/uploads');
    });

    it('asks before the page is left only while a file is on its way', async () => {
        const { fake } = await render();
        const leave = () => {
            const event = new Event('beforeunload', { cancelable: true });
            window.dispatchEvent(event);
            return event.defaultPrevented;
        };
        expect(leave()).toBe(false);
        const release = hold(fake, '/api/uploads');
        choose(file('a.txt'));
        await settle();
        expect(leave()).toBe(true);
        release();
        await settle();
        expect(leave()).toBe(false);
    });

    it('stops an upload when the screen goes, as after a sign-out', async () => {
        const { fake, files } = await render();
        hold(fake, '/api/uploads');
        choose(file('a.txt'));
        await settle();
        await unmount(component!);
        component = undefined;
        expect(files.state.sends).toEqual([]);
        await settle();
        expect(fake.items('dev')).toEqual([]);
    });

    it('leads elsewhere when it can’t send files itself, and offers nothing without either', async () => {
        const onsendfile = vi.fn();
        await render({ files: undefined, onsendfile });
        button('Send a file').click();
        expect(onsendfile).toHaveBeenCalledOnce();
        expect(document.querySelector('input[type=file]')).toBeNull();
        await unmount(component!);

        await render({ files: undefined });
        expect(has('Send a file')).toBe(false);
        expect(fire('dragover', { files: [file('a.txt')] }).defaultPrevented).toBe(false);
    });
});

describe('saving files from the feed screen', () => {
    const report = (fake: FakePassel) => fake.storeFile('dev', 'Report.pdf', '%PDF-1.7 hello');

    it('shows a file’s name, type and size, and saves its bytes under its name', async () => {
        const { saved, target } = await render({}, report);
        const card = target.querySelector('article')!;
        expect(card.querySelector('bdi')!.textContent).toBe('Report.pdf');
        expect(card.textContent).toContain('PDF · 14 bytes');
        expect(card.querySelector('a')).toBeNull();

        button('Save Report.pdf').click();
        await settle();
        expect(saved.map((s) => s.fileName)).toEqual(['Report.pdf']);
        expect(saved[0]!.body.type).toBe('application/octet-stream');
        expect(card.querySelector('[role=status]')!.textContent!.trim()).toBe('Saved');
    });

    it('shows the progress of a save, ignores a second click, and gives the focus back after Cancel', async () => {
        const { fake, saver, saved } = await render({}, report);
        const [item] = fake.items('dev');
        hold(fake, `/api/items/${item!.id}/file`);
        button('Save Report.pdf').click();
        await settle();
        const bar = document.querySelector('article [role=progressbar]')!;
        expect(bar.getAttribute('aria-valuetext')).toBe('0 bytes of 14 bytes');
        button('Saving Report.pdf').click();
        expect(fake.requests.filter((r) => r.endsWith('/file'))).toHaveLength(1);

        button('Cancel saving Report.pdf').click();
        await settle();
        expect(saver.busy).toBe(false);
        expect(saved).toEqual([]);
        expect(document.activeElement).toBe(button('Save Report.pdf'));
    });

    it('takes a double click as one', async () => {
        const { saved } = await render({}, report);
        const save = button('Save Report.pdf');
        save.dispatchEvent(new MouseEvent('click', { bubbles: true, detail: 1 }));
        await settle();
        save.dispatchEvent(new MouseEvent('click', { bubbles: true, detail: 2 }));
        await settle();
        expect(saved).toHaveLength(1);
    });

    it('says when Passel has lost a file, which can still be deleted', async () => {
        const { fake, saver } = await render({}, report);
        fake.intercept = async (request) => (request.url.endsWith('/file') ? Response.json({ status: 404 }, { status: 404 }) : undefined);
        button('Save Report.pdf').click();
        await settle();
        expect(document.querySelector('article [role=alert]')!.textContent).toBe('Couldn’t save it. Passel no longer has this file.');
        expect(document.body.textContent).not.toContain('was deleted');
        expect(has('Save Report.pdf')).toBe(true);
        expect(has('Delete Report.pdf')).toBe(true);

        // Its deletion was only on its way: the card goes, and the screen says so in its place.
        fake.remove('dev', fake.items('dev')[0]!.id);
        await settle();
        expect(document.querySelector('article')).toBeNull();
        expect(document.body.textContent).toContain('“Report.pdf” was deleted before it was saved.');
        button('Dismiss').click();
        await settle();
        expect(saver.state.size).toBe(0);
        expect(document.body.textContent).not.toContain('was deleted');
    });

    it('lets the client save in its own way, and has no Save button without a saver', async () => {
        const onsave = vi.fn();
        const { fake, saved } = await render({ onsave }, report);
        button('Save Report.pdf').click();
        expect(onsave).toHaveBeenCalledWith(fake.items('dev')[0]);
        expect(saved).toEqual([]);
        await unmount(component!);
        document.body.innerHTML = '';

        await render({ saver: undefined }, report);
        expect(document.querySelector('article')!.textContent).toContain('Report.pdf');
        expect(has('Save Report.pdf')).toBe(false);
    });
});
