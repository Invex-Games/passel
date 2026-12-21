import { describe, expect, it } from 'vitest';
import { ApiClient, ApiError } from '../src/api.ts';
import { AuthSession, localLock, MemoryTokenStorage, newNonce } from '../src/auth.ts';
import {
    browserDescription,
    browserDeviceName,
    describeThisDevice,
    deviceName,
    loadDevices,
    maxDeviceNameLength,
    needsDescribing,
} from '../src/devices.ts';
import { EventStream } from '../src/events.ts';
import { parseDevice, parseDeviceList, type Device } from '../src/types.ts';
import { FakePassel } from '../testing/fake-server.ts';
import describeFixture from '../../../docs/api/fixtures/devices/describe.json' with { type: 'json' };
import deviceFixture from '../../../docs/api/fixtures/devices/device.json' with { type: 'json' };
import listFixture from '../../../docs/api/fixtures/devices/list.json' with { type: 'json' };
import { origin, settle, setup } from './helpers.ts';

/** A fake API, and Google sign-ins of the same account, each its own installation with its own storage. */
function google() {
    let time = Date.parse('2026-12-21T09:00:00.000Z');
    const fake = new FakePassel({ now: () => time });
    const signIn = async (subject = 'sam') => {
        const session = new AuthSession({ baseUrl: origin, storage: new MemoryTokenStorage(), lock: localLock(), fetch: fake.fetch, now: () => time });
        const nonce = newNonce();
        await session.signInWithGoogle(FakePassel.googleIdToken(subject, nonce, 'Sam Example'), nonce);
        const api = new ApiClient({ baseUrl: origin, credentials: session, fetch: fake.fetch, retryDelays: [0, 0, 0], random: () => 0 });
        return { session, api };
    };
    return { fake, signIn, advance: (ms: number) => (time += ms) };
}

describe('parseDeviceList', () => {
    it('reads the fixture, in its order', () => {
        expect(parseDeviceList(listFixture)).toEqual(listFixture.devices);
        expect(parseDevice(deviceFixture)).toEqual(deviceFixture);
    });

    it('keeps a device of an unknown kind or with no name, so it can still be signed out', () => {
        const [device] = parseDeviceList({ devices: [{ ...deviceFixture, kind: 'watch', name: null, extra: 1 }] });
        expect(device).toMatchObject({ id: deviceFixture.id, kind: null, name: null });
    });

    it('skips entries that are not devices, and refuses a body that is not a list', () => {
        expect(parseDeviceList({ devices: [null, { ...deviceFixture, id: 3 }, { ...deviceFixture, lastSeenAt: 'soon' }] })).toEqual([]);
        expect(() => parseDeviceList({ items: [] })).toThrow(TypeError);
    });
});

