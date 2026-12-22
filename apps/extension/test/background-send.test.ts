import { ApiClient, ApiError } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { describe, expect, it } from 'vitest';
import { failureMessage, isReportable, sendFromBackground, type SendFeedback } from '../src/background-send.ts';
import { linkTarget, noteTarget } from '../src/send-targets.ts';

function setup(options: { fetch?: typeof globalThis.fetch; feedbackFails?: boolean; sendsPerMinute?: number; maxItems?: number } = {}) {
    const fake = new FakePassel({ sendsPerMinute: options.sendsPerMinute, maxItems: options.maxItems });
    const api = new ApiClient({ baseUrl: 'http://localhost:5080', fetch: options.fetch ?? fake.fetch, retryDelays: [] });
    const shown: string[] = [];
    const reported: unknown[] = [];
    const record = (entry: string) => async () => {
        shown.push(entry);
        if (options.feedbackFails) throw new Error('No tab with id 7');
    };
    const feedback: SendFeedback = {
        begin: () => 1,
        sending: (tabId) => record(`sending ${tabId}`)(),
        sent: (tabId) => record(`sent ${tabId}`)(),
        failed: (tabId, _, message) => record(`failed ${tabId}: ${message}`)(),
        limited: (tabId, _, ms, message) => record(`limited ${tabId} ${ms}: ${message}`)(),
    };
    return { fake, shown, reported, options: { api, feedback, report: (error: unknown) => reported.push(error) } };
}

describe('sendFromBackground', () => {
    it('sends a link and marks the tab', async () => {
        const { fake, shown, reported, options } = setup();
        await expect(sendFromBackground(linkTarget('https://example.com/', 'Example'), 7, options)).resolves.toBe(true);
        expect(fake.items('dev')[0]).toMatchObject({ kind: 'link', url: 'https://example.com/', title: 'Example' });
        expect(shown).toEqual(['sending 7', 'sent 7']);
        expect(reported).toEqual([]);
    });

    it('sends a selection as a note', async () => {
        const { fake, options } = setup();
        await sendFromBackground(noteTarget('Some words'), 7, options);
        expect(fake.items('dev')[0]).toMatchObject({ kind: 'note', text: 'Some words' });
    });

    it('says why without calling the API when there is nothing to send', async () => {
        const { fake, shown, reported, options } = setup();
        await expect(sendFromBackground(linkTarget('chrome://newtab/'), 7, options)).resolves.toBe(false);
        expect(fake.requests).toEqual([]);
        expect(shown).toEqual(["failed 7: Couldn't send: Only web pages (http or https) can be sent."]);
        expect(reported).toEqual([]);
    });

    it('shows a failure with no response, without reporting it', async () => {
        const { shown, reported, options } = setup({ fetch: () => Promise.reject(new TypeError('Failed to fetch')) });
        await expect(sendFromBackground(noteTarget('hi'), 7, options)).resolves.toBe(false);
        expect(shown.at(-1)).toBe("failed 7: Couldn't send. It may have arrived anyway, so check the feed before sending again.");
        expect(reported).toEqual([]);
    });

    it('reports a refusal, since the extension checked what it sent', async () => {
        const refuse = () => Promise.resolve(new Response(JSON.stringify({ title: 'Bad', status: 400 }), { status: 400 }));
        const { shown, reported, options } = setup({ fetch: refuse });
        await sendFromBackground(noteTarget('hi'), 7, options);
        expect(shown.at(-1)).toBe("failed 7: Couldn't send: Bad");
        expect(reported).toHaveLength(1);
    });

    // The context menu and the keyboard shortcut both send through here.
    it('shows the wait when the send limit refuses a send, without retrying or reporting it', async () => {
        const { fake, shown, reported, options } = setup({ sendsPerMinute: 1 });
        await expect(sendFromBackground(noteTarget('first'), 7, options)).resolves.toBe(true);
        await expect(sendFromBackground(noteTarget('second'), 7, options)).resolves.toBe(false);
        expect(shown.at(-1)).toBe('limited 7 60000: Slow down, try again in 60 s.');
        expect(fake.requests.filter((r) => r === 'POST /api/items')).toHaveLength(2);
        expect(fake.items('dev').map((item) => item.kind === 'note' && item.text)).toEqual(['first']);
        expect(reported).toEqual([]);
    });

    it('says why at the item limit, without reporting it, and sends again once something is deleted', async () => {
        const { fake, shown, reported, options } = setup({ maxItems: 2 });
        const { id } = fake.store('dev', { kind: 'note', text: 'old' });
        await expect(sendFromBackground(noteTarget('last'), 7, options)).resolves.toBe(true);
        await expect(sendFromBackground(linkTarget('https://example.com/'), 7, options)).resolves.toBe(false);
        expect(shown.at(-1)).toBe(
            "failed 7: Couldn't send: You can keep at most 2 items in Passel. Delete something to make room for this one.",
        );
        expect(reported).toEqual([]);

        fake.remove('dev', id);
        await expect(sendFromBackground(linkTarget('https://example.com/'), 7, options)).resolves.toBe(true);
    });

    it('still answers the outcome when the feedback fails, and reports that', async () => {
        const { fake, reported, options } = setup({ feedbackFails: true });
        await expect(sendFromBackground(noteTarget('hi'), 7, options)).resolves.toBe(true);
        expect(fake.items('dev')).toHaveLength(1);
        expect(reported).toHaveLength(2);
    });
});

describe('failureMessage', () => {
    it('says the same as the popup for anything else', () => {
        expect(failureMessage(new Error('boom'))).toBe("Couldn't send.");
        expect(isReportable(new Error('boom'))).toBe(true);
    });

    it('says how long to wait after a 429, and does not report it', () => {
        const error = new ApiError(429, null, undefined, 41_200);
        expect(failureMessage(error)).toBe('Slow down, try again in 42 s.');
        expect(isReportable(error)).toBe(false);
    });
});
