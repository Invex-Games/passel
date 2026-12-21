// The device list's client side ([docs/api](../../../docs/api/README.md#devices-and-push)): the name a browser
// gives itself, and describing this device after a sign-in. Web clients get no push, so they set no push token.

import type { ApiClient } from './api.ts';
import type { Device, DeviceDescription, DeviceKind } from './types.ts';

/** The most a device's name may be, in UTF-16 code units, as the API counts. */
export const maxDeviceNameLength = 64;

/** The part of `navigator` a browser's name comes from. */
export interface BrowserInfo {
    readonly userAgent?: string;
    /** User-Agent Client Hints, which Chromium browsers have. */
    readonly userAgentData?: {
        readonly brands?: readonly { readonly brand: string }[];
        readonly platform?: string;
    };
}

const brandNames: Record<string, string> = {
    'Google Chrome': 'Chrome',
    'Microsoft Edge': 'Edge',
    Opera: 'Opera',
    Brave: 'Brave',
    Vivaldi: 'Vivaldi',
    'Samsung Internet': 'Samsung Internet',
};

const platformNames: Record<string, string> = {
    'Chrome OS': 'ChromeOS',
    'Chromium OS': 'ChromeOS',
};

/** The browser's name from its User-Agent string, most specific first: Edge and Opera say "Chrome" too. */
function browserFromUserAgent(ua: string): string | null {
    if (/\bEdg(?:e|A|iOS)?\//.test(ua)) return 'Edge';
    if (/\b(?:OPR|Opera)\//.test(ua)) return 'Opera';
    if (/\bSamsungBrowser\//.test(ua)) return 'Samsung Internet';
    if (/\b(?:Firefox|FxiOS)\//.test(ua)) return 'Firefox';
    if (/\b(?:Chrome|CriOS)\//.test(ua)) return 'Chrome';
    if (/\bChromium\//.test(ua)) return 'Chromium';
    if (/\bSafari\//.test(ua)) return 'Safari';
    return null;
}

function osFromUserAgent(ua: string): string | null {
    if (/\bWindows\b/.test(ua)) return 'Windows';
    if (/\bAndroid\b/.test(ua)) return 'Android';
    if (/\biPad\b/.test(ua)) return 'iPadOS';
    if (/\b(?:iPhone|iPod)\b/.test(ua)) return 'iOS';
    if (/\bCrOS\b/.test(ua)) return 'ChromeOS';
    if (/\bMac OS X\b|\bMacintosh\b/.test(ua)) return 'macOS';
    if (/\bLinux\b/.test(ua)) return 'Linux';
    return null;
}

/**
 * What a browser calls itself in the device list, such as `Chrome on Windows`: the browser and the system, from
 * User-Agent Client Hints where there are any, or the User-Agent string. `Web browser` when neither says.
 */
export function browserDeviceName(info: BrowserInfo | undefined = globalThis.navigator): string {
    const ua = info?.userAgent ?? '';
    const brands = info?.userAgentData?.brands ?? [];
    // Client Hints list a made-up brand ("Not A;Brand") and "Chromium" beside the browser's own.
    const brand = brands.map((b) => brandNames[b.brand]).find((name) => name !== undefined);
    const browser = brand ?? browserFromUserAgent(ua) ?? (brands.some((b) => b.brand === 'Chromium') ? 'Chromium' : null);
    const platform = info?.userAgentData?.platform;
    const os = (platform ? (platformNames[platform] ?? platform) : null) || osFromUserAgent(ua);
    const name = browser && os ? `${browser} on ${os}` : (browser ?? (os ? `A browser on ${os}` : 'Web browser'));
    return deviceName(name);
}

/**
 * A name the API takes: control characters dropped, spaces trimmed, and at most 64 characters, without cutting a
 * surrogate pair in half. Empty text answers `Web browser`.
 */
export function deviceName(text: string): string {
    let name = text.replace(/[\u0000-\u001f\u007f-\u009f]/g, '').trim();
    if (name.length > maxDeviceNameLength) {
        let end = maxDeviceNameLength;
        const last = name.charCodeAt(end - 1);
        if (last >= 0xd800 && last <= 0xdbff) end--;
        name = name.slice(0, end).trimEnd();
    }
    return name || 'Web browser';
}

/** This browser's description, as a web client of `kind` sends it after a sign-in. */
export function browserDescription(kind: Exclude<DeviceKind, 'android'>, info?: BrowserInfo): DeviceDescription {
    return { name: browserDeviceName(info), kind };
}

/**
 * Whether the list shows this device described differently, or not at all, as a sign-in from before clients
 * described themselves is. `false` when the list has no current device, as under the development scheme.
 */
export function needsDescribing(devices: readonly Device[], description: DeviceDescription): boolean {
    const current = devices.find((device) => device.current);
    return current !== undefined && (current.name !== description.name || current.kind !== description.kind);
}

/**
 * Describes this device, best effort: answers whether the API took it, and never throws, so a failure never stops a
 * sign-in. Call it only with a Google sign-in's credentials: the development scheme has no device, and gets 403.
 */
export async function describeThisDevice(api: Pick<ApiClient, 'describeDevice'>, description: DeviceDescription): Promise<boolean> {
    try {
        await api.describeDevice(description);
        return true;
    } catch {
        return false;
    }
}

/**
 * The device list, for a client that has a device: when the list shows this one undescribed or described otherwise,
 * as a sign-in from before clients described themselves is, it describes it first, best effort, and shows the
 * answer. Without a description, as under the development scheme, it only lists.
 */
export async function loadDevices(
    api: Pick<ApiClient, 'listDevices' | 'describeDevice'>,
    description?: DeviceDescription | null,
): Promise<Device[]> {
    const devices = await api.listDevices();
    if (!description || !needsDescribing(devices, description)) return devices;
    try {
        const described = await api.describeDevice(description);
        return devices.map((device) => (device.current ? described : device));
    } catch {
        return devices;
    }
}
