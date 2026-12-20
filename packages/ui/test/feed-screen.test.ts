// @vitest-environment jsdom
import { ApiClient, FeedStore } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { flushSync, mount, unmount } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import FeedScreen from '../src/components/FeedScreen.svelte';

// jsdom has no matchMedia, which Svelte's prefersReducedMotion reads as the cards load. Hoisted above the imports.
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

function render() {
    const fake = new FakePassel();
    const api = new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, retryDelays: [0], random: () => 0 });
    const store = new FeedStore({ api, random: () => 0 });
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(FeedScreen, { target, props: { store, user: 'dev' } });
    flushSync();
    const textarea = target.querySelector('textarea')!;
    const send = async (text: string) => {
        textarea.value = text;
        textarea.dispatchEvent(new Event('input', { bubbles: true }));
        flushSync();
        target.querySelector('form')!.requestSubmit();
        await vi.waitFor(() => expect(textarea.value).toBe(''));
    };
    return { fake, send };
}

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

describe('FeedScreen', () => {
    it('sends a single URL as a link, and anything else as a note', async () => {
        const { fake, send } = render();
        await send('  https://example.com/article?id=42 ');
        await send('Read https://example.com later');

        const items = fake.items('dev');
        expect(items).toHaveLength(2);
        expect(items).toEqual(
            expect.arrayContaining([
                expect.objectContaining({ kind: 'link', url: 'https://example.com/article?id=42', title: null }),
                expect.objectContaining({ kind: 'note', text: 'Read https://example.com later' }),
            ]),
        );
    });
});