describe('ApiClient devices', () => {
    it('lists none under the development scheme, which cannot describe itself', async () => {
        const { api } = setup();
        expect(await api.listDevices()).toEqual([]);
        const error = await api.describeDevice(describeFixture as never).catch((e: unknown) => e);
        expect(error).toBeInstanceOf(ApiError);
        expect((error as ApiError).status).toBe(403);
        expect(await describeThisDevice(api, { name: 'Chrome on Windows', kind: 'web' })).toBe(false);
    });

    it('lists the account’s devices most recently seen first, with this one marked current', async () => {
        const { fake, signIn, advance } = google();
        const phone = await signIn();
        advance(60_000);
        const browser = await signIn();
        await browser.api.describeDevice({ name: 'Chrome on Windows', kind: 'web' });

        const devices = await browser.api.listDevices();
        expect(devices.map((d) => [d.name, d.current])).toEqual([
            ['Chrome on Windows', true],
            [null, false],
        ]);
        expect(devices[0]).toMatchObject({ kind: 'web', push: false, signedInAt: '2026-12-21T09:01:00.000Z' });

        // A refresh is a sighting, and moves the device up.
        advance(60_000);
        fake.expireAccessTokens();
        expect((await phone.api.listDevices()).map((d) => [d.name, d.current])).toEqual([
            [null, true],
            ['Chrome on Windows', false],
        ]);
    });

    it('describes this device, and answers it as the list now shows it', async () => {
        const { signIn } = google();
        const { api } = await signIn();
        const device = await api.describeDevice({ name: 'Edge on macOS', kind: 'web' });
        expect(device).toMatchObject({ name: 'Edge on macOS', kind: 'web', current: true, push: false });
        expect(await describeThisDevice(api, { name: 'Edge on macOS', kind: 'web' })).toBe(true);
    });

    it('signs another device out: its tokens stop working and its stream ends at once', async () => {
        const { fake, signIn } = google();
        const phone = await signIn();
        const browser = await signIn();
        const stream = new EventStream({ api: phone.api, onEvent: () => {} });
        stream.start();
        await settle();
        expect(fake.openStreams('google:sam')).toBe(1);

        const target = (await browser.api.listDevices()).find((d) => !d.current)!;
        await browser.api.signOutDevice(target.id);

        expect(fake.openStreams('google:sam')).toBe(0);
        expect((await browser.api.listDevices()).map((d) => d.current)).toEqual([true]);
        const error = await phone.api.me().catch((e: unknown) => e);
        expect((error as ApiError).isUnauthorized).toBe(true);
        stream.stop();
    });

    it('counts a device already signed out, or not found, as done, and sends the id encoded', async () => {
        const { fake, signIn } = google();
        const { api } = await signIn();
        await api.signOutDevice('no such/device');
        expect(fake.requests.at(-1)).toBe('DELETE /api/devices/no%20such%2Fdevice');
    });

    it('cannot sign out another account’s device', async () => {
        const { fake, signIn } = google();
        const sam = await signIn('sam');
        const other = fake.addDevice('google:alex', { name: 'Pixel 8', kind: 'android' });
        await sam.api.signOutDevice(other);
        expect(fake.devices('google:alex').map((d) => d.id)).toEqual([other]);
    });

    it('retries a describe after a server fault, since saying it again changes nothing', async () => {
        const { fake, signIn } = google();
        const { api } = await signIn();
        let failures = 1;
        fake.intercept = (request) =>
            request.method === 'PUT' && failures-- > 0 ? new Response(null, { status: 503 }) : undefined;
        await api.describeDevice({ name: 'Chrome on Linux', kind: 'web' });
        expect(fake.requests.filter((r) => r === 'PUT /api/devices/current')).toHaveLength(2);
    });
});

