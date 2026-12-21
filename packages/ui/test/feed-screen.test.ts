// @vitest-environment jsdom
import { ApiClient, FeedStore } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { createRawSnippet, flushSync, mount, unmount, type Snippet } from 'svelte';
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

function render(top?: Snippet) {
    const fake = new FakePassel();
    const api = new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, retryDelays: [0], random: () => 0 });
    const store = new FeedStore({ api, random: () => 0 });
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(FeedScreen, { target, props: { store, user: 'dev', ...(top ? { top } : {}) } });
    flushSync();
    const textarea = target.querySelector('textarea')!;
    const send = async (text: string) => {
        textarea.value = text;
        textarea.dispatchEvent(new Event('input', { bubbles: true }));
        flushSync();
        target.querySelector('form')!.requestSubmit();
        await vi.waitFor(() => expect(textarea.value).toBe(''));
    };
    return { fake, send, target };
}

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

describe('FeedScreen', () => {
    it('says how long to wait when a send is refused with 429, keeps the text, and counts down on the button', async () => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'Date'] });
        try {
            const { fake, target } = render();
            fake.limitNext('/api/items', 3);
            const textarea = target.querySelector('textarea')!;
            const button = target.querySelector<HTMLButtonElement>('form button')!;
            textarea.value = 'Keep me';
            textarea.dispatchEvent(new Event('input', { bubbles: true }));
            flushSync();
            target.querySelector('form')!.requestSubmit();
            await vi.advanceTimersByTimeAsync(0);
            flushSync();

            expect(target.textContent).toContain('Slow down, try again in 3 s.');
            expect(textarea.value).toBe('Keep me');
            expect(button.disabled).toBe(true);
            expect(button.textContent).toContain('Wait 3 s');

            await vi.advanceTimersByTimeAsync(1_000);
            flushSync();
            expect(button.textContent).toContain('Wait 2 s');
            await vi.advanceTimersByTimeAsync(2_000);
            flushSync();
            expect(button.disabled).toBe(false);
            expect(button.textContent).toContain('Send');

            button.click();
            await vi.advanceTimersByTimeAsync(0);
            flushSync();
            expect(fake.items('dev')).toEqual([expect.objectContaining({ kind: 'note', text: 'Keep me' })]);
        } finally {
            vi.useRealTimers();
        }
    });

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

    it('starts its content with the send field when given nothing to show above it', () => {
        const { target } = render();
        const main = target.querySelector('main')!;

        // The screen the web app shows: the app bar, then the send field first in the content.
        expect(target.querySelector('header')!.nextElementSibling).toBe(main);
        expect(main.firstElementChild!.querySelector('textarea')).not.toBeNull();
    });

    it('shows the top content under the app bar and above the send field', () => {
        const top = createRawSnippet(() => ({ render: () => '<section aria-label="This tab">Send this tab</section>' }));
        const { target } = render(top);
        const main = target.querySelector('main')!;

        const section = main.querySelector('section[aria-label="This tab"]')!;
        expect(section.textContent).toBe('Send this tab');
        expect(main.firstElementChild).toBe(section);
        expect(section.nextElementSibling!.querySelector('textarea')).not.toBeNull();
        expect(target.querySelector('header')!.compareDocumentPosition(section)).toBe(Node.DOCUMENT_POSITION_FOLLOWING);
    });
});
