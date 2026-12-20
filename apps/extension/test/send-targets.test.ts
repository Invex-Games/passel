import { ApiClient } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { describe, expect, it } from 'vitest';
import {
    isSendableUrl,
    linkTitle,
    maxTextLength,
    maxTitleLength,
    maxUrlLength,
    menuItems,
    menuTarget,
    noteTarget,
    tabTarget,
    type SendTarget,
} from '../src/send-targets.ts';

const page = 'https://example.com/article?id=1#top';

function request(target: SendTarget) {
    if (!target.ok) throw new Error(`Expected a request, got: ${target.reason}`);
    return target.request;
}

describe('isSendableUrl', () => {
    it.each([
        'https://example.com',
        'http://localhost:5173/path',
        'https://例え.jp/',
        `https://example.com/${'a'.repeat(maxUrlLength - 'https://example.com/'.length)}`,
    ])('accepts %s', (url) => {
        expect(isSendableUrl(url)).toBe(true);
    });

    it.each([
        undefined,
        '',
        'chrome://extensions/',
        'chrome-extension://abc/popup.html',
        'about:blank',
        'file:///C:/notes.txt',
        'mailto:someone@example.com',
        'javascript:alert(1)',
        'data:text/html,hi',
        'https://example.com/a b',
        ' https://example.com',
        'https://example.com/\0',
        'not a url',
        `https://example.com/${'a'.repeat(maxUrlLength)}`,
    ])('refuses %s', (url) => {
        expect(isSendableUrl(url)).toBe(false);
    });
});

describe('linkTitle', () => {
    it('trims the title', () => {
        expect(linkTitle('  An article  ', page)).toBe('An article');
    });

    it('is null when blank, missing, or only the URL', () => {
        expect(linkTitle('   ', page)).toBeNull();
        expect(linkTitle(undefined, page)).toBeNull();
        expect(linkTitle(page, page)).toBeNull();
        const long = `https://example.com/${'a'.repeat(300)}`;
        expect(linkTitle(long, long)).toBeNull();
        expect(linkTitle('example.com/article?id=1#top', page)).toBeNull();
    });

    it('drops null characters', () => {
        expect(linkTitle('A\0B', page)).toBe('AB');
    });

    it('trims and drops whitespace as the API counts it, including U+0085', () => {
        expect(linkTitle('\u0085 \u00a0', page)).toBeNull();
        expect(linkTitle('\u0085Title\u2028', page)).toBe('Title');
    });

    it('trims a long run of inner whitespace quickly', () => {
        const title = `a${' '.repeat(200_000)}b`;
        const started = performance.now();
        expect(linkTitle(title, page)).toBe('a');
        expect(performance.now() - started).toBeLessThan(1_000);
    });

    it('cuts a long title without splitting a surrogate pair', () => {
        expect(linkTitle('x'.repeat(maxTitleLength + 10), page)).toHaveLength(maxTitleLength);
        const title = `${'x'.repeat(maxTitleLength - 1)}😀`;
        const cut = linkTitle(title, page);
        expect(cut).toBe('x'.repeat(maxTitleLength - 1));
    });
});

describe('tabTarget', () => {
    it('sends the tab as a link with its title', () => {
        expect(request(tabTarget({ url: page, title: 'An article' }))).toEqual({ kind: 'link', url: page, title: 'An article' });
    });

    it('says why it refuses a tab it may not read, a browser page, or a long address', () => {
        const reason = (target: SendTarget) => (target.ok ? null : target.reason);
        expect(reason(tabTarget(undefined))).toBe("Passel can't read this tab's address");
        expect(reason(tabTarget({}))).toBe("Passel can't read this tab's address");
        expect(reason(tabTarget({ url: 'chrome://newtab/', title: 'New Tab' }))).toBe('Only web pages (http or https) can be sent');
        expect(reason(tabTarget({ url: `https://example.com/${'a'.repeat(maxUrlLength)}` }))).toBe('The address is longer than 2,048 characters');
    });
});

describe('menuTarget', () => {
    const tab = { url: page, title: 'An article' };

    it('sends the page as a link with the tab title', () => {
        expect(request(menuTarget({ menuItemId: menuItems.page, pageUrl: page }, tab))).toEqual({
            kind: 'link',
            url: page,
            title: 'An article',
        });
    });

    it('leaves the title out when the tab is another page', () => {
        const other = 'https://example.org/';
        expect(request(menuTarget({ menuItemId: menuItems.page, pageUrl: other }, tab))).toEqual({ kind: 'link', url: other, title: null });
    });

    it('sends a link that was right-clicked, with no title', () => {
        const link = 'https://example.org/linked';
        expect(request(menuTarget({ menuItemId: menuItems.link, pageUrl: page, linkUrl: link }, tab))).toEqual({
            kind: 'link',
            url: link,
            title: null,
        });
    });

    it('refuses a link that is not a web page', () => {
        expect(menuTarget({ menuItemId: menuItems.link, pageUrl: page, linkUrl: 'mailto:a@example.com' }, tab).ok).toBe(false);
    });

    it('sends a selection as a note, exactly as selected', () => {
        expect(request(menuTarget({ menuItemId: menuItems.selection, pageUrl: page, selectionText: ' Some words ' }, tab))).toEqual({
            kind: 'note',
            text: ' Some words ',
        });
    });

    it('refuses an unknown item', () => {
        expect(menuTarget({ menuItemId: 'other', pageUrl: page }, tab).ok).toBe(false);
    });
});

describe('noteTarget', () => {
    it('refuses an empty or whitespace selection', () => {
        expect(noteTarget(undefined).ok).toBe(false);
        expect(noteTarget(' \n\t').ok).toBe(false);
        expect(noteTarget('\u0085\u3000\u2029').ok).toBe(false);
    });

    it('drops null characters', () => {
        expect(request(noteTarget('a\0b'))).toEqual({ kind: 'note', text: 'ab' });
    });

    it('refuses a selection over the limit', () => {
        expect(noteTarget('x'.repeat(maxTextLength)).ok).toBe(true);
        expect(noteTarget('x'.repeat(maxTextLength + 1)).ok).toBe(false);
    });
});

describe('what the stub API accepts', () => {
    const api = (fake: FakePassel) => new ApiClient({ baseUrl: 'http://localhost:5080', fetch: fake.fetch });

    it.each([
        ['a tab', tabTarget({ url: page, title: `  ${'t'.repeat(maxTitleLength + 5)}  ` })],
        ['a long URL', tabTarget({ url: `https://example.com/${'a'.repeat(maxUrlLength - 20)}`, title: '' })],
        ['a link', menuTarget({ menuItemId: menuItems.link, linkUrl: 'http://example.org/x?y=1' }, undefined)],
        ['a selection', noteTarget('x'.repeat(maxTextLength))],
        ['a link whose title is only U+0085', tabTarget({ url: page, title: '\u0085' })],
    ])('accepts %s', async (_, target) => {
        const fake = new FakePassel();
        await expect(api(fake).sendItem(request(target))).resolves.toBeDefined();
    });
});
