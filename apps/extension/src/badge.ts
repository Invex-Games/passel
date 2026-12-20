// The toolbar button's badge as the feedback for a send from the background: a mark on the tab the send came
// from, and the outcome in the button's tooltip. It needs no permission, unlike a notification.

import { colors } from '@passel/ui';
import { browser } from 'wxt/browser';
import type { SendFeedback } from './background-send.ts';

/** How long the outcome stays on the button. Chrome also clears a tab's badge when the tab navigates. */
const shownForMs = { sent: 4_000, failed: 10_000 };

const defaultTitle = 'Passel';

// The latest outcome per tab, so that an older send's timer doesn't clear a newer one's mark.
const latest = new Map<number | undefined, number>();
let counter = 0;

async function show(tabId: number | undefined, text: string, color: string, title: string): Promise<number> {
    const mark = ++counter;
    latest.set(tabId, mark);
    await Promise.all([
        browser.action.setBadgeBackgroundColor({ tabId, color }),
        browser.action.setBadgeTextColor({ tabId, color: '#ffffff' }),
        browser.action.setBadgeText({ tabId, text }),
        browser.action.setTitle({ tabId, title }),
    ]);
    return mark;
}

function clearLater(tabId: number | undefined, mark: number, ms: number): void {
    setTimeout(() => {
        if (latest.get(tabId) !== mark) return;
        latest.delete(tabId);
        // The tab may have closed meanwhile; there is nothing left to clear then.
        Promise.all([
            browser.action.setBadgeText({ tabId, text: '' }),
            browser.action.setTitle({ tabId, title: defaultTitle }),
        ]).catch(() => {});
    }, ms);
}

export const badgeFeedback: SendFeedback = {
    async sending(tabId) {
        await show(tabId, '…', colors.light.primary, 'Passel: sending…');
    },
    async sent(tabId) {
        const mark = await show(tabId, '✓', colors.light.primary, 'Passel: sent');
        clearLater(tabId, mark, shownForMs.sent);
    },
    async failed(tabId, message) {
        const mark = await show(tabId, '!', colors.light.error, `Passel: ${message}`);
        clearLater(tabId, mark, shownForMs.failed);
    },
};
