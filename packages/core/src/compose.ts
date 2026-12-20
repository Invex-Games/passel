// How a client turns what was typed into a send: a link when the text is a single URL, a note otherwise.

import type { SendItemRequest } from './types.ts';

/** The API's longest `url`, in UTF-16 code units. */
export const maxUrlLength = 2048;

// Whitespace and control characters anywhere: the URL parser would strip some of them silently, and U+0085 is
// whitespace to .NET though not to JavaScript.
const whitespaceOrControl = /[\s\u0000-\u001f\u007f-\u009f]/;
// The scheme and its two slashes, written out: the URL parser also accepts `http:example.com` and `http:\\example`.
const httpPrefix = /^https?:\/\//i;

/**
 * Whether the host, as written, is one .NET's `Uri` accepts as well as the URL parser: it refuses a percent sign in
 * a host and an empty label (`a..b`, `.a.com`), which the parser takes. One trailing dot is fine. A bracketed
 * IPv6 address is left to the parser.
 */
function hostAsWrittenIsSafe(url: string): boolean {
    const afterScheme = url.slice(url.indexOf('://') + 3);
    const authority = afterScheme.split(/[/?#\\]/, 1)[0]!;
    const hostAndPort = authority.slice(authority.lastIndexOf('@') + 1);
    if (hostAndPort.startsWith('[')) return true;
    const colon = hostAndPort.indexOf(':');
    const host = colon === -1 ? hostAndPort : hostAndPort.slice(0, colon);
    if (host.includes('%')) return false;
    const labels = (host.endsWith('.') ? host.slice(0, -1) : host).split('.');
    return labels.every((label) => label.length > 0);
}

/**
 * The URL to send as a link, when the text, trimmed, is a single absolute http or https URL that the API's link
 * rules accept; otherwise `null`. The check is stricter than the API's, so that anything doubtful becomes a note
 * rather than a refused send.
 */
export function linkUrl(text: string): string | null {
    const url = text.trim();
    if (url.length === 0 || url.length > maxUrlLength) return null;
    if (whitespaceOrControl.test(url) || !httpPrefix.test(url) || !hostAsWrittenIsSafe(url)) return null;

    let parsed: URL;
    try {
        parsed = new URL(url);
    } catch {
        return null;
    }
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return null;
    return parsed.hostname.length > 0 ? url : null;
}

/**
 * What to send for the composed text: a link with no title when the text is a single URL ({@link linkUrl}), and
 * otherwise a note with the text exactly as typed.
 */
export function toSendRequest(text: string): SendItemRequest {
    const url = linkUrl(text);
    return url === null ? { kind: 'note', text } : { kind: 'link', url };
}
