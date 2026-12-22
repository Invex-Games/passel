// @vitest-environment jsdom
import { ApiError, type Device } from '@passel/core';
import { flushSync, mount, tick, unmount } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import DeviceList from '../src/components/DeviceList.svelte';
import { deviceTitle, kindLabel, lastSeenText } from '../src/components/device-text.ts';

vi.hoisted(() => {
    window.matchMedia ??= (query: string) =>
        ({
            matches: false,
            media: query,
            onchange: null,
            addEventListener: () => {},
            removeEventListener: () => {},
            addListener: () => {},
            removeListener: () => {},
            dispatchEvent: () => false,
        }) as MediaQueryList;
});

const now = Date.parse('2026-12-21T12:00:00.000Z');
const minutesAgo = (m: number) => new Date(now - m * 60_000).toISOString();

const browser: Device = {
    id: 'Mz8kQ2wTn5Rb7Yc3VdL9pXf',
    name: 'Chrome on Windows',
    kind: 'web',
    signedInAt: minutesAgo(600),
    lastSeenAt: minutesAgo(2),
    current: true,
    push: false,
};
const phone: Device = {
    id: 'Hq3vN8mXr2Tk7Lp4WcZ9sBd',
    name: 'Pixel 8',
    kind: 'android',
    signedInAt: minutesAgo(6000),
    lastSeenAt: minutesAgo(180),
    current: false,
    push: true,
};
const unnamed: Device = { ...phone, id: 'Qw2eR4tY6uI8oP0aS1dF3gH', name: null, kind: null, push: false, lastSeenAt: minutesAgo(60 * 24 * 3) };

let component: ReturnType<typeof mount> | undefined;

type Props = {
    load: () => Promise<readonly Device[]>;
    onsignoutdevice: (device: Device) => Promise<void>;
    onsignout?: () => void | Promise<void>;
    signOutNote?: string | null;
};

function render(props: Partial<Props> = {}) {
    const target = document.body.appendChild(document.createElement('div'));
    const handlers = {
        load: vi.fn<Props['load']>(() => Promise.resolve([browser, phone, unnamed])),
        onsignoutdevice: vi.fn<Props['onsignoutdevice']>(() => Promise.resolve()),
        ...props,
    };
    component = mount(DeviceList, { target, props: { ...handlers, now: () => now } });
    flushSync();
    return { target, ...handlers };
}

function button(name: string | RegExp, root: ParentNode = document.body): HTMLButtonElement {
    const found = [...root.querySelectorAll('button')].find((b) =>
        typeof name === 'string' ? (b.getAttribute('aria-label') ?? b.textContent!.trim()) === name : name.test(b.textContent!),
    );
    if (!found) throw new Error(`No button ${name}`);
    return found;
}

const dialog = () => document.body.querySelector<HTMLElement>('[role="alertdialog"][data-state="open"]');
const rows = () => [...document.body.querySelectorAll('li')];

async function settle(): Promise<void> {
    for (let i = 0; i < 5; i++) {
        await tick();
        await new Promise((resolve) => setTimeout(resolve, 0));
    }
    flushSync();
}

afterEach(() => {
    if (component) unmount(component);
    component = undefined;
    document.body.innerHTML = '';
});

