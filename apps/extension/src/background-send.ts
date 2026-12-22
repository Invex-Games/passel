// Sends from the background service worker (the context menu and the keyboard command), and shows how it went on
// the toolbar button. The browser calls are passed in, so that its tests run in Node.

import { ApiError, sendLimitMessage, tooManyItemsProblemType, type ApiClient } from '@passel/core';
import type { SendTarget } from './send-targets.ts';

/**
 * How a send from the background shows on the toolbar button of the tab it came from. Each send begins with a token
 * that its updates carry, so that a newer send on the same tab can supersede an older one still in flight.
 */
export interface SendFeedback {
    begin(tabId: number | undefined): number;
    sending(tabId: number | undefined, token: number): Promise<void>;
    sent(tabId: number | undefined, token: number): Promise<void>;
    failed(tabId: number | undefined, token: number, message: string): Promise<void>;
    /** The send was refused for coming too often: nothing was stored, and sending may work after `retryAfterMs`. */
    limited(tabId: number | undefined, token: number, retryAfterMs: number, message: string): Promise<void>;
}

export interface BackgroundSendOptions {
    readonly api: ApiClient;
    readonly feedback: SendFeedback;
    /** Reports a failure that points at a fault in the extension, as its own unhandled errors are reported. */
    readonly report: (error: unknown) => void;
}

/** What a failed send says, matching the popup's wording. */
export function failureMessage(error: unknown): string {
    if (!(error instanceof ApiError)) return "Couldn't send.";
    if (error.retryAfterMs !== null) return sendLimitMessage(error.retryAfterMs);
    if (error.outcomeUnknown) return "Couldn't send. It may have arrived anyway, so check the feed before sending again.";
    if (error.isUnauthorized) return 'You’re signed out of Passel. Open it from the toolbar to sign in.';
    return `Couldn't send: ${error.message}`;
}

/**
 * Whether a failure is worth reporting: anything that isn't an `ApiError`, and a refusal other than a sign-in, a
 * rate limit or the limit on how many items a user may keep, since the extension checks what it sends first. No
 * response or a server fault is the network's or the API's to report, not the extension's.
 */
export function isReportable(error: unknown): boolean {
    if (!(error instanceof ApiError)) return true;
    if (error.problem?.type === tooManyItemsProblemType) return false;
    return error.status >= 400 && error.status < 500 && error.status !== 401 && error.status !== 429;
}

/** Sends once and shows the outcome. Answers whether it was sent. It never throws. */
export async function sendFromBackground(
    target: SendTarget,
    tabId: number | undefined,
    { api, feedback, report }: BackgroundSendOptions,
): Promise<boolean> {
    // The feedback can fail on its own, such as for a tab that closed meanwhile; that doesn't change the outcome.
    const show = async (update: () => Promise<void>) => {
        try {
            await update();
        } catch (error) {
            report(error);
        }
    };

    const token = feedback.begin(tabId);
    if (!target.ok) {
        await show(() => feedback.failed(tabId, token, `Couldn't send: ${target.reason}.`));
        return false;
    }
    await show(() => feedback.sending(tabId, token));
    try {
        await api.sendItem(target.request);
    } catch (error) {
        if (isReportable(error)) report(error);
        // Never retried on its own: the badge says how long to wait, and the user sends again.
        if (error instanceof ApiError && error.retryAfterMs !== null) {
            const wait = error.retryAfterMs;
            await show(() => feedback.limited(tabId, token, wait, failureMessage(error)));
        } else {
            await show(() => feedback.failed(tabId, token, failureMessage(error)));
        }
        return false;
    }
    await show(() => feedback.sent(tabId, token));
    return true;
}
