// @vitest-environment jsdom
import { ApiClient, FeedStore } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { createRawSnippet, flushSync, mount, unmount } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import FeedScreen from '../src/components/FeedScreen.svelte';
import SignInScreen from '../src/components/SignInScreen.svelte';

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

const googleButton = createRawSnippet(() => ({ render: () => '<button type="button">Sign in with Google</button>' }));

function render(props: Record<string, unknown>) {
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(SignInScreen, { target, props: { button: googleButton, ...props } });
    flushSync();
    return target;
}

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

describe('SignInScreen', () => {
    it('shows what Passel is, the client’s Google button, and no error', () => {
        const target = render({});
        expect(target.querySelector('h1')?.textContent?.trim()).toBe('Passel');
        expect(target.textContent).toContain('Sign in with Google');
        expect(target.querySelector('[role="alert"]')).toBeNull();
    });

    it('says why the last sign-in failed', () => {
        const target = render({ error: 'Can’t reach Passel. Try again in a moment.' });
        expect(target.querySelector('[role="alert"]')?.textContent).toContain('Can’t reach Passel');
    });

    it('shows the "Passel is full" page instead of the button, with a way back', () => {
        const onback = vi.fn();
        const target = render({ full: true, onback });
        expect(target.querySelector('h1')?.textContent?.trim()).toBe('Passel is full');
        expect(target.textContent).toContain('nothing about you was kept');
        expect(target.textContent).not.toContain('Sign in with Google');

        const back = [...target.querySelectorAll('button')].find((b) => b.textContent?.includes('Use another account'))!;
        back.click();
        expect(onback).toHaveBeenCalledOnce();
    });
});

describe('FeedScreen’s sign-out', () => {
    function renderFeed(props: Record<string, unknown>) {
        const fake = new FakePassel();
        const api = new ApiClient({ baseUrl: 'http://passel.test', fetch: fake.fetch, retryDelays: [0], random: () => 0 });
        const store = new FeedStore({ api, random: () => 0 });
        const target = document.body.appendChild(document.createElement('div'));
        component = mount(FeedScreen, { target, props: { store, user: 'Sam Example', ...props } });
        flushSync();
        return target;
    }

    const signOutButton = (target: HTMLElement) =>
        [...target.querySelectorAll('button')].find((b) => b.textContent?.trim() === 'Sign out');

    it('shows who is signed in and a sign-out button that signs out', () => {
        const onsignout = vi.fn();
        const target = renderFeed({ onsignout });
        expect(target.textContent).toContain('Signed in as Sam Example');
        signOutButton(target)!.click();
        expect(onsignout).toHaveBeenCalledOnce();
    });

    it('has no sign-out button under the development scheme', () => {
        expect(signOutButton(renderFeed({}))).toBeUndefined();
    });
});
