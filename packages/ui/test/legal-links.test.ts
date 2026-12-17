// @vitest-environment jsdom
import { mount, unmount } from 'svelte';
import { afterEach, describe, expect, it } from 'vitest';
import LegalLinks from '../src/components/LegalLinks.svelte';

let component: ReturnType<typeof mount> | undefined;

function links(props: { origin?: string; newTab?: boolean }) {
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(LegalLinks, { target, props });
    return [...target.querySelectorAll('a')];
}

afterEach(() => {
    if (component) unmount(component);
    document.body.innerHTML = '';
});

describe('LegalLinks', () => {
    it('links to the pages on the current origin by default', () => {
        const anchors = links({});
        expect(anchors.map((a) => [a.textContent?.trim(), a.getAttribute('href')])).toEqual([
            ['Privacy policy', '/privacy'],
            ['Terms of use', '/terms'],
        ]);
        expect(anchors.every((a) => !a.hasAttribute('target'))).toBe(true);
    });

    it('links to another origin in a new tab, without an opener', () => {
        const anchors = links({ origin: 'https://passel.link', newTab: true });
        expect(anchors.map((a) => a.getAttribute('href'))).toEqual([
            'https://passel.link/privacy',
            'https://passel.link/terms',
        ]);
        for (const a of anchors) {
            expect(a.target).toBe('_blank');
            expect(a.rel).toBe('noopener noreferrer');
        }
    });
});
