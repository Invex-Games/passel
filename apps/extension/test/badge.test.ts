import { describe, expect, it } from 'vitest';
import { createBadgeFeedback, defaultTitle, limitedText, shownForMs, type BadgeAction } from '../src/badge.ts';

function setup() {
    const badges = new Map<number | undefined, { text: string; title: string }>();
    const get = (tabId: number | undefined) => badges.get(tabId) ?? { text: '', title: defaultTitle };
    const action: BadgeAction = {
        setBadgeBackgroundColor: async () => {},
        setBadgeTextColor: async () => {},
        setBadgeText: async ({ tabId, text }) => void badges.set(tabId, { ...get(tabId), text }),
        setTitle: async ({ tabId, title }) => void badges.set(tabId, { ...get(tabId), title }),
    };
    const timers: { callback: () => void; ms: number }[] = [];
    const feedback = createBadgeFeedback({ action, setTimeout: (callback, ms) => timers.push({ callback, ms }) });
    const runTimers = () => timers.splice(0).forEach((timer) => timer.callback());
    return { feedback, badge: get, timers, runTimers };
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('createBadgeFeedback', () => {
    it('shows a send, then its outcome, then clears it', async () => {
        const { feedback, badge, timers, runTimers } = setup();
        const token = feedback.begin(7);
        await feedback.sending(7, token);
        expect(badge(7).text).toBe('…');
        await feedback.sent(7, token);
        expect(badge(7)).toEqual({ text: '✓', title: 'Passel: sent' });
        expect(timers.map((timer) => timer.ms)).toEqual([shownForMs.sent]);
        runTimers();
        await settle();
        expect(badge(7)).toEqual({ text: '', title: defaultTitle });
    });

    it('shows the seconds to wait after a rate limit, for the wait or until the worker may stop', async () => {
        const { feedback, badge, timers, runTimers } = setup();
        const token = feedback.begin(7);
        await feedback.limited(7, token, 20_000, 'Slow down, try again in 20 s.');
        expect(badge(7)).toEqual({ text: '20s', title: 'Passel: Slow down, try again in 20 s.' });
        expect(timers.map((timer) => timer.ms)).toEqual([20_000]);
        await feedback.limited(7, feedback.begin(7), 60_000, 'Slow down, try again in 60 s.');
        expect(timers.at(-1)!.ms).toBe(shownForMs.limitedMax);
        runTimers();
        await settle();
        expect(badge(7)).toEqual({ text: '', title: defaultTitle });
    });

    it('keeps a short wait on the button as long as any failure', async () => {
        const { feedback, timers } = setup();
        await feedback.limited(7, feedback.begin(7), 2_000, 'Slow down, try again in 2 s.');
        expect(timers.map((timer) => timer.ms)).toEqual([shownForMs.failed]);
        expect(limitedText(2_000)).toBe('2s');
        expect(limitedText(5_000_000)).toBe('999s');
    });

    it('ignores an older send that finishes while a newer one on the tab is still sending', async () => {
        const { feedback, badge, runTimers } = setup();
        const older = feedback.begin(7);
        await feedback.sending(7, older);
        const newer = feedback.begin(7);
        await feedback.sending(7, newer);

        await feedback.sent(7, older);
        runTimers();
        await settle();
        expect(badge(7).text).toBe('…');

        await feedback.failed(7, newer, "Couldn't send.");
        expect(badge(7)).toEqual({ text: '!', title: "Passel: Couldn't send." });
    });

    it('does not let an older timer clear a newer outcome', async () => {
        const { feedback, badge, timers } = setup();
        const older = feedback.begin(7);
        await feedback.sent(7, older);
        const newer = feedback.begin(7);
        await feedback.failed(7, newer, 'Nope');
        timers[0]!.callback();
        await settle();
        expect(badge(7).text).toBe('!');
        timers[1]!.callback();
        await settle();
        expect(badge(7).text).toBe('');
    });

    it('keeps tabs apart', async () => {
        const { feedback, badge } = setup();
        const first = feedback.begin(1);
        const second = feedback.begin(2);
        await feedback.sent(1, first);
        await feedback.sending(2, second);
        expect(badge(1).text).toBe('✓');
        expect(badge(2).text).toBe('…');
    });
});
