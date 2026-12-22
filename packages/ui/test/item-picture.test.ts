// @vitest-environment jsdom
// The picture on the card of an image: when it is asked for, what stands in its place, and that nothing else changes.
import { ApiClient, FeedStore, FileSaver, Thumbnails } from '@passel/core';
import { FakePassel, FakeScreen, heicBytes, pngBytes } from '@passel/core/testing';
import { flushSync, mount, tick, unmount, type ComponentProps } from 'svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import FeedScreen from '../src/components/FeedScreen.svelte';

vi.hoisted(() => {
    window.matchMedia ??= (query: string) =>
        ({ matches: false, media: query, addEventListener: () => {}, removeEventListener: () => {} }) as unknown as MediaQueryList;
});

let component: ReturnType<typeof mount> | undefined;
let screen: FakeScreen;
let hidden = false;

beforeEach(() => {
    screen = new FakeScreen();
    vi.stubGlobal('URL', screen.URL);
    vi.stubGlobal('IntersectionObserver', screen.IntersectionObserver);
    hidden = false;
    vi.spyOn(document, 'hidden', 'get').mockImplementation(() => hidden);
});

afterEach(async () => {
    if (component) await unmount(component);
    component = undefined;
    document.body.innerHTML = '';
    // Whatever a test did, the screen takes every picture with it.
    expect([...screen.urls.keys()]).toEqual([]);
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
});

async function settle(): Promise<void> {
    for (let i = 0; i < 12; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

async function render(prepare: (fake: FakePassel) => void, props: Partial<ComponentProps<typeof FeedScreen>> = {}) {
    const fake = new FakePassel();
    prepare(fake);
    const api = new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, retryDelays: [0], random: () => 0 });
    const store = new FeedStore({ api, random: () => 0 });
    const thumbnails = new Thumbnails({ api, feed: store });
    const saver = new FileSaver({ api, feed: store, save: () => {} });
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(FeedScreen, { target, props: { store, user: 'dev', saver, thumbnails, ...props } });
    await settle();
    return { fake, store, thumbnails, asked: () => fake.requests.filter((request) => request.endsWith('/thumbnail')).length };
}

const cards = () => [...document.querySelectorAll('article')];
const area = (card = cards()[0]!) => card.querySelector('.aspect-4\\/3');
const picture = () => document.querySelector('article img');
const icon = () => area()!.querySelector('svg')!;
const isClear = (element: Element) => element.classList.contains('opacity-0');

/** What the browser does once it has the picture: jsdom loads none. */
function decode(): void {
    picture()!.dispatchEvent(new Event('load'));
    flushSync();
}

const cat = (fake: FakePassel) => fake.storeFile('dev', 'cat.png', pngBytes());

