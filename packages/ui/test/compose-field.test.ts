// @vitest-environment jsdom
import { flushSync, mount, unmount } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import ComposeField from '../src/components/ComposeField.svelte';

let component: ReturnType<typeof mount> | undefined;

function render(onsend: (text: string) => Promise<boolean>, pausedUntil: number | null = null) {
    const target = document.body.appendChild(document.createElement('div'));
    component = mount(ComposeField, { target, props: { onsend, pausedUntil } });
    const textarea = target.querySelector('textarea')!;
    const button = target.querySelector('button')!;
    const type = (text: string) => {
        textarea.value = text;
        textarea.dispatchEvent(new Event('input', { bubbles: true }));
        flushSync();
    };
    return { textarea, button, type };
}

afterEach(() => {
    if (component) unmount(component);
    document.body.innerHTML = '';
});

describe('ComposeField', () => {
    it('labels the text field', () => {
        const { textarea } = render(async () => true);
        expect(document.querySelector(`label[for="${textarea.id}"]`)?.textContent).toBe('Note');
    });

    it('disables Send while the text is blank', () => {
        const { button, type } = render(async () => true);
        expect(button.disabled).toBe(true);
        type(' \n\t ');
        expect(button.disabled).toBe(true);
        type('Pick up milk');
        expect(button.disabled).toBe(false);
    });

    it('sends the text exactly as typed, and clears it once sent', async () => {
        const onsend = vi.fn(async () => true);
        const { textarea, button, type } = render(onsend);
        type('  Pick up milk\n');
        button.click();
        await vi.waitFor(() => expect(textarea.value).toBe(''));
        expect(onsend).toHaveBeenCalledWith('  Pick up milk\n');
    });

    it('keeps the text when the send fails', async () => {
        const onsend = vi.fn(async () => false);
        const { textarea, button, type } = render(onsend);
        type('try again');
        button.click();
        await vi.waitFor(() => expect(button.disabled).toBe(false));
        expect(onsend).toHaveBeenCalledOnce();
        expect(textarea.value).toBe('try again');
    });

    it('counts the seconds down while sending is paused, then lets the kept text be sent', async () => {
        vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] });
        try {
            const onsend = vi.fn(async () => true);
            const { button, type, textarea } = render(onsend, Date.now() + 2_500);
            type('Later');
            expect(button.disabled).toBe(true);
            expect(button.textContent).toContain('Wait 3 s');
            textarea.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true }));
            expect(onsend).not.toHaveBeenCalled();

            await vi.advanceTimersByTimeAsync(2_500);
            flushSync();
            expect(button.disabled).toBe(false);
            expect(button.textContent).toContain('Send');
        } finally {
            vi.useRealTimers();
        }
    });

    it('sends on Ctrl+Enter', async () => {
        const onsend = vi.fn(async () => true);
        const { textarea, type } = render(onsend);
        type('quick');
        textarea.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true }));
        await vi.waitFor(() => expect(onsend).toHaveBeenCalledWith('quick'));
    });
});