describe('DeviceList', () => {
    it('lists each device with its name, kind and when it was last seen, marking this one', async () => {
        render({ onsignout: vi.fn() });
        expect(document.body.textContent).toContain('Loading your devices…');
        await settle();

        const [first, second, third] = rows();
        expect(first!.textContent).toContain('Chrome on Windows');
        expect(first!.textContent).toContain('Web app');
        expect(first!.textContent).toContain('This device');
        expect(first!.textContent).toContain('Seen 2 minutes ago');
        expect(second!.textContent).toContain('Pixel 8');
        expect(second!.textContent).toContain('Notifications on');
        expect(second!.textContent).toContain('Seen 3 hours ago');
        expect(second!.textContent).not.toContain('This device');
        expect(third!.textContent).toContain('Unnamed device');
        expect(third!.textContent).toContain('Seen 3 days ago');
    });

    it('asks before signing another device out, and Cancel signs nothing out', async () => {
        const { onsignoutdevice } = render();
        await settle();
        button('Sign out Pixel 8').click();
        await settle();
        expect(dialog()?.textContent).toContain('Sign out Pixel 8?');
        expect(dialog()?.textContent).toContain('Nothing you’ve sent is deleted.');

        button('Cancel', dialog()!).click();
        await settle();
        expect(dialog()).toBeNull();
        expect(onsignoutdevice).not.toHaveBeenCalled();
    });

    it('signs another device out once confirmed, drops it, says so and loads the list again', async () => {
        const load = vi.fn<Props['load']>().mockResolvedValueOnce([browser, phone]).mockResolvedValueOnce([browser]);
        const { onsignoutdevice } = render({ load });
        await settle();
        button('Sign out Pixel 8').click();
        await settle();
        button('Sign out', dialog()!).click();
        await settle();

        expect(onsignoutdevice).toHaveBeenCalledExactlyOnceWith(phone);
        expect(dialog()).toBeNull();
        expect(rows()).toHaveLength(1);
        expect(document.body.textContent).toContain('Pixel 8 is signed out.');
        expect(load).toHaveBeenCalledTimes(2);
    });

    it('says what else signing this device out does, when the client has something to add', async () => {
        render({ onsignout: () => {}, signOutNote: 'It also stops the export of your files.' });
        await settle();
        button('Sign out Chrome on Windows').click();
        await settle();
        expect(dialog()!.textContent).toContain('It also stops the export of your files.');
        button('Cancel', dialog()!).click();
        await settle();

        button('Sign out Pixel 8').click();
        await settle();
        expect(dialog()!.textContent).not.toContain('export');
    });

    it('signs this device out with the client’s own sign-out, not the API’s device sign-out', async () => {
        const onsignout = vi.fn();
        const { onsignoutdevice } = render({ onsignout });
        await settle();
        button('Sign out Chrome on Windows').click();
        await settle();
        expect(dialog()?.textContent).toContain('Sign out this device?');
        button('Sign out', dialog()!).click();
        await settle();
        expect(onsignout).toHaveBeenCalledOnce();
        expect(onsignoutdevice).not.toHaveBeenCalled();
    });

    it('has no sign-out for this device without a sign-out', async () => {
        render();
        await settle();
        expect(() => button('Sign out Chrome on Windows')).toThrow();
        expect(() => button('Sign out Pixel 8')).not.toThrow();
    });

    it('says why a sign-out failed, and keeps the device', async () => {
        render({ onsignoutdevice: vi.fn(() => Promise.reject(new ApiError(0, null))) });
        await settle();
        button('Sign out Pixel 8').click();
        await settle();
        button('Sign out', dialog()!).click();
        await settle();
        expect(document.body.querySelector('[role="alert"]')?.textContent).toContain('Couldn’t sign Pixel 8 out. Check your connection');
        expect(rows()).toHaveLength(3);
    });

    it('says when the list could not load, and tries again', async () => {
        const load = vi.fn<Props['load']>().mockRejectedValueOnce(new ApiError(401, null)).mockResolvedValueOnce([phone]);
        render({ load });
        await settle();
        expect(document.body.querySelector('[role="alert"]')?.textContent).toContain('Passel refused your sign-in.');
        button('Try again').click();
        await settle();
        expect(document.body.querySelector('[role="alert"]')).toBeNull();
        expect(rows()).toHaveLength(1);
    });

    it('says so when no device is signed in, as under the development sign-in', async () => {
        render({ load: () => Promise.resolve([]) });
        await settle();
        expect(document.body.textContent).toContain('No devices are signed in.');
        expect(rows()).toHaveLength(0);
    });
});

describe('device text', () => {
    it('names a device by its kind until it names itself', () => {
        expect(deviceTitle({ name: 'Pixel 8', kind: 'android' })).toBe('Pixel 8');
        expect(deviceTitle({ name: null, kind: 'extension' })).toBe('Chrome extension');
        expect(deviceTitle({ name: null, kind: null })).toBe('Unnamed device');
        expect(kindLabel('android')).toBe('Android app');
        expect(kindLabel(null)).toBe('Passel app');
    });

    it('says when a device was last seen, relative for a week, then by date', () => {
        expect(lastSeenText(minutesAgo(0.5), now)).toBe('Seen just now');
        expect(lastSeenText(new Date(now + 60_000).toISOString(), now)).toBe('Seen just now');
        expect(lastSeenText(minutesAgo(1), now)).toBe('Seen 1 minute ago');
        expect(lastSeenText(minutesAgo(59), now)).toBe('Seen 59 minutes ago');
        expect(lastSeenText(minutesAgo(60), now)).toBe('Seen 1 hour ago');
        expect(lastSeenText(minutesAgo(60 * 24), now)).toBe('Seen yesterday');
        expect(lastSeenText(minutesAgo(60 * 24 * 6), now)).toBe('Seen 6 days ago');
        expect(lastSeenText(minutesAgo(60 * 24 * 8), now, 'en-GB')).toBe('Seen on 13 Dec 2026');
    });
});
