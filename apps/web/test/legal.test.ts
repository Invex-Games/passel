// @vitest-environment jsdom
import { mount, unmount } from 'svelte';
import { afterEach, describe, expect, it } from 'vitest';
import PrivacyPolicy from '../src/lib/legal/PrivacyPolicy.svelte';
import TermsOfUse from '../src/lib/legal/TermsOfUse.svelte';
import { contact, privacyUpdated, termsUpdated } from '../src/lib/legal/legal.ts';
import * as legalLayout from '../src/routes/(legal)/+layout.ts';

let component: ReturnType<typeof mount> | undefined;

function render(page: typeof PrivacyPolicy) {
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(page, { target });
    return {
        heading: target.querySelector('h1')?.textContent,
        subtitle: target.querySelector('header p')?.textContent,
        sections: [...target.querySelectorAll('h2')].map((h) => h.textContent),
        mailto: [...target.querySelectorAll<HTMLAnchorElement>('a[href^="mailto:"]')].map((a) => a.href),
        footerLinks: [...target.querySelectorAll<HTMLAnchorElement>('footer a')].map((a) => a.getAttribute('href')),
    };
}

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

describe('the privacy and terms routes', () => {
    it('are prerendered with their text, not as an empty shell', () => {
        expect(legalLayout.prerender).toBe(true);
        expect(legalLayout.ssr).toBe(true);
    });
});

describe('the privacy policy', () => {
    it('has its title and date', () => {
        const page = render(PrivacyPolicy);
        expect(page.heading).toBe('Privacy policy');
        expect(page.subtitle).toBe(`Passel · Last updated ${privacyUpdated}`);
    });

    it('covers what is kept, by whom, for how long, and how to delete it', () => {
        expect(render(PrivacyPolicy).sections).toEqual([
            'In short',
            'Who we are',
            'What we keep',
            'What we don’t do',
            'Where it is kept',
            'Who else handles it',
            'How long we keep it',
            'Your choices',
            'Changes',
        ]);
    });

    it('gives the privacy address', () => {
        expect(render(PrivacyPolicy).mailto).toContain(`mailto:${contact.privacy}`);
    });

    it('names every processor', () => {
        render(PrivacyPolicy);
        const text = document.body.textContent ?? '';
        for (const name of ['Google', 'Firebase Cloud Messaging', 'Microsoft Azure', 'Forward Email', 'UptimeRobot', 'Healthchecks.io'])
            expect(text).toContain(name);
    });

    it('says a push message carries none of what was sent', () => {
        render(PrivacyPolicy);
        expect(document.body.textContent ?? '').toContain('A push message carries none of what you sent');
    });

    it('links to the terms and back to the app', () => {
        expect(render(PrivacyPolicy).footerLinks).toEqual(['/', '/privacy', '/terms']);
    });
});

describe('the terms of use', () => {
    it('has its title and date', () => {
        const page = render(TermsOfUse);
        expect(page.heading).toBe('Terms of use');
        expect(page.subtitle).toBe(`Passel · Last updated ${termsUpdated}`);
    });

    it('gives both addresses', () => {
        const { mailto } = render(TermsOfUse);
        expect(mailto).toContain(`mailto:${contact.abuse}`);
        expect(mailto).toContain(`mailto:${contact.privacy}`);
    });

    it('names the governing law', () => {
        render(TermsOfUse);
        expect(document.body.textContent).toContain('the law of Queensland, Australia');
    });
});
