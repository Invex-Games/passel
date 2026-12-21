// The words the device list shows for a device: what to call it, which app it is, and when it was last seen.

import type { Device, DeviceKind } from '@passel/core';

const unnamed: Record<DeviceKind, string> = {
    android: 'Android phone',
    web: 'Web browser',
    extension: 'Chrome extension',
};

/** The device's own name, or a stand-in by its kind until it names itself. */
export function deviceTitle(device: Pick<Device, 'name' | 'kind'>): string {
    return device.name ?? (device.kind ? unnamed[device.kind] : 'Unnamed device');
}

const kinds: Record<DeviceKind, string> = {
    android: 'Android app',
    web: 'Web app',
    extension: 'Extension',
};

/** Which Passel app the device is. */
export function kindLabel(kind: DeviceKind | null): string {
    return kind ? kinds[kind] : 'Passel app';
}

const minute = 60_000;
const hour = 60 * minute;
const day = 24 * hour;

/**
 * When the device was last seen, as `Seen 5 minutes ago`, or `Seen on 3 Dec 2026` past a week. The API sees a
 * device when it signs in or refreshes its tokens, so this is up to 15 minutes behind real use, never ahead of it.
 */
export function lastSeenText(lastSeenAt: string, now: number, locale?: string): string {
    const seen = Date.parse(lastSeenAt);
    const ago = Math.max(0, now - seen);
    // The words around it are English, so the relative part is too.
    const relative = new Intl.RelativeTimeFormat('en', { numeric: 'auto' });
    if (ago < minute) return 'Seen just now';
    if (ago < hour) return `Seen ${relative.format(-Math.floor(ago / minute), 'minute')}`;
    if (ago < day) return `Seen ${relative.format(-Math.floor(ago / hour), 'hour')}`;
    if (ago < 7 * day) return `Seen ${relative.format(-Math.floor(ago / day), 'day')}`;
    return `Seen on ${new Intl.DateTimeFormat(locale, { dateStyle: 'medium' }).format(new Date(seen))}`;
}

/** The full time, for a tooltip. */
export function fullTime(timestamp: string, locale?: string): string {
    return new Intl.DateTimeFormat(locale, { dateStyle: 'full', timeStyle: 'short' }).format(new Date(timestamp));
}