describe('FakePassel devices', () => {
    it('lists devices added for a development user, which the development scheme can sign out', async () => {
        const { fake, api } = setup();
        const id = fake.addDevice('dev', { name: 'Pixel 8', kind: 'android', push: true, lastSeenAt: '2026-12-21T10:00:00.000Z' });
        fake.addDevice('dev', { name: 'Old laptop', kind: 'web', lastSeenAt: '2026-12-01T10:00:00.000Z' });
        expect((await api.listDevices()).map((d) => [d.name, d.push, d.current])).toEqual([
            ['Pixel 8', true, false],
            ['Old laptop', false, false],
        ]);
        await api.signOutDevice(id);
        expect(fake.devices('dev').map((d) => d.name)).toEqual(['Old laptop']);
    });

    it('signs `Dev <user> <device>` in as a stable device of that user, which plain `Dev <user>` lists but is not', async () => {
        let time = Date.parse('2026-12-21T09:00:00.000Z');
        const fake = new FakePassel({ now: () => time });
        const client = (credentials: string) =>
            new ApiClient({
                baseUrl: origin,
                credentials: { authorization: () => Promise.resolve(credentials), refreshAfter: () => Promise.resolve(null) },
                fetch: fake.fetch,
                retryDelays: [],
            });
        const phone = client('Dev dev android');
        const browser = client('Dev dev');

        const described = await phone.describeDevice({ name: 'Pixel 8', kind: 'android' });
        expect(described).toMatchObject({ name: 'Pixel 8', current: true });
        time += 60_000;
        // The same user and device is the same device on every request, and each request is a sighting.
        expect(await phone.listDevices()).toEqual([{ ...described, lastSeenAt: '2026-12-21T09:01:00.000Z' }]);
        // The scheme's name is case-insensitive, as the API's.
        expect((await client('dev dev android').listDevices()).map((d) => d.id)).toEqual([described.id]);

        // Plain `Dev dev` lists it, as not its own, and still has no device to describe.
        expect((await browser.listDevices()).map((d) => [d.id, d.current])).toEqual([[described.id, false]]);
        expect(((await browser.describeDevice({ name: 'Chrome', kind: 'web' }).catch((e: unknown) => e)) as ApiError).status).toBe(403);
        // Another user's device of the same name is another device.
        expect(await client('Dev alice android').listDevices()).toMatchObject([{ current: true, name: null }]);

        // Signed out from another device, it ends its stream, and its next request makes it again, unnamed, with the
        // same id, which the API derives from the account and the device's name.
        const stream = new EventStream({ api: phone, onEvent: () => {} });
        stream.start();
        await settle();
        expect(fake.openStreams('dev')).toBe(1);
        await browser.signOutDevice(described.id);
        expect(fake.openStreams('dev')).toBe(0);
        stream.stop();
        expect(await phone.listDevices()).toMatchObject([{ id: described.id, current: true, name: null }]);

        // A deleted account's development user is a new account, whose device of the same name is a new device.
        await phone.deleteAccount((await phone.me()).id);
        expect((await phone.listDevices())[0]!.id).not.toBe(described.id);
    });

    it('ends an installation’s streams at once on its own sign-out, and on a reused refresh token', async () => {
        const fake = new FakePassel();
        const post = async (path: string, body: unknown) =>
            fake.fetch(`${origin}${path}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
        // Signs in, and holds a stream open with the access token.
        const signIn = async () => {
            const nonce = newNonce();
            const tokens = (await (await post('/api/auth/google', { idToken: FakePassel.googleIdToken('sam', nonce), nonce })).json()) as {
                accessToken: string;
                refreshToken: string;
            };
            const api = new ApiClient({
                baseUrl: origin,
                credentials: { authorization: () => Promise.resolve(`Bearer ${tokens.accessToken}`), refreshAfter: () => Promise.resolve(null) },
                fetch: fake.fetch,
            });
            const stream = new EventStream({ api, onEvent: () => {} });
            stream.start();
            return { ...tokens, stream };
        };
        const own = await signIn();
        const reused = await signIn();
        await settle();
        expect(fake.openStreams('google:sam')).toBe(2);

        await post('/api/auth/sign-out', { refreshToken: own.refreshToken });
        expect(fake.openStreams('google:sam')).toBe(1);

        // A rotated refresh token presented again is taken as a stolen copy, which signs the installation out.
        await post('/api/auth/refresh', { refreshToken: reused.refreshToken });
        expect(fake.openStreams('google:sam')).toBe(1);
        expect((await post('/api/auth/refresh', { refreshToken: reused.refreshToken })).status).toBe(401);
        expect(fake.openStreams('google:sam')).toBe(0);
        own.stream.stop();
        reused.stream.stop();
    });

    it.each(['Dev dev android extra', 'Dev dev  android', 'Dev dev bad!', 'Dev dev ' + 'x'.repeat(65), 'Dev '])(
        'refuses the development header %j, as the API does',
        async (header) => {
            const fake = new FakePassel();
            const response = await fake.fetch(`${origin}/api/devices`, { headers: { Authorization: header } });
            expect(response.status).toBe(401);
        },
    );

    it('validates a description as the API does', async () => {
        const { fake, signIn } = google();
        await signIn();
        const { session } = await signIn();
        const put = async (body: unknown) => {
            const response = await fake.fetch(`${origin}/api/devices/current`, {
                method: 'PUT',
                headers: { Authorization: await session.authorization(), 'Content-Type': 'application/json' },
                body: JSON.stringify(body),
            });
            return response.status;
        };
        expect(await put({ name: '  ', kind: 'web' })).toBe(400);
        expect(await put({ name: 'x'.repeat(65), kind: 'web' })).toBe(400);
        expect(await put({ name: 'tab\tname', kind: 'web' })).toBe(400);
        expect(await put({ name: 'Chrome', kind: 'watch' })).toBe(400);
        expect(await put({ name: '  Chrome  ', kind: 'extension' })).toBe(200);
        expect(fake.devices('google:sam').find((d) => d.kind === 'extension')?.name).toBe('Chrome');
    });

    it('drops a deleted account’s devices', async () => {
        const { fake, signIn } = google();
        const { api } = await signIn();
        await api.deleteAccount((await api.me()).id);
        expect(fake.devices('google:sam')).toEqual([]);
    });
});

describe('browserDeviceName', () => {
    const cases: Array<[string, Parameters<typeof browserDeviceName>[0], string]> = [
        [
            'Chrome on Windows, from Client Hints',
            {
                userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
                userAgentData: { brands: [{ brand: 'Not A(Brand' }, { brand: 'Chromium' }, { brand: 'Google Chrome' }], platform: 'Windows' },
            },
            'Chrome on Windows',
        ],
        [
            'Edge on macOS, from Client Hints',
            { userAgentData: { brands: [{ brand: 'Chromium' }, { brand: 'Microsoft Edge' }], platform: 'macOS' } },
            'Edge on macOS',
        ],
        ['ChromeOS, by its Client Hints name', { userAgentData: { brands: [{ brand: 'Google Chrome' }], platform: 'Chrome OS' } }, 'Chrome on ChromeOS'],
        [
            'Firefox on Linux',
            { userAgent: 'Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0' },
            'Firefox on Linux',
        ],
        [
            'Safari on iOS',
            { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1' },
            'Safari on iOS',
        ],
        [
            'Safari on macOS',
            { userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15' },
            'Safari on macOS',
        ],
        [
            'Edge from its User-Agent alone',
            { userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0' },
            'Edge on Windows',
        ],
        [
            'Chrome on Android',
            { userAgent: 'Mozilla/5.0 (Linux; Android 15; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36' },
            'Chrome on Android',
        ],
        ['a system without a browser', { userAgent: 'Something (Windows NT 10.0)' }, 'A browser on Windows'],
        ['nothing known', { userAgent: '' }, 'Web browser'],
        ['no navigator', undefined, 'Web browser'],
    ];

    it.each(cases)('names %s', (_, info, expected) => {
        expect(browserDeviceName(info ?? {})).toBe(expected);
    });

    it('describes this browser as the kind of client it is', () => {
        expect(browserDescription('extension', { userAgentData: { brands: [{ brand: 'Google Chrome' }], platform: 'Linux' } })).toEqual({
            name: 'Chrome on Linux',
            kind: 'extension',
        });
    });
});

describe('deviceName', () => {
    it('drops control characters, trims, and cuts to 64 without halving a surrogate pair', () => {
        expect(deviceName('  Chrome\u0007 on\nLinux  ')).toBe('Chrome onLinux');
        expect(deviceName('x'.repeat(100))).toHaveLength(maxDeviceNameLength);
        const name = deviceName('x'.repeat(63) + '🙂');
        expect(name).toBe('x'.repeat(63));
        expect(deviceName('\u0001')).toBe('Web browser');
    });
});

describe('needsDescribing', () => {
    const device = (overrides: Partial<Device>): Device => ({ ...(deviceFixture as Device), ...overrides });
    const description = { name: 'Chrome on Windows', kind: 'web' } as const;

    it('is true when this device is unnamed or named otherwise, and false when it matches or is not listed', () => {
        expect(needsDescribing([device({ current: true, name: null, kind: null })], description)).toBe(true);
        expect(needsDescribing([device({ current: true, name: 'Chrome on Linux', kind: 'web' })], description)).toBe(true);
        expect(needsDescribing([device({ current: true, name: 'Chrome on Windows', kind: 'web' })], description)).toBe(false);
        expect(needsDescribing([device({ current: false, name: null })], description)).toBe(false);
        expect(needsDescribing([], description)).toBe(false);
    });
});

describe('loadDevices', () => {
    const description = { name: 'Chrome on Windows', kind: 'web' } as const;

    it('describes a device signed in before clients described themselves, then shows it described', async () => {
        const { fake, signIn } = google();
        const { api } = await signIn();
        const devices = await loadDevices(api, description);
        expect(devices).toMatchObject([{ name: 'Chrome on Windows', kind: 'web', current: true }]);
        expect(fake.devices('google:sam')[0]).toMatchObject({ name: 'Chrome on Windows', kind: 'web' });

        // Described already: it only lists.
        const before = fake.requests.length;
        await loadDevices(api, description);
        expect(fake.requests.slice(before)).toEqual(['GET /api/devices']);
    });

    it('still shows the list when describing fails, and only lists without a description', async () => {
        const { fake, signIn } = google();
        const { api } = await signIn();
        fake.intercept = (request) => (request.method === 'PUT' ? new Response(null, { status: 400 }) : undefined);
        expect(await loadDevices(api, description)).toMatchObject([{ name: null, current: true }]);
        const before = fake.requests.length;
        await loadDevices(api, null);
        expect(fake.requests.slice(before)).toEqual(['GET /api/devices']);
    });
});
