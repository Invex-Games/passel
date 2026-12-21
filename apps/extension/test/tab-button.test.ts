import { describe, expect, it } from 'vitest';
import { tabButton } from '../src/tab-button.ts';

describe('tabButton', () => {
    const ready = { sendable: true, sending: false, sent: false, waitSeconds: 0 };

    it('sends a sendable tab', () => {
        expect(tabButton(ready)).toEqual({ label: 'Send this tab', disabled: false });
        expect(tabButton({ ...ready, sendable: false })).toEqual({ label: 'Send this tab', disabled: true });
    });

    it('says when it is sending and when it has sent', () => {
        expect(tabButton({ ...ready, sending: true })).toEqual({ label: 'Sending…', disabled: true });
        expect(tabButton({ ...ready, sent: true })).toEqual({ label: 'Sent', disabled: true });
    });

    it('counts down while a rate limit pauses sending, then can be pressed again', () => {
        expect(tabButton({ ...ready, waitSeconds: 42 })).toEqual({ label: 'Wait 42 s', disabled: true });
        expect(tabButton({ ...ready, waitSeconds: 0 })).toEqual({ label: 'Send this tab', disabled: false });
    });
});
