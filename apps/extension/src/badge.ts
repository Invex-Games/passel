// The toolbar button's badge as the feedback for a send from the background: a mark on the tab the send came
// from, and the outcome in the button's tooltip. It needs no permission, unlike a notification. The browser's
// action API is passed in, so that its tests run in Node.

import { waitSeconds } from '@passel/core';
import { colors } from '@passel/ui';
import type { SendFeedback } from './background-send.ts';

/** The part of `chrome.action` the badge uses. */
export interface BadgeAction {
    setBadgeBackgroundColor(details: { tabId?: number; color: string }): Promise<void>;
    setBadgeTextColor(details: { tabId?: number; color: string }): Promise<void>;
    setBadgeText(details: { tabId?: number; text: string }): Promise<void>;
    setTitle(details: { tabId?: number; title: string }): Promise<void>;
}

export interface BadgeFeedbackOptions {
    readonly action: BadgeAction;
    readonly setTimeout?: (callback: () => void, ms: number) => unknown;
}

/**
 * How long the outcome stays on the button. Chrome also clears a tab's badge when the tab navigates. A rate limit's
 * stays for its wait, or for `failed` if that is longer, but at most `limitedMax`: Chrome may stop the service worker
 * after about 30 s idle, and its timer with it, which would leave the badge showing a wait that has ended.
 */
export const shownForMs = { sent: 4_000, failed: 10_000, limitedMax: 25_000 };

export const defaultTitle = 'Passel';

const looks = {
    sending: { text: '…', color: colors.light.primary, textColor: colors.light.onPrimary },
    sent: { text: '✓', color: colors.light.primary, textColor: colors.light.onPrimary },
    failed: { text: '!', color: colors.light.error, textColor: colors.light.onError },
    limited: { text: '', color: colors.light.error, textColor: colors.light.onError },
};

/** The badge for a rate limit: the seconds to wait, such as `42s`, which fits the badge's four characters. */
export function limitedText(retryAfterMs: number): string {
    return `${Math.min(waitSeconds(retryAfterMs), 999)}s`;
}

/**
 * Badge feedback where only the newest send on a tab shows: an older send's outcome, and its timer, are ignored
 * once a newer send on the same tab has begun.
 */
export function createBadgeFeedback({ action, setTimeout = globalThis.setTimeout }: BadgeFeedbackOptions): SendFeedback {
    const latest = new Map<number | undefined, number>();
    let counter = 0;
    const isLatest = (tabId: number | undefined, token: number) => latest.get(tabId) === token;

    async function show(tabId: number | undefined, look: (typeof looks)[keyof typeof looks], title: string) {
        await Promise.all([
            action.setBadgeBackgroundColor({ tabId, color: look.color }),
            action.setBadgeTextColor({ tabId, color: look.textColor }),
            action.setBadgeText({ tabId, text: look.text }),
            action.setTitle({ tabId, title }),
        ]);
    }

    function clearLater(tabId: number | undefined, token: number, ms: number): void {
        setTimeout(() => {
            if (!isLatest(tabId, token)) return;
            latest.delete(tabId);
            // The tab may have closed meanwhile; there is nothing left to clear then.
            Promise.all([
                action.setBadgeText({ tabId, text: '' }),
                action.setTitle({ tabId, title: defaultTitle }),
            ]).catch(() => {});
        }, ms);
    }

    return {
        begin(tabId) {
            const token = ++counter;
            latest.set(tabId, token);
            return token;
        },
        async sending(tabId, token) {
            if (isLatest(tabId, token)) await show(tabId, looks.sending, 'Passel: sending…');
        },
        async sent(tabId, token) {
            if (!isLatest(tabId, token)) return;
            clearLater(tabId, token, shownForMs.sent);
            await show(tabId, looks.sent, 'Passel: sent');
        },
        async failed(tabId, token, message) {
            if (!isLatest(tabId, token)) return;
            clearLater(tabId, token, shownForMs.failed);
            await show(tabId, looks.failed, `Passel: ${message}`);
        },
        async limited(tabId, token, retryAfterMs, message) {
            if (!isLatest(tabId, token)) return;
            clearLater(tabId, token, Math.min(Math.max(shownForMs.failed, retryAfterMs), shownForMs.limitedMax));
            await show(tabId, { ...looks.limited, text: limitedText(retryAfterMs) }, `Passel: ${message}`);
        },
    };
}
