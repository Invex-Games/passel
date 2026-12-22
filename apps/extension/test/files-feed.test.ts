// @vitest-environment jsdom
// The page in a tab, opened to save a file: that file has a card of its own above the feed.
import { ApiClient, FeedStore, FileSaver, FileSender, type SavedFile } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { flushSync, mount, tick, unmount } from 'svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import FilesFeed from '../entrypoints/files/FilesFeed.svelte';

vi.hoisted(() => {
    window.matchMedia ??= (query: string) =>
        ({ matches: false, media: query, addEventListener: () => {}, removeEventListener: () => {} }) as unknown as MediaQueryList;
});

let fake: FakePassel;
let component: ReturnType<typeof mount> | undefined;

beforeEach(() => {
    fake = new FakePassel();
});

afterEach(async () => {
    if (component) await unmount(component);
    component = undefined;
    document.body.innerHTML = '';
    location.hash = '';
});

async function settle(): Promise<void> {
    for (let i = 0; i < 12; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

async function open(saveId: string) {
    location.hash = `#save=${saveId}`;
    const api = new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, retryDelays: [0], random: () => 0 });
    const store = new FeedStore({ api, random: () => 0 });
    const saved: SavedFile[] = [];
    const files = new FileSender({ api, feed: store });
    const saver = new FileSaver({ api, feed: store, save: (file) => saved.push(file) });
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(FilesFeed, { target, props: { api, store, files, saver, user: 'dev', onaccount: () => {}, active: true } });
    await settle();
    return { saved };
}

const wanted = () => document.querySelector('section[aria-label="The file you’re saving"]');
const button = (name: string, root: ParentNode) =>
    [...root.querySelectorAll('button')].find((b) => (b.getAttribute('aria-label') ?? b.textContent!.trim()) === name)!;

describe('the file that the page was opened to save', () => {
    it('can be deleted from its own card, which goes with the one in the feed', async () => {
        const item = fake.storeFile('dev', 'film.mp4', 'frames');
        const { saved } = await open(item.id);
        expect(saved).toHaveLength(1);

        button('Delete film.mp4', wanted()!).focus();
        button('Delete film.mp4', wanted()!).click();
        await settle();
        button('Delete', document.querySelector('[role=alertdialog]')!).click();
        await settle();
        expect(fake.items('dev')).toEqual([]);
        expect(wanted()).toBeNull();
        expect(document.querySelectorAll('article')).toHaveLength(0);
        expect(document.activeElement?.textContent).toBe('Your feed');
    });

    it('goes when another device deletes it, and the page says that it wasn’t saved', async () => {
        const item = fake.storeFile('dev', 'film.mp4', 'frames');
        fake.intercept = async (request) => {
            if (request.url.endsWith('/file')) await new Promise((_, reject) => request.signal.addEventListener('abort', () => reject(request.signal.reason)));
            return undefined;
        };
        const { saved } = await open(item.id);
        expect(wanted()!.querySelector('[role=progressbar]')).not.toBeNull();
        fake.remove('dev', item.id);
        await settle();
        expect(wanted()).toBeNull();
        expect(document.body.textContent).toContain('“film.mp4” was deleted before it was saved.');
        expect(saved).toEqual([]);
    });

    it('says so when it was deleted before the page opened', async () => {
        const { saved } = await open('gone');
        expect(document.body.textContent).toContain('That file was deleted before it was saved.');
        expect(saved).toEqual([]);
    });
});