describe('the picture of an image', () => {
    it('stands above the name in place of the small icon, and says nothing to a screen reader', async () => {
        await render(cat);
        const [card] = cards();
        expect(area()!.compareDocumentPosition(card!.querySelector('bdi')!)).toBe(Node.DOCUMENT_POSITION_FOLLOWING);
        expect(card!.textContent).toContain('cat.png');
        expect(card!.textContent).toContain('Image · 8 bytes');
        // The one icon but for the Delete button's.
        expect(card!.querySelectorAll('svg')).toHaveLength(2);
        expect(icon().getAttribute('aria-hidden')).toBe('true');
        expect(picture()!.getAttribute('alt')).toBe('');
        expect(area()!.textContent!.trim()).toBe('');
        // Dragged, Chrome would hand the page a file to send.
        expect(picture()!.getAttribute('draggable')).toBe('false');
    });

    it('fades in over the icon once the browser has it, and changes nothing around it', async () => {
        let release = () => {};
        const { fake } = await render((fake) => {
            cat(fake);
            const held = new Promise<void>((resolve) => (release = resolve));
            fake.intercept = async (request) => void (request.url.endsWith('/thumbnail') && (await held));
        });
        /** All of the card but what is inside the picture's place, which has a fixed size. */
        const around = () => {
            const copy = cards()[0]!.cloneNode(true) as HTMLElement;
            area(copy)!.innerHTML = '';
            return copy.outerHTML;
        };
        const before = around();
        expect(picture()).toBeNull();
        expect(isClear(icon())).toBe(false);

        release();
        await settle();
        expect(fake.requests.filter((request) => request.endsWith('/thumbnail'))).toHaveLength(1);
        expect(isClear(picture()!)).toBe(true);
        expect(isClear(icon())).toBe(false);
        expect(around()).toBe(before);

        decode();
        expect(isClear(picture()!)).toBe(false);
        // The icon would show through a transparent picture.
        expect(isClear(icon())).toBe(true);
        expect(around()).toBe(before);
        expect([...picture()!.classList]).toContain('starting:opacity-0');
        for (const part of [picture()!, icon()]) {
            expect([...part.classList]).toEqual(expect.arrayContaining(['transition-opacity', 'motion-reduce:transition-none']));
        }
    });

    it('leaves the icon for good when there is none, in a place of the same size', async () => {
        const { asked } = await render((fake) => {
            fake.storeFile('dev', 'photo.heic', heicBytes());
            cat(fake);
        });
        const [withPicture, without] = cards();
        expect(area(without)!.className).toBe(area(withPicture)!.className);
        expect(without!.querySelector('img')).toBeNull();
        expect(without!.textContent).toContain('Image · ');
        expect(asked()).toBe(2);
        screen.show(() => false);
        screen.show(() => true);
        await settle();
        expect(asked()).toBe(2);
    });

    it('leaves the icon when the browser can’t show it', async () => {
        await render(cat);
        picture()!.dispatchEvent(new Event('error'));
        await settle();
        expect(isClear(picture()!)).toBe(true);
        expect(isClear(icon())).toBe(false);
    });

    it('is only an image’s by the API’s type: other files look as they did, and none is asked for', async () => {
        const { asked } = await render((fake) => {
            fake.storeFile('dev', 'a.txt', 'soup');
            // An image by its name alone.
            fake.storeFile('dev', 'drawing.svg', '<svg/>');
        });
        expect(cards()).toHaveLength(2);
        for (const card of cards()) {
            expect(area(card)).toBeNull();
            expect(card.querySelector('.size-12 svg')).not.toBeNull();
        }
        expect(asked()).toBe(0);
    });

    it('is not there when the client gives no pictures', async () => {
        const { asked } = await render(cat, { thumbnails: undefined });
        expect(area()).toBeNull();
        expect(cards()[0]!.querySelector('.size-12 svg')).not.toBeNull();
        expect(asked()).toBe(0);
    });

    it('has a limit of its own in the popup, which its window has no part in', async () => {
        await render(cat, { size: 'compact' });
        expect(area()!.classList).toContain('max-h-70');
        expect(area()!.className).not.toMatch(/\d+[sld]?v[hw]/);
        await unmount(component!);
        document.body.innerHTML = '';
        await render(cat, { size: 'large' });
        expect(area()!.classList).toContain('max-h-[50svh]');
        expect(area()!.classList).toContain('w-full');
    });

    it('is asked for only on the screen, and given up when it leaves', async () => {
        screen = new FakeScreen(() => false);
        vi.stubGlobal('URL', screen.URL);
        vi.stubGlobal('IntersectionObserver', screen.IntersectionObserver);
        const signals: AbortSignal[] = [];
        const { asked } = await render((fake) => {
            cat(fake);
            fake.intercept = async (request) => {
                if (!request.url.endsWith('/thumbnail')) return undefined;
                signals.push(request.signal);
                if (signals.length === 1) await new Promise(() => {});
                return undefined;
            };
        });
        expect(asked()).toBe(0);
        screen.show(() => true);
        await settle();
        expect(asked()).toBe(1);
        screen.show(() => false);
        await settle();
        expect(signals[0]!.aborted).toBe(true);
        expect(picture()).toBeNull();
        screen.show(() => true);
        await settle();
        expect(asked()).toBe(2);
        expect(picture()).not.toBeNull();
    });

    it('is not on the screen in a tab that nobody looks at', async () => {
        let fail = true;
        const { asked } = await render((fake) => {
            cat(fake);
            fake.intercept = (request) => (fail && request.url.endsWith('/thumbnail') ? new Response(null, { status: 500 }) : undefined);
        });
        expect(asked()).toBe(1);
        const look = async (away: boolean) => {
            hidden = away;
            document.dispatchEvent(new Event('visibilitychange'));
            await settle();
        };
        fail = false;
        await look(true);
        expect(asked()).toBe(1);
        // Back on the tab, the card is shown again, and so is asked for again.
        await look(false);
        expect(asked()).toBe(2);
        expect(picture()).not.toBeNull();
    });

    it('is not asked for again when a resync brings the same item, whatever came of it', async () => {
        const { fake, asked } = await render((fake) => {
            cat(fake);
            fake.intercept = (request) => (request.url.endsWith('/thumbnail') ? new Response(null, { status: 500 }) : undefined);
        });
        expect(asked()).toBe(1);
        fake.emit('dev', 'resync', {});
        await settle();
        expect(fake.requests.filter((request) => request === 'GET /api/items')).toHaveLength(2);
        expect(asked()).toBe(1);
    });

    it('goes with its card when the item is deleted', async () => {
        const { fake, asked } = await render(cat);
        expect(screen.urls.size).toBe(1);
        fake.remove('dev', fake.items('dev')[0]!.id);
        await settle();
        expect(cards()).toEqual([]);
        expect(screen.urls.size).toBe(0);
        expect(asked()).toBe(1);
    });

    it('goes with the screen, as after a sign-out', async () => {
        const { thumbnails } = await render(cat);
        expect(screen.urls.size).toBe(1);
        await unmount(component!);
        component = undefined;
        expect(thumbnails.state.size).toBe(0);
        expect(screen.urls.size).toBe(0);
    });
});
