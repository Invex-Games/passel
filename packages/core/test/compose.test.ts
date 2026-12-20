import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { linkUrl, maxUrlLength, toSendRequest } from '../src/compose.ts';
import { setup } from './helpers.ts';

// The cases both clients share, so the same text is the same kind on the web and on Android
interface LinkCase {
    readonly name: string;
    readonly text: string;
    readonly url: string;
}
interface NoteCase {
    readonly name: string;
    readonly text: string;
}
const shared = JSON.parse(
    readFileSync(new URL('../../../docs/api/fixtures/compose/link-or-note.json', import.meta.url), 'utf8'),
) as { links: LinkCase[]; notes: NoteCase[] };

const longUrl = (length: number) => {
    const prefix = 'https://example.com/';
    return prefix + 'a'.repeat(length - prefix.length);
};

/** Text that is sent as a link, and the URL it is sent with: the shared cases, and the longest URL, which JSON can't build. */
const links: Array<[string, string]> = [
    ...shared.links.map((c): [string, string] => [c.text, c.url]),
    [longUrl(maxUrlLength), longUrl(maxUrlLength)],
];

/** Text that is sent as a note: the shared cases, and a URL one longer than the longest. */
const notes: Array<[string, string]> = [
    ...shared.notes.map((c): [string, string] => [c.name, c.text]),
    ['too long', longUrl(maxUrlLength + 1)],
];

describe('toSendRequest', () => {
    it('reads the shared cases', () => {
        expect(shared.links.length).toBeGreaterThan(0);
        expect(shared.notes.length).toBeGreaterThan(0);
    });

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
