// How a client turns what was typed into a send: a link when the text is a single URL, a note otherwise.

import type { SendItemRequest } from './types.ts';

/** The API's longest `url`, in UTF-16 code units. */
export const maxUrlLength = 2048;

// Whitespace and control characters anywhere: the URL parser would strip some of them silently, and U+0085 is
// whitespace to .NET though not to JavaScript.
const whitespaceOrControl = /[\s\u0000-\u001f\u007f-\u009f]/;
// The scheme and its two slashes, written out: the URL parser also accepts `http:example.com` and `http:\\example`.
const httpPrefix = /^https?:\/\//i;
// An ASCII character .NET's `Uri` refuses in a host name: it takes only letters, digits, `-`, `.` and `_`, and
// leaves any character above ASCII to IDN. That also refuses a percent sign.
const hostNameRefused = /[^A-Za-z0-9._\-\u0080-\uffff]/;

/**
 * Whether the host, as written, is one .NET's `Uri` accepts as well as the URL parser: it refuses any ASCII
 * character in a host but letters, digits, `-`, `.` and `_` (so `exa!mple.com` and a percent sign), and an
 * empty label (`a..b`, `.a.com`), where the parser takes many of those. One trailing dot is fine. A bracketed IPv6 address
 * is left to the parser.
 */
function hostAsWrittenIsSafe(url: string): boolean {
    const afterScheme = url.slice(url.indexOf('://') + 3);
    const authority = afterScheme.split(/[/?#\\]/, 1)[0]!;
    const hostAndPort = authority.slice(authority.lastIndexOf('@') + 1);
    if (hostAndPort.startsWith('[')) return true;
    const colon = hostAndPort.indexOf(':');
    const host = colon === -1 ? hostAndPort : hostAndPort.slice(0, colon);
    if (hostNameRefused.test(host)) return false;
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
