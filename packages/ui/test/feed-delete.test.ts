// @vitest-environment jsdom
// Deleting items on the feed screen: asking first, how it goes on the card, and where the keyboard focus ends up.
import { ApiClient, FeedStore, FileSaver, type SavedFile } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { flushSync, mount, tick, unmount, type ComponentProps } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import FeedScreen from '../src/components/FeedScreen.svelte';

vi.hoisted(() => {
    window.matchMedia ??= (query: string) =>
        ({ matches: false, media: query, addEventListener: () => {}, removeEventListener: () => {} }) as unknown as MediaQueryList;
});

let component: ReturnType<typeof mount> | undefined;

afterEach(async () => {
    if (component) await unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

async function settle(): Promise<void> {
    for (let i = 0; i < 12; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

const note = (text: string) => ({ kind: 'note' as const, text });

/** The screen with a feed of notes, given oldest first. */
async function render(notes: string[], props: Partial<ComponentProps<typeof FeedScreen>> = {}, prepare: (fake: FakePassel) => void = () => {}) {
    const fake = new FakePassel();
    for (const text of notes) fake.store('dev', note(text));
    prepare(fake);
    const api = new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, retryDelays: [0], random: () => 0 });
    const store = new FeedStore({ api, random: () => 0 });
    const saved: SavedFile[] = [];
    const saver = new FileSaver({ api, feed: store, save: (file) => saved.push(file) });
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(FeedScreen, { target, props: { store, user: 'dev', saver, ...props } });
    await settle();
    return { fake, saved, store };
}

const nameOf = (b: Element) => b.getAttribute('aria-label') ?? b.textContent!.trim();

function button(name: string, root: ParentNode = document): HTMLButtonElement {
    const found = [...root.querySelectorAll('button')].find((b) => nameOf(b) === name);
    if (!found) throw new Error(`No button “${name}” among: ${[...root.querySelectorAll('button')].map(nameOf).join(', ')}`);
    return found;
}

const dialog = () => document.querySelector<HTMLElement>('[role="alertdialog"][data-state="open"]');
const cards = () => [...document.querySelectorAll<HTMLElement>('ol > li')];
const texts = () => cards().map((card) => card.querySelector('p')!.textContent);
const heading = () => [...document.querySelectorAll('h2')].find((h) => h.textContent === 'Your feed')!;
const statuses = () => [...document.querySelectorAll('[role=status]')].map((s) => s.textContent!.trim());

/** Opens the dialog as a keyboard user does: the button has the focus when it is pressed. */
async function ask(name: string): Promise<HTMLElement> {
    button(name).focus();
    button(name).click();
    await settle();
    return dialog()!;
}

async function confirm(name: string): Promise<void> {
    button('Delete', await ask(name)).click();
    await settle();
}

/** Holds back the answers to deletions until it lets them go. */
function holdDeletes(fake: FakePassel): () => void {
    let release = () => {};
    const released = new Promise<void>((resolve) => (release = resolve));
    fake.intercept = async (request) => {
        if (request.method === 'DELETE') await released;
        return undefined;
    };
    return release;
}

describe('deleting items from the feed screen', () => {
    it.each([
        ['note', note('Pick up milk\nand bread'), 'Delete note: Pick up milk and bread'],
        ['link', { kind: 'link' as const, url: 'https://example.com/a', title: 'An article' }, 'Delete link: An article'],
        ['file', { kind: 'file' as const, name: 'Report.pdf', size: 4, mediaType: 'application/pdf' }, 'Delete Report.pdf'],
    ])('asks before deleting a %s, and Cancel changes nothing', async (kind, item, name) => {
        const { fake } = await render([], {}, (f) => f.store('dev', item));
        const open = await ask(name);
        expect(open.querySelector('[data-alert-dialog-title]')!.textContent!.trim()).toBe(`Delete this ${kind}?`);
        expect(open.textContent).toContain('It goes from all your devices, and can’t be brought back.');
        expect(document.activeElement).toBe(button('Cancel', open));

        button('Cancel', open).click();
        await settle();
        expect(dialog()).toBeNull();
        expect(cards()).toHaveLength(1);
        expect(fake.requests.some((r) => r.startsWith('DELETE'))).toBe(false);
        expect(document.activeElement).toBe(button(name));
    });

    it('shows a deletion under way on the card, which can’t be deleted twice, and takes the card away when it is done', async () => {
        const { fake } = await render(['older', 'unwanted', 'newer']);
        const release = holdDeletes(fake);
        await confirm('Delete note: unwanted');
        expect(dialog()).toBeNull();
        expect(texts()).toEqual(['newer', 'unwanted', 'older']);
        expect(cards()[1]!.querySelector('article')!.getAttribute('aria-busy')).toBe('true');
        expect(cards()[1]!.textContent).toContain('Deleting…');
        expect(statuses()).toContain('Deleting the note.');

        // The button stays, with the focus, and does nothing.
        const busy = button('Deleting note: unwanted');
        expect(document.activeElement).toBe(busy);
        expect(busy.getAttribute('aria-disabled')).toBe('true');
        busy.click();
        await settle();
        expect(dialog()).toBeNull();

        release();
        await settle();
        expect(texts()).toEqual(['newer', 'older']);
        expect(statuses()).toContain('The note is deleted.');
        expect(fake.requests.filter((r) => r.startsWith('DELETE'))).toHaveLength(1);
        // The card that took its place.
        expect(document.activeElement).toBe(cards()[1]);
    });

    it('tells a screen reader how each of several deletions goes, a repeated one too', async () => {
        const { fake } = await render(['a note'], {}, (f) => f.store('dev', { kind: 'link', url: 'https://example.com/a', title: 'An article' }));
        const told = () => [...document.querySelectorAll('[role=status][aria-atomic=false] p')].map((p) => p.textContent);
        fake.intercept = (request) => (request.method === 'DELETE' ? new Response(null, { status: 403 }) : undefined);
        await confirm('Delete note: a note');
        const release = holdDeletes(fake);
        await confirm('Delete link: An article');
        expect(told()).toEqual(['', 'Deleting the link.']);
        button('Try again: delete note: a note').click();
        await settle();
        expect(told()).toEqual(['Deleting the note.', 'Deleting the link.']);
        release();
        await settle();
        expect(told()).toEqual(['The note is deleted.', 'The link is deleted.']);
    });

    it('moves the focus to the last card after the last is deleted, and to the heading once none is left', async () => {
        await render(['first', 'second']);
        await confirm('Delete note: first');
        expect(document.activeElement).toBe(cards()[0]);
        await confirm('Delete note: second');
        expect(document.body.textContent).toContain('Nothing here yet');
        expect(document.activeElement).toBe(heading());
    });

    it('leaves the focus alone when it isn’t on the card that goes', async () => {
        const { fake } = await render(['a', 'b']);
        const field = document.querySelector('textarea')!;
        field.focus();
        fake.remove('dev', fake.items('dev')[0]!.id);
        await settle();
        expect(texts()).toEqual(['a']);
        expect(document.activeElement).toBe(field);
    });

    it('says when a deletion failed, and tries again without asking again', async () => {
        const { fake } = await render(['older', 'unwanted']);
        fake.intercept = (request) => {
            if (request.method === 'DELETE') throw new TypeError('Failed to fetch');
            return undefined;
        };
        await confirm('Delete note: unwanted');
        const card = cards()[0]!;
        expect(card.querySelector('[role=alert]')!.textContent).toBe('Couldn’t delete it. Check your connection, then try again.');
        expect(card.querySelector('article')!.getAttribute('aria-busy')).toBe('false');
        expect(document.activeElement).toBe(button('Delete note: unwanted'));

        fake.intercept = null;
        const release = holdDeletes(fake);
        button('Try again: delete note: unwanted').focus();
        button('Try again: delete note: unwanted').click();
        await settle();
        expect(dialog()).toBeNull();
        expect(card.querySelector('[role=alert]')).toBeNull();
        expect(card.textContent).toContain('Deleting…');
        // Try again went with the message, so its card has the focus.
        expect(document.activeElement).toBe(card);
        release();
        await settle();
        expect(texts()).toEqual(['older']);
        expect(document.activeElement).toBe(cards()[0]);
    });

    it('counts down a 429 on Try again', async () => {
        const { fake } = await render(['unwanted']);
        fake.intercept = (request) =>
            request.method === 'DELETE' ? new Response(null, { status: 429, headers: { 'Retry-After': '30' } }) : undefined;
        await confirm('Delete note: unwanted');
        expect(cards()[0]!.querySelector('[role=alert]')!.textContent).toBe('Couldn’t delete it. Slow down, try again in 30 s.');
        const wait = [...cards()[0]!.querySelectorAll('button')].find((b) => /^Wait (30|29) s$/.test(b.textContent!.trim()))!;
        expect(wait.disabled).toBe(true);
    });

    it('closes the dialog when another device deletes the item first', async () => {
        const { fake } = await render(['older', 'unwanted']);
        await ask('Delete note: unwanted');
        fake.remove('dev', fake.items('dev')[0]!.id);
        await settle();
        expect(dialog()).toBeNull();
        expect(texts()).toEqual(['older']);
        expect(document.activeElement).toBe(cards()[0]);
        expect(fake.requests.some((r) => r.startsWith('DELETE'))).toBe(false);
    });

    it('says that a file deleted while it was being saved wasn’t saved, until that is dismissed', async () => {
        const { fake, saved } = await render(['a note'], {}, (f) => f.storeFile('dev', 'Report.pdf', '%PDF-1.7 hello'));
        fake.intercept = async (request) => {
            if (request.url.endsWith('/file')) await new Promise((_, reject) => request.signal.addEventListener('abort', () => reject(request.signal.reason)));
            return undefined;
        };
        button('Save Report.pdf').click();
        await settle();
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
        try {
            fake.remove('dev', fake.items('dev')[0]!.id);
            await vi.advanceTimersByTimeAsync(60_000);
            flushSync();
        } finally {
            vi.useRealTimers();
        }
        expect(texts()).toEqual(['a note']);
        expect(document.body.textContent).toContain('“Report.pdf” was deleted before it was saved.');
        expect(saved).toEqual([]);

        button('Dismiss').click();
        await settle();
        expect(document.body.textContent).not.toContain('was deleted before it was saved');
        expect(document.activeElement).toBe(heading());
    });
});
