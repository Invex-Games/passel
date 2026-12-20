// What the extension sends without typing: the active tab, a page, a link or a selection, turned into a send request
// that the API's rules accept (src/Passel.Api/Items/SendItemValidation.cs). No browser APIs here, so that its tests
// run in Node.

import type { SendItemRequest } from '@passel/core';

/** The API's limits, in UTF-16 code units (what `String.length` counts, as .NET's `string.Length` does). */
export const maxUrlLength = 2_048;
export const maxTitleLength = 256;
export const maxTextLength = 65_536;

/** A request ready to send, or the reason there is nothing that can be sent. */
export type SendTarget =
    | { readonly ok: true; readonly request: SendItemRequest }
    | { readonly ok: false; readonly reason: string };

/** The context menu's items. Chrome groups them under one "Passel" entry when more than one applies. */
export const menuItems = {
    page: 'passel-send-page',
    link: 'passel-send-link',
    selection: 'passel-send-selection',
} as const;

/** The keyboard command that sends the active tab, declared in the manifest. */
export const sendTabCommand = 'send-tab';

/**
 * The URL patterns the page and link items are offered on: http and https only, so `chrome://`, `file://`,
 * `mailto:` and `javascript:` never show them. `isSendableUrl` still checks, for what a pattern can't (the length).
 */
export const httpUrlPatterns = ['http://*/*', 'https://*/*'];

/** The part of a tab the extension reads. With `activeTab`, Chrome fills these in only for the tab it granted. */
export interface TabInfo {
    readonly url?: string;
    readonly title?: string;
}

/** The part of a context-menu click the extension reads (`chrome.contextMenus.OnClickData`). */
export interface MenuClick {
    readonly menuItemId: string | number;
    readonly pageUrl?: string;
    readonly linkUrl?: string;
    readonly selectionText?: string;
}

const whitespace = /[\s\u0085]/u;

// What .NET's char.IsWhiteSpace counts, which the API's string.IsNullOrWhiteSpace uses. JavaScript's trim() differs:
// it leaves U+0085 (next line) and removes U+FEFF.
// Every such character is one UTF-16 code unit, so the text is walked by code unit.
const apiWhitespaceChar = /^[\p{Zs}\p{Zl}\p{Zp}\t\n\v\f\r\u0085]$/u;
const onlyApiWhitespace = /^[\p{Zs}\p{Zl}\p{Zp}\t\n\v\f\r\u0085]*$/u;

const isApiWhitespace = (char: string | undefined) => char !== undefined && apiWhitespaceChar.test(char);

/**
 * Removes the whitespace around text, as the API counts whitespace. A loop rather than a regular expression, whose
 * `\s+$` backtracks quadratically over a long run of whitespace that isn't at the end.
 */
function trimApiWhitespace(text: string): string {
    let start = 0;
    let end = text.length;
    while (start < end && isApiWhitespace(text[start])) start++;
    while (end > start && isApiWhitespace(text[end - 1])) end--;
    return text.slice(start, end);
}

/** Whether the API would count text as empty or whitespace only. */
export function isApiBlank(text: string): boolean {
    return onlyApiWhitespace.test(text);
}

/**
 * Whether the API accepts the URL as a link: an absolute http or https URL with a host, at most 2,048 characters,
 * with no whitespace or null character. The API allows whitespace inside a URL; the stub API doesn't, and a URL
 * Chrome reports is already encoded, so refusing it costs nothing.
 */
export function isSendableUrl(url: string | undefined | null): url is string {
    if (!url || url.length > maxUrlLength || whitespace.test(url) || url.includes('\0')) return false;
    let parsed: URL;
    try {
        parsed = new URL(url);
    } catch {
        return false;
    }
    return (parsed.protocol === 'http:' || parsed.protocol === 'https:') && parsed.hostname.length > 0;
}

/** Cuts text to at most `max` code units without splitting a surrogate pair. */
function cut(text: string, max: number): string {
    if (text.length <= max) return text;
    const end = /[\uD800-\uDBFF]/.test(text[max - 1] ?? '') ? max - 1 : max;
    return text.slice(0, end);
}

/**
 * A link's title from a tab's title: trimmed, without null characters, cut to 256 characters, and `null` when
 * nothing is left or when it is only the URL again, with or without its scheme (Chrome's title for a page that has
 * none).
 */
export function linkTitle(title: string | undefined | null, url: string): string | null {
    const whole = trimApiWhitespace((title ?? '').replaceAll('\0', ''));
    // Compared before it is cut, so a long URL standing in for a missing title isn't sent cut short as the title.
    if (whole.length === 0 || whole === url || whole === url.replace(/^https?:\/\//, '')) return null;
    return trimApiWhitespace(cut(whole, maxTitleLength));
}

/** A link to send, or why the URL can't be sent. */
export function linkTarget(url: string | undefined | null, title?: string | null): SendTarget {
    // Without activeTab for the tab, Chrome leaves its URL out.
    if (!url) return { ok: false, reason: "Passel can't read this tab's address" };
    if (url.length > maxUrlLength) return { ok: false, reason: 'The address is longer than 2,048 characters' };
    if (!isSendableUrl(url)) return { ok: false, reason: 'Only web pages (http or https) can be sent' };
    return { ok: true, request: { kind: 'link', url, title: linkTitle(title, url) } };
}

/** A note from selected text, or why it can't be sent. Null characters, which the API refuses, are dropped. */
export function noteTarget(text: string | undefined | null): SendTarget {
    const cleaned = (text ?? '').replaceAll('\0', '');
    if (isApiBlank(cleaned)) return { ok: false, reason: 'Nothing is selected' };
    if (cleaned.length > maxTextLength) return { ok: false, reason: 'The selection is longer than 65,536 characters' };
    return { ok: true, request: { kind: 'note', text: cleaned } };
}

/** The active tab as a link. */
export function tabTarget(tab: TabInfo | undefined): SendTarget {
    return linkTarget(tab?.url, tab?.title);
}

/**
 * What a context-menu click sends: the page as a link (with the tab's title when the tab is that page), the link
 * that was right-clicked (Chrome gives no link text, so no title), or the selection as a note.
 */
export function menuTarget(click: MenuClick, tab: TabInfo | undefined): SendTarget {
    switch (click.menuItemId) {
        case menuItems.page: {
            const url = click.pageUrl ?? tab?.url;
            return linkTarget(url, tab?.url === url ? tab?.title : null);
        }
        case menuItems.link:
            return linkTarget(click.linkUrl);
        case menuItems.selection:
            return noteTarget(click.selectionText);
        default:
            return { ok: false, reason: 'Unknown menu item' };
    }
}
