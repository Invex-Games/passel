import { describe, expect, it } from 'vitest';
import { linkUrl, maxUrlLength, toSendRequest } from '../src/compose.ts';
import { setup } from './helpers.ts';

const longUrl = (length: number) => {
    const prefix = 'https://example.com/';
    return prefix + 'a'.repeat(length - prefix.length);
};

/** Text that is sent as a link, and the URL it is sent with. */
const links: Array<[string, string]> = [
    ['https://example.com', 'https://example.com'],
    ['http://example.com/article?id=42#top', 'http://example.com/article?id=42#top'],
    ['HTTPS://Example.com/Path', 'HTTPS://Example.com/Path'],
    ['  https://example.com/a  \n', 'https://example.com/a'],
    ['https://user:pass@example.com:8443/x', 'https://user:pass@example.com:8443/x'],
    ['https://192.168.1.10/', 'https://192.168.1.10/'],
    ['https://[::1]:5080/', 'https://[::1]:5080/'],
    ['https://bücher.example/straße', 'https://bücher.example/straße'],
    ['https://user@example.com/', 'https://user@example.com/'],
    ['https://example.com./', 'https://example.com./'],
    ['https://example.com/%zz', 'https://example.com/%zz'],
    ['https://ex_ample.com/', 'https://ex_ample.com/'],
    ['https://-a.com/', 'https://-a.com/'],
    ['\u00a0https://example.com/\u3000', 'https://example.com/'],
    [longUrl(maxUrlLength), longUrl(maxUrlLength)],
];

/** Text that is sent as a note. */
const notes: Array<[string, string]> = [
    ['plain words', 'Pick up milk'],
    ['a URL with words', 'Read this https://example.com'],
    ['words after a URL', 'https://example.com is good'],
    ['two URLs', 'https://example.com https://example.org'],
    ['two URLs on two lines', 'https://example.com\nhttps://example.org'],
    ['a tab inside', 'https://exa\tmple.com'],
    ['a newline inside', 'https://example.com/a\nb'],
    ['ftp', 'ftp://example.com/file'],
    ['mailto', 'mailto:someone@example.com'],
    ['javascript', 'javascript:alert(1)'],
    ['no slashes after the scheme', 'http:example.com'],
    ['one slash after the scheme', 'http:/example.com'],
    ['backslashes after the scheme', 'http:\\\\example.com'],
    ['no scheme', 'example.com'],
    ['no host', 'https://'],
    ['a bad port', 'https://example.com:99999/'],
    ['a port and no host', 'https://:80/'],
    ['a bad escape in the host', 'https://exa%zzmple.com/'],
    ['an escape in the host', 'https://ex%41mple.com/'],
    ...[...'!"$&\'*+,;<=>^`{|}~'].map((c): [string, string] => [`${c} in the host`, `https://exa${c}mple.com/`]),
    ['parentheses in the host', 'https://exa(mple).com/'],
    ['a space in the host', 'https://exa mple.com'],
    ['an empty label', 'https://a..b/'],
    ['a leading dot', 'https://.a.com/'],
    ['two trailing dots', 'https://a.com../'],
    ['an escape in the host after a user', 'https://user@ex%41mple.com/'],
    ['www and no scheme', 'www.example.com/page'],
    ['a title line, then a URL', 'Article\nhttps://example.com'],
    ['too long', longUrl(maxUrlLength + 1)],
    ['a null character', 'https://example.com/\u0000'],
    ['a control character', 'https://example.com/\u0007'],
    ['a trailing next line (U+0085)', 'https://example.com/\u0085'],
    ['a no-break space inside', 'https://example.com/a\u00a0b'],
    ['blank', '   '],
    ['empty', ''],
];

describe('toSendRequest', () => {
    it.each(links)('sends %j as a link', (text, url) => {
        expect(linkUrl(text)).toBe(url);
        expect(toSendRequest(text)).toEqual({ kind: 'link', url });
    });

    it.each(notes)('sends %s as a note, exactly as typed', (_, text) => {
        expect(linkUrl(text)).toBeNull();
        expect(toSendRequest(text)).toEqual({ kind: 'note', text });
    });

    it('trims a long run of inner spaces quickly', () => {
        const text = `x${' '.repeat(200_000)}x`;
        const start = performance.now();
        expect(toSendRequest(text)).toEqual({ kind: 'note', text });
        expect(performance.now() - start).toBeLessThan(2_000);
    });

    it('sends nothing as a link that the API would refuse', async () => {
        const { fake, api } = setup();
        for (const [text] of links) await api.sendItem(toSendRequest(text));
        expect(fake.items('dev').map((item) => item.kind)).toEqual(links.map(() => 'link'));
    });
});
