// An in-memory Passel API that follows docs/api: the development sign-in (with or without a device) and Google sign-in's tokens, the feed with keyset paging, sends and
// deletes, files (but not ranges of one) and their thumbnails (as large as the image is), the event stream, the client error reports, deleting and exporting the account and its files, the devices, and the rate limits. Tests call its `fetch` directly; `stub-server.ts` serves it over HTTP so the web
// app and the extension can run before the real API does. It is for tests and local runs only.

import type { ClientErrorReport, ClientKind } from '../src/client-errors.ts';
import type { Device, DeviceKind, FileItem, Item } from '../src/types.ts';

export { FakeScreen, heicBytes, pngBytes } from './fake-screen.ts';

/**
 * Answers a request instead of the fake, or `undefined` to let the fake answer it. It may wait first, or call `next`
 * for the fake's own answer and hold that back.
 */
export type Intercept = (
    request: Request,
    next: () => Promise<Response>,
) => Promise<Response | undefined> | Response | undefined;

export interface FakePasselOptions {
    /** The `retry:` the stream's first frame carries, in ms. */
    readonly retryMs?: number;
    /** Sends `ping` after this many ms without another event; 0 (the default) never pings. */
    readonly pingMs?: number;
    /** Adds CORS headers, for previewing a client outside its own origin. The real API sends none. */
    readonly cors?: boolean;
    /** Error reports taken a minute, from everyone, before a 429; 0 (the default) takes every one. */
    readonly clientErrorsPerMinute?: number;
    /** Sends taken in any 60 seconds per user before a 429, as the API's 60; 0 (the default) takes every one. */
    readonly sendsPerMinute?: number;
    /** Uploads taken in any 60 seconds per user before a 429, as the API's 60; 0 (the default) takes every one. */
    readonly uploadsPerMinute?: number;
    /** The largest file, in bytes; the API's 100 MB by default. One over it gets 413. */
    readonly maxFileBytes?: number;
    /** What a user's files and waiting uploads may add up to, in bytes; the API's 1 GB by default. Past it is a 409. */
    readonly maxUserBytes?: number;
    /** How many items a user may keep; the API's 10,000 by default. At the limit a send and an upload get 409. */
    readonly maxItems?: number;
    /** Google sign-ins taken a minute before a 429, as the API's 10 per address; 0 (the default) takes every one. */
    readonly signInsPerMinute?: number;
    /** Refreshes taken a minute before a 429, as the API's 30 per address; 0 (the default) takes every one. */
    readonly refreshesPerMinute?: number;
    /** The seconds an access token lasts; 900, as the API's, by default. */
    readonly accessTokenSeconds?: number;
    /** The clock for access tokens, the rate limits and how long an upload waits, in ms since the epoch. */
    readonly now?: () => number;
}

/** An installation: one Google sign-in on one device. */
interface Installation {
    readonly user: string;
    /** The public id the device list gives it, as the API's session id: never part of a token. */
    readonly id: string;
    name: string | null;
    kind: DeviceKind | null;
    readonly signedInAt: string;
    /** The last sign-in or refresh. */
    lastSeenAt: string;
    pushToken: string | null;
    /** The refresh token that works now. */
    refreshToken: string;
    /** The ones it replaced: presenting one again revokes the installation. */
    readonly rotated: Set<string>;
    revoked: boolean;
}

interface AccessToken {
    readonly installation: Installation;
    readonly expiresAt: number;
}

/** A device to add with `addDevice`, as if it had signed in elsewhere. */
export interface NewDevice {
    readonly name?: string | null;
    readonly kind?: DeviceKind | null;
    /** When it signed in; now by default. */
    readonly signedInAt?: string;
    /** When it was last seen; when it signed in by default. */
    readonly lastSeenAt?: string;
    /** Whether it has a push token. */
    readonly push?: boolean;
}

const deviceKinds: readonly string[] = ['android', 'web', 'extension'];
const pushTokenPattern = /^[A-Za-z0-9\-_:.]{1,4096}$/;

/** An item to store: an item's own properties, with the id and time made up when left out. */
export type NewItem = DistributiveOmit<Item, 'id' | 'createdAt'> & { readonly id?: string; readonly createdAt?: string };

type DistributiveOmit<T, K extends PropertyKey> = T extends unknown ? Omit<T, K> : never;

interface StoredItem {
    readonly seq: number;
    readonly item: Item;
    /** A file's bytes. */
    readonly content?: Uint8Array<ArrayBuffer>;
}

/** Bytes that were uploaded and not sent yet. */
interface StoredUpload {
    readonly user: string;
    readonly content: Uint8Array<ArrayBuffer>;
    readonly mediaType: string;
    readonly at: number;
}

/** How long an upload waits for its send. */
const uploadLifetimeMs = 60 * 60_000;

interface UserRecord {
    readonly id: string;
    /** The key the fake knows the user by: the development name, or `google:<subject>`. */
    readonly name: string;
    /** The name `/api/me` and the tokens answer. */
    displayName: string;
    /** Newest first. */
    items: StoredItem[];
}

interface OpenStream {
    readonly user: string;
    /** What opened it, held so that an abort still ends it (see `#answering`). */
    readonly request: Request;
    /** The access token that opened it, which ends it when it expires; none under the development scheme. */
    readonly accessToken?: string;
    /** The installation it was opened by, whose remote sign-out ends it at once; none under the development scheme. */
    readonly installation?: Installation;
    readonly controller: ReadableStreamDefaultController<Uint8Array>;
    ping: ReturnType<typeof setTimeout> | undefined;
}

const encoder = new TextEncoder();
/**
 * The development scheme, as the API reads it: `Dev <user>`, or `Dev <user> <device>` with one space and a device
 * name under the same rules. The scheme's name is case-insensitive (RFC 9110); the names are not.
 */
const devPattern = /^[Dd][Ee][Vv] ([A-Za-z0-9._-]{1,64})(?: ([A-Za-z0-9._-]{1,64}))?$/;
const alphabet = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

function newId(): string {
    const bytes = crypto.getRandomValues(new Uint8Array(22));
    return Array.from(bytes, (b) => alphabet[b % alphabet.length]).join('');
}

function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
    return new Response(JSON.stringify(body), {
        status,
        headers: { 'Content-Type': status >= 400 ? 'application/problem+json' : 'application/json', ...headers },
    });
}

/** One of Passel's own problems, with the type clients know it by. */
function refused(status: number, type: string, title: string, detail: string): Response {
    return json(status, { type: `https://passel.link/problems/${type}`, title, status, detail });
}

/** The API's 429, as docs/api/fixtures/problems/too-many-requests.json has it. */
function tooManyRequests(retryAfterSeconds: number, detail: string, auth: boolean): Response {
    return json(
        429,
        { type: 'https://tools.ietf.org/html/rfc6585#section-4', title: 'Too Many Requests', status: 429, detail },
        { 'Retry-After': String(retryAfterSeconds), ...(auth && { 'Cache-Control': 'no-store' }) },
    );
}

/**
 * A sliding window of the requests let through in the last minute, per key. A request refused with 429 isn't
 * counted, so room comes back as each one turns a minute old.
 */
class MinuteWindow {
    readonly #times = new Map<string, number[]>();

    /** Counts a request now, or answers the seconds until one may go through, at least 1. */
    take(key: string, limit: number, now: number): number | null {
        const times = (this.#times.get(key) ?? []).filter((t) => now - t < 60_000);
        if (times.length >= limit) {
            this.#times.set(key, times);
            return Math.max(1, Math.ceil((times[0]! + 60_000 - now) / 1000));
        }
        times.push(now);
        this.#times.set(key, times);
        return null;
    }

    clear(): void {
        this.#times.clear();
    }
}

function problem(status: number, title: string, errors?: Record<string, string[]>): Response {
    return json(status, { type: `https://tools.ietf.org/html/rfc9110`, title, status, ...(errors && { errors }) });
}

/**
 * .NET's `string.IsNullOrWhiteSpace` for a string: every character is a Unicode space separator, a line or
 * paragraph separator, U+0009 to U+000D, or U+0085. Unlike JavaScript's `\s`, U+FEFF is not whitespace.
 */
function isWhitespaceOnly(text: string): boolean {
    return /^[\p{Zs}\p{Zl}\p{Zp}\t\n\v\f\r\u0085]*$/u.test(text);
}

const ascii = (content: Uint8Array, from: number, to: number) => String.fromCharCode(...content.subarray(from, to));

/** The image types that have a thumbnail. */
const thumbnailTypes: readonly string[] = ['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

/** The type of a file by its first bytes: a few of the API's, enough for a client's icons. */
export function sniff(content: Uint8Array): string {
    const starts = (...bytes: number[]) => bytes.every((byte, i) => content[i] === byte);
    if (content.length === 0) return 'application/octet-stream';
    if (starts(0xff, 0xd8, 0xff)) return 'image/jpeg';
    if (starts(0x89, 0x50, 0x4e, 0x47)) return 'image/png';
    if (starts(0x47, 0x49, 0x46, 0x38)) return 'image/gif';
    if (starts(0x52, 0x49, 0x46, 0x46) && ascii(content, 8, 12) === 'WEBP') return 'image/webp';
    if (ascii(content, 4, 8) === 'ftyp' && ascii(content, 8, 12) === 'heic') return 'image/heic';
    if (starts(0x25, 0x50, 0x44, 0x46, 0x2d)) return 'application/pdf';
    if (starts(0x50, 0x4b, 3, 4)) return 'application/zip';
    try {
        // Only the start, as the API reads it, so a character may be cut short at the end.
        const text = new TextDecoder('utf-8', { fatal: true }).decode(content.subarray(0, 4096), { stream: true });
        return /[\u0000-\u0008\u000b\u000e-\u001f\u007f]/.test(text) ? 'application/octet-stream' : 'text/plain';
    } catch {
        return 'application/octet-stream';
    }
}

/** How much of a zip each read gets. */
const zipChunkBytes = 64 * 1024;

const crcTable = Uint32Array.from({ length: 256 }, (_, i) => {
    for (let bit = 0; bit < 8; bit++) i = i & 1 ? (i >>> 1) ^ 0xedb88320 : i >>> 1;
    return i;
});

function crc32(content: Uint8Array): number {
    let crc = 0xffffffff;
    for (const byte of content) crc = (crc >>> 8) ^ crcTable[(crc ^ byte) & 0xff]!;
    return (crc ^ 0xffffffff) >>> 0;
}

interface ZipEntry {
    /** ASCII, as an item's id is. */
    readonly name: string;
    readonly size: number;
    /** The bytes, read when the zip reaches them. Throws when they have gone. */
    readonly read: () => Uint8Array<ArrayBuffer>;
}

/** How long the zip of these entries is, to the byte. */
const zipLength = (entries: readonly ZipEntry[]) =>
    entries.reduce((sum, { name, size }) => sum + 30 + 46 + 2 * name.length + size, 22);

/** A zip with its entries stored as they are, from front to back, as the API writes one. */
function* storedZip(entries: readonly ZipEntry[]): Generator<Uint8Array<ArrayBuffer>, void> {
    // Little-endian fields, each a value and how many bytes it takes.
    const fields = (...values: ReadonlyArray<readonly [value: number, bytes: 2 | 4]>) => {
        const view = new DataView(new ArrayBuffer(values.reduce((sum, [, bytes]) => sum + bytes, 0)));
        let at = 0;
        for (const [value, bytes] of values) {
            if (bytes === 2) view.setUint16(at, value, true);
            else view.setUint32(at, value, true);
            at += bytes;
        }
        return new Uint8Array(view.buffer);
    };
    const january1980 = 0x21;
    const list: Array<Uint8Array<ArrayBuffer>> = [];
    let offset = 0;
    for (const { name, size, read } of entries) {
        const content = read();
        const about = [[20, 2], [0, 2], [0, 2], [0, 2], [january1980, 2], [crc32(content), 4], [size, 4], [size, 4], [name.length, 2], [0, 2]] as const;
        yield fields([0x04034b50, 4], ...about);
        yield encoder.encode(name);
        for (let at = 0; at < size; at += zipChunkBytes) yield content.slice(at, at + zipChunkBytes);
        list.push(fields([0x02014b50, 4], [20, 2], ...about, [0, 2], [0, 2], [0, 2], [0, 4], [offset, 4]), encoder.encode(name));
        offset += 30 + name.length + size;
    }
    yield* list;
    const listed = list.reduce((sum, part) => sum + part.length, 0);
    yield fields([0x06054b50, 4], [0, 2], [0, 2], [entries.length, 2], [entries.length, 2], [listed, 4], [offset, 4], [0, 2]);
}

export class FakePassel {
    readonly #users = new Map<string, UserRecord>();
    readonly #streams = new Set<OpenStream>();
    /**
     * The requests being answered. Node stops passing an abort on to a `Request`'s signal once the `Request` is
     * collected, and listening to the signal doesn't keep it, so something must hold it for as long as an abort matters.
     */
    readonly #answering = new Set<Request>();
    readonly #options: FakePasselOptions;
    #seq = 0;

    /** Set by a test to fail, delay or replace requests. */
    intercept: Intercept | null = null;

    /** Every request the fake received, in order, as `METHOD /path?query`. */
    readonly requests: string[] = [];

    /** The error reports the fake took, in order. */
    readonly clientErrors: ClientErrorReport[] = [];

    /** Called with each error report the fake takes; the stub API prints them. */
    onClientError: ((report: ClientErrorReport) => void) | null = null;

    #clientErrorTimes: number[] = [];
    readonly #sendWindow = new MinuteWindow();
    readonly #signInWindow = new MinuteWindow();
    readonly #refreshWindow = new MinuteWindow();
    readonly #uploadWindow = new MinuteWindow();
    readonly #uploads = new Map<string, StoredUpload>();
    /** What breaks off each export of files that is running, by its user. */
    readonly #exports = new Map<string, () => void>();

    /** Refuses every upload with the 507 the API gives when its server's disk is short of space. */
    diskFull = false;

    /**
     * Answers the next `count` requests whose path is `path` (`/api/items` counts sends only, and `{id}` is any
     * item's) with 429 and `Retry-After: retryAfterSeconds`, before anything else, as if a limit had been reached. For
     * tests and local runs.
     */
    limitNext(
        path: '/api/items' | '/api/items/{id}/thumbnail' | '/api/uploads' | '/api/auth/google' | '/api/auth/refresh' | '/api/events',
        retryAfterSeconds: number,
        count = 1,
    ): void {
        this.#forced.push({ path, retryAfterSeconds, count });
    }

    readonly #forced: Array<{ readonly path: string; readonly retryAfterSeconds: number; count: number }> = [];

    /** Forgets every request the limits counted, as a minute passing would. */
    resetLimits(): void {
        this.#sendWindow.clear();
        this.#signInWindow.clear();
        this.#refreshWindow.clear();
        this.#uploadWindow.clear();
    }

    readonly #installations = new Set<Installation>();
    /** The development devices, by user and device name: the one each `Dev <user> <device>` signs in as. */
    readonly #devInstallations = new Map<string, Installation>();
    readonly #accessTokens = new Map<string, AccessToken>();
    readonly #googleUsers = new Map<string, string>();

    /**
     * How many accounts Google sign-in may create, counting those that exist (development users don't count), or
     * `Infinity` (the default) for no cap. A new account past it gets 403 `https://passel.link/problems/full`.
     */
    capacity = Infinity;

    /** The refresh and sign-out requests the fake took, in order, as `refresh` or `sign-out` and the token. */
    readonly authRequests: Array<{ readonly kind: 'refresh' | 'sign-out'; readonly refreshToken: string }> = [];

    constructor(options: FakePasselOptions = {}) {
        this.#options = options;
    }

    /** The fake's `fetch`, which a client takes in place of the global one. */
    readonly fetch = async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
        const request = new Request(input, init);
        const signal = request.signal;
        const url = new URL(request.url);
        this.requests.push(`${request.method} ${url.pathname}${url.search}`);
        if (signal.aborted) throw abortError();

        const next = () => this.#handle(request, url);
        this.#answering.add(request);
        try {
            const intercepted = await raceAbort(Promise.resolve(this.intercept?.(request, next)), signal);
            const response = intercepted ?? (await next());
            return this.#options.cors ? withCors(response) : response;
        } finally {
            this.#answering.delete(request);
        }
    };

    /**
     * Adds an item to a user's feed without announcing it, as if it was stored while no stream was open. A file's
     * bytes are `content`, or as many zeros as its size.
     */
    store(user: string, item: NewItem, content?: Uint8Array<ArrayBuffer>): Item {
        const record = this.#user(user);
        const full = { ...item, id: item.id ?? newId(), createdAt: item.createdAt ?? new Date().toISOString() } as Item;
        record.items.unshift({ seq: ++this.#seq, item: full, ...(content && { content }) });
        return full;
    }

    /** Adds a file to a user's feed, with its size and type told from its bytes, without announcing it. */
    storeFile(user: string, name: string, content: Uint8Array<ArrayBuffer> | string): FileItem {
        const bytes = typeof content === 'string' ? encoder.encode(content) : content;
        return this.store(user, { kind: 'file', name, size: bytes.length, mediaType: sniff(bytes) }, bytes) as FileItem;
    }

    /** The bytes a user's files and waiting uploads take. */
    storedBytes(user: string): number {
        this.#expireUploads();
        const sent = this.#user(user).items.reduce((sum, { item }) => sum + (item.kind === 'file' ? item.size : 0), 0);
        return [...this.#uploads.values()].reduce((sum, upload) => sum + (upload.user === user ? upload.content.length : 0), sent);
    }

    /** Adds an item and announces it, as a send from another client would. */
    create(user: string, item: NewItem): Item {
        const full = this.store(user, item);
        this.emit(user, 'item-created', full);
        return full;
    }

    /** Deletes an item and announces it, as a delete from another client would. */
    remove(user: string, id: string): void {
        const record = this.#user(user);
        record.items = record.items.filter((stored) => stored.item.id !== id);
        this.emit(user, 'item-deleted', { id });
    }

    /** A user's items, newest first. */
    items(user: string): Item[] {
        return this.#user(user).items.map((stored) => stored.item);
    }

    /** Sends one event to every open stream of a user. */
    emit(user: string, event: string, data: unknown): void {
        this.write(user, `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
    }

    /** Writes raw text to every open stream of a user. */
    write(user: string, text: string): void {
        for (const stream of this.#streams) {
            if (stream.user !== user) continue;
            stream.controller.enqueue(encoder.encode(text));
            this.#schedulePing(stream);
        }
    }

    /** Ends every open stream, or a user's, as a server restart would. */
    closeStreams(user?: string): void {
        for (const stream of [...this.#streams]) {
            if (user !== undefined && stream.user !== user) continue;
            this.#close(stream);
            stream.controller.close();
        }
    }

    /** Whether an export of a user's files is running. */
    exportsFiles(user: string): boolean {
        return this.#exports.has(user);
    }

    /** Breaks off every export of files, as the server stopping would. */
    breakExports(): void {
        for (const breakOff of [...this.#exports.values()]) breakOff();
    }

    /**
     * A Google ID token the fake takes for a Google account's subject, with the nonce it carries. The fake signs a
     * Google account in as the user `google:<subject>`, so its items are `items('google:<subject>')`.
     */
    static googleIdToken(subject: string, nonce: string, name = subject): string {
        // btoa takes Latin-1 only, so the JSON's UTF-8 bytes are encoded, as a real token's are.
        const bytes = new TextEncoder().encode(JSON.stringify({ sub: subject, nonce, name }));
        return `fake-google.${btoa(String.fromCharCode(...bytes))}`;
    }

    /** Expires every access token now, and ends the streams they opened, as time passing would. */
    expireAccessTokens(): void {
        this.#accessTokens.clear();
        for (const stream of [...this.#streams]) {
            if (stream.accessToken === undefined) continue;
            this.#close(stream);
            stream.controller.close();
        }
    }

    /** The installations that are signed in, for a user or for everyone. */
    installations(user?: string): number {
        return [...this.#installations].filter((i) => !i.revoked && (user === undefined || i.user === user)).length;
    }

    /**
     * Signs a device in to a user's account, as a Google sign-in on another device would, and answers its id. Its
     * tokens are no one's, so it only shows in the device list, until something signs it out.
     */
    addDevice(user: string, device: NewDevice = {}): string {
        const signedInAt = device.signedInAt ?? new Date(this.#now()).toISOString();
        const installation = this.#newInstallation(user, signedInAt);
        installation.name = device.name ?? null;
        installation.kind = device.kind ?? null;
        installation.lastSeenAt = device.lastSeenAt ?? signedInAt;
        installation.pushToken = device.push ? `fake-push-${newId()}` : null;
        return installation.id;
    }

    /** A user's devices, as `GET /api/devices` lists them to a caller that is none of them. */
    devices(user: string): Device[] {
        return this.#deviceList(user, undefined);
    }

    /** How many streams are open, for a user or for everyone. */
    openStreams(user?: string): number {
        return [...this.#streams].filter((stream) => user === undefined || stream.user === user).length;
    }

    async #handle(request: Request, url: URL): Promise<Response> {
        if (request.method === 'OPTIONS') return new Response(null, { status: 204 });
        if (!url.pathname.startsWith('/api/')) return problem(404, 'Not Found');
        // Anonymous: an Authorization header is ignored, and no user is made.
        const forced = this.#takeForced(request, url);
        if (forced) return forced;
        if (url.pathname === '/api/client-errors' && request.method === 'POST') return this.#clientError(request);
        // As the API: the limit is checked before the body is read, and a refused sign-in or refresh counts too.
        if (url.pathname === '/api/auth/google' && request.method === 'POST')
            return this.#limit(this.#signInWindow, this.#options.signInsPerMinute, 'sign-ins', true) ?? this.#signIn(request);
        if (url.pathname === '/api/auth/refresh' && request.method === 'POST')
            return this.#limit(this.#refreshWindow, this.#options.refreshesPerMinute, 'refreshes', true) ?? this.#refresh(request);
        if (url.pathname === '/api/auth/sign-out' && request.method === 'POST') return this.#signOut(request);

        const header = request.headers.get('Authorization') ?? '';
        const dev = devPattern.exec(header);
        let name: string | undefined = dev?.[1];
        let accessToken: string | undefined;
        let installation: Installation | undefined;
        if (dev?.[2] !== undefined) installation = this.#devInstallation(dev[1]!, dev[2]);
        // Anything else after `Dev ` breaks the rules, and is refused rather than read as Bearer.
        else if (name === undefined && /^dev /i.test(header)) return new Response(null, { status: 401 });
        if (name === undefined && header.startsWith('Bearer ')) {
            accessToken = header.slice('Bearer '.length);
            const token = this.#accessTokens.get(accessToken);
            if (token && !token.installation.revoked && this.#now() < token.expiresAt) {
                installation = token.installation;
                name = installation.user;
            }
        }
        if (name === undefined) return new Response(null, { status: 401 });
        const user = this.#user(name);
        const path = url.pathname;

        if (path === '/api/me' && request.method === 'GET') return json(200, { id: user.id, name: user.displayName });
        if (path === '/api/me' && request.method === 'DELETE') return this.#deleteAccount(user, request);
        if (path === '/api/me/export' && request.method === 'GET') return this.#export(user);
        if (path === '/api/me/export/files' && request.method === 'GET') return this.#exportFiles(user, request);
        if (path === '/api/items' && request.method === 'GET') return this.#list(user, url);
        if (path === '/api/items' && request.method === 'POST')
            return this.#limit(this.#sendWindow, this.#options.sendsPerMinute, 'sends', false, user.name) ?? this.#send(user, request);
        if (path === '/api/uploads' && request.method === 'POST')
            return this.#limit(this.#uploadWindow, this.#options.uploadsPerMinute, 'uploads', false, user.name) ?? this.#upload(user, request);
        if (path === '/api/events' && request.method === 'GET') return this.#events(user, request, accessToken, installation);
        if (path === '/api/devices' && request.method === 'GET') return json(200, { devices: this.#deviceList(user.name, installation) });
        if (path === '/api/devices/current' && request.method === 'PUT') return this.#describe(user, installation, request);
        if (path === '/api/devices/current/push' && (request.method === 'PUT' || request.method === 'DELETE'))
            return this.#pushToken(installation, request);
        const device = /^\/api\/devices\/([^/]+)$/.exec(path);
        if (device && device[1] !== 'current' && request.method === 'DELETE') return this.#signOutDevice(user, decodeURIComponent(device[1]!));

        const file = /^\/api\/items\/([^/]+)\/file$/.exec(path);
        if (file && request.method === 'GET') return this.#download(user, decodeURIComponent(file[1]!));

        const thumbnail = /^\/api\/items\/([^/]+)\/thumbnail$/.exec(path);
        if (thumbnail && request.method === 'GET') return this.#thumbnail(user, decodeURIComponent(thumbnail[1]!));

        const match = /^\/api\/items\/([^/]+)$/.exec(path);
        if (match) {
            const id = decodeURIComponent(match[1]!);
            const stored = user.items.find((s) => s.item.id === id);
            if (!stored) return problem(404, 'Not Found');
            if (request.method === 'GET') return json(200, stored.item);
            if (request.method === 'DELETE') {
                this.remove(user.name, id);
                return new Response(null, { status: 204 });
            }
        }
        return problem(405, 'Method Not Allowed');
    }

    /** Whether a user exists, by the name the fake knows them by. A deleted account doesn't, until it is used again. */
    hasUser(name: string): boolean {
        return this.#users.has(name);
    }

    /**
     * As the API: 415, 413 over 16 KB, 400 for a body it can't read or one that doesn't name the caller's account,
     * then everything goes at once: the user and their items, every installation and token, and their open streams.
     */
    async #deleteAccount(user: UserRecord, request: Request): Promise<Response> {
        if (!(request.headers.get('Content-Type') ?? '').startsWith('application/json'))
            return problem(415, 'Unsupported Media Type');
        const bytes = new Uint8Array(await request.arrayBuffer());
        if (bytes.length > 16 * 1024) return problem(413, 'Content Too Large');

        let body: unknown;
        try {
            body = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
        } catch {
            return problem(400, 'The request body could not be read.');
        }
        if (typeof body !== 'object' || body === null || Array.isArray(body)) return problem(400, 'The request body could not be read.');
        if ((body as Record<string, unknown>).userId !== user.id)
            return problem(400, 'One or more validation errors occurred.', { userId: ["The user id must be the signed-in user's."] });

        this.#users.delete(user.name);
        this.#googleUsers.delete(user.name);
        for (const [id, upload] of this.#uploads) if (upload.user === user.name) this.#uploads.delete(id);
        // A development user of the same name is a new account, whose devices get new ids.
        for (const key of [...this.#devInstallations.keys()]) if (key.startsWith(`${user.name} `)) this.#devInstallations.delete(key);
        for (const installation of [...this.#installations]) if (installation.user === user.name) this.#revoke(installation);
        for (const [token, access] of this.#accessTokens) if (access.installation.user === user.name) this.#accessTokens.delete(token);
        this.closeStreams(user.name);
        return new Response(null, { status: 204 });
    }

    #deviceList(user: string, caller: Installation | undefined): Device[] {
        return [...this.#installations]
            .filter((i) => !i.revoked && i.user === user)
            .sort((a, b) => Date.parse(b.lastSeenAt) - Date.parse(a.lastSeenAt))
            .map((i) => this.#device(i, caller));
    }

    #device(installation: Installation, caller: Installation | undefined): Device {
        const { id, name, kind, signedInAt, lastSeenAt } = installation;
        return { id, name, kind, signedInAt, lastSeenAt, current: installation === caller, push: installation.pushToken !== null };
    }

    /** The development scheme's 403: it has no device. */
    #noDevice(): Response {
        return json(403, {
            type: 'https://tools.ietf.org/html/rfc9110#section-15.5.4',
            title: 'Forbidden',
            status: 403,
            detail: 'The development sign-in has no device. Sign in with Google.',
        });
    }

    /** As the API: 403 under the development scheme, 415, 413, 400 for a body it can't read, then the field rules. */
    async #describe(user: UserRecord, installation: Installation | undefined, request: Request): Promise<Response> {
        if (!installation) return this.#noDevice();
        const body = await this.#smallJsonBody(request);
        if (body instanceof Response) return body;
        const errors: Record<string, string[]> = {};
        const name = typeof body.name === 'string' ? body.name.trim() : null;
        if (name === null || name.length < 1 || name.length > 64 || /[\u0000-\u001f\u007f-\u009f]/.test(name))
            errors.name = ['The name must be 1 to 64 characters with no control characters.'];
        if (typeof body.kind !== 'string' || !deviceKinds.includes(body.kind)) errors.kind = ['The kind must be android, web or extension.'];
        if (Object.keys(errors).length > 0) return problem(400, 'One or more validation errors occurred.', errors);
        installation.name = name;
        installation.kind = body.kind as DeviceKind;
        return json(200, this.#device(installation, installation));
    }

    async #pushToken(installation: Installation | undefined, request: Request): Promise<Response> {
        if (!installation) return this.#noDevice();
        if (request.method === 'DELETE') {
            installation.pushToken = null;
            return new Response(null, { status: 204 });
        }
        const body = await this.#smallJsonBody(request);
        if (body instanceof Response) return body;
        if (typeof body.token !== 'string' || !pushTokenPattern.test(body.token))
            return problem(400, 'One or more validation errors occurred.', { token: ['The token is not a valid FCM registration token.'] });
        // One token, one device: any other device that had it loses it.
        for (const other of this.#installations) if (other.pushToken === body.token) other.pushToken = null;
        installation.pushToken = body.token;
        return new Response(null, { status: 204 });
    }

    /** Signs the device out, which ends its open streams at once; another account's, or one already gone, is a 404. */
    #signOutDevice(user: UserRecord, id: string): Response {
        const installation = [...this.#installations].find((i) => !i.revoked && i.user === user.name && i.id === id);
        if (!installation) return problem(404, 'Not Found');
        this.#revoke(installation);
        return new Response(null, { status: 204 });
    }

    /** A JSON object of at most 16 KB, as the API reads one: 415, 413, then 400. */
    async #smallJsonBody(request: Request): Promise<Record<string, unknown> | Response> {
        if (!(request.headers.get('Content-Type') ?? '').startsWith('application/json'))
            return problem(415, 'Unsupported Media Type');
        const bytes = new Uint8Array(await request.arrayBuffer());
        if (bytes.length > 16 * 1024) return problem(413, 'Content Too Large');
        try {
            const body: unknown = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
            if (typeof body === 'object' && body !== null && !Array.isArray(body)) return body as Record<string, unknown>;
        } catch {
            // Answered below.
        }
        return problem(400, 'The request body could not be read.');
    }

    /**
     * The installation `Dev <user> <device>` signs in as: created on its first request, and the same one after, until
     * it is signed out, when the next request creates it again, with no name or push token. Its id stays the same, as
     * the API derives it from the user's account and the device's name. Every request is a sighting.
     */
    #devInstallation(user: string, device: string): Installation {
        const key = `${user} ${device}`;
        let installation = this.#devInstallations.get(key);
        if (!installation || installation.revoked) {
            installation = this.#newInstallation(user, undefined, installation?.id);
            this.#devInstallations.set(key, installation);
        } else {
            installation.lastSeenAt = new Date(this.#now()).toISOString();
        }
        return installation;
    }

    #newInstallation(user: string, signedInAt = new Date(this.#now()).toISOString(), id = newId()): Installation {
        const installation: Installation = {
            user,
            id,
            refreshToken: `rt-${newId()}`,
            rotated: new Set(),
            revoked: false,
            name: null,
            kind: null,
            signedInAt,
            lastSeenAt: signedInAt,
            pushToken: null,
        };
        this.#installations.add(installation);
        return installation;
    }

    #export(user: UserRecord): Response {
        const exportedAt = new Date(this.#now()).toISOString();
        return json(
            200,
            { exportedAt, user: { id: user.id, name: user.displayName }, items: user.items.map((s) => s.item) },
            { 'Cache-Control': 'no-store', 'Content-Disposition': `attachment; filename="passel-export-${exportedAt.slice(0, 10)}.json"` },
        );
    }

    /**
     * As the API: 429 while another export of the user's files runs, 204 for a user who has none, and otherwise one zip
     * whose length is exact, read as the client takes it. It breaks off when a file goes before the zip has reached it,
     * by itself or with the account. Unlike the API, it names each file by its item's id: no client reads the names.
     */
    #exportFiles(user: UserRecord, request: Request): Response {
        if (this.#exports.has(user.name))
            return tooManyRequests(30, 'Your files are being exported already. Try again when that export is done.', false);

        const headers = { 'Content-Security-Policy': 'sandbox', 'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'no-store' };
        const entries = user.items.flatMap(({ item, content }): ZipEntry[] => {
            if (item.kind !== 'file') return [];
            const read = () => {
                if (this.#users.get(user.name) !== user || !user.items.some((stored) => stored.item === item)) throw new Error('Deleted');
                return content ?? new Uint8Array(item.size);
            };
            return [{ name: item.id, size: item.size, read }];
        });
        if (entries.length === 0) return new Response(null, { status: 204, headers });

        const zip = storedZip(entries);
        // By the request, which the body holds on to: Node stops passing an abort on to its signal once it is collected.
        const end = () => {
            this.#exports.delete(user.name);
            request.signal.removeEventListener('abort', onAbort);
        };
        let onAbort = () => {};
        const body = new ReadableStream<Uint8Array>(
            {
                start: (controller) => {
                    const breakOff = (error: unknown) => {
                        end();
                        controller.error(error);
                    };
                    this.#exports.set(user.name, () => breakOff(new TypeError('network error')));
                    onAbort = () => breakOff(abortError());
                    request.signal.addEventListener('abort', onAbort, { once: true });
                },
                pull: (controller) => {
                    try {
                        const { done, value } = zip.next();
                        if (!done) return controller.enqueue(value);
                    } catch {
                        return this.#exports.get(user.name)?.();
                    }
                    end();
                    controller.close();
                },
                cancel: end,
            },
            // Nothing is read ahead, so a test knows how far the zip is.
            { highWaterMark: 0 },
        );
        return new Response(body, {
            status: 200,
            headers: {
                ...headers,
                'Content-Type': 'application/zip',
                'Content-Length': String(zipLength(entries)),
                'Content-Disposition': `attachment; filename="passel-files-${new Date(this.#now()).toISOString().slice(0, 10)}.zip"`,
            },
        });
    }

    #list(user: UserRecord, url: URL): Response {
        const limitText = url.searchParams.get('limit');
        const limit = limitText === null ? 50 : Number(limitText);
        if (!Number.isInteger(limit) || limit < 1 || limit > 100)
            return problem(400, 'One or more validation errors occurred.', { limit: ['The limit must be 1 to 100.'] });

        let items = user.items;
        const cursor = url.searchParams.get('cursor');
        if (cursor !== null) {
            const match = /^c(\d+)$/.exec(cursor);
            if (!match) return problem(400, 'One or more validation errors occurred.', { cursor: ['The cursor is not valid.'] });
            const after = Number(match[1]);
            items = items.filter((stored) => stored.seq < after);
        }

        const page = items.slice(0, limit);
        const more = items.length > limit;
        return json(200, { items: page.map((s) => s.item), nextCursor: more ? `c${page.at(-1)!.seq}` : null });
    }

    #expireUploads(): void {
        for (const [id, upload] of this.#uploads) if (this.#now() - upload.at >= uploadLifetimeMs) this.#uploads.delete(id);
    }

    /** The 409 of a user who has as many items as they may keep, or `null` while there is room. */
    #tooManyItems(user: UserRecord): Response | null {
        const limit = this.#options.maxItems ?? 10_000;
        if (user.items.length < limit) return null;
        return refused(
            409,
            'too-many-items',
            'You have reached the item limit',
            `You can keep at most ${limit.toLocaleString('en-US')} items in Passel. Delete something to make room for this one.`,
        );
    }

    /** As the API, but only once the whole body is here: 409 at the item limit, 413, 409 for the storage, then 507. */
    async #upload(user: UserRecord, request: Request): Promise<Response> {
        const content = new Uint8Array(await request.arrayBuffer());
        const tooMany = this.#tooManyItems(user);
        if (tooMany) return tooMany;
        if (content.length > (this.#options.maxFileBytes ?? 100 * 1024 * 1024))
            return refused(413, 'file-too-large', 'The file is too large', 'A file can be at most 100 MB.');
        if (this.storedBytes(user.name) + content.length > (this.#options.maxUserBytes ?? 1024 * 1024 * 1024))
            return refused(
                409,
                'storage-full',
                'Your storage is full',
                'Your files can add up to at most 1 GB. Delete some to make room for this one.',
            );
        if (this.diskFull)
            return refused(
                507,
                'server-storage-full',
                "Passel can't take files right now",
                "Passel's server is short of space. Links and notes still work. Try the file again later.",
            );
        const id = newId();
        const mediaType = sniff(content);
        this.#uploads.set(id, { user: user.name, content, mediaType, at: this.#now() });
        return json(201, { id, size: content.length, mediaType });
    }

    #download(user: UserRecord, id: string): Response {
        const stored = user.items.find((s) => s.item.id === id);
        if (stored?.item.kind !== 'file') return problem(404, 'Not Found');
        const { name, size, mediaType } = stored.item;
        return new Response(stored.content ?? new Uint8Array(size), {
            status: 200,
            headers: {
                'Content-Type': mediaType,
                'Content-Length': String(size),
                'Content-Disposition': `attachment; filename="${name.replace(/[^\x20-\x7e]|["\\]/g, '_')}"; filename*=UTF-8''${encodeURIComponent(name.toWellFormed())}`,
                'Content-Security-Policy': 'sandbox',
                'X-Content-Type-Options': 'nosniff',
                'Cache-Control': 'no-store',
                ETag: `"${id}"`,
            },
        });
    }

    /**
     * As the API: 404 for all but a JPEG, PNG, GIF or WebP image, by its bytes, so an image stored without its bytes is
     * a damaged one. Unlike the API, which makes a small WebP, it answers with the image as it is: browsers show it.
     */
    #thumbnail(user: UserRecord, id: string): Response {
        const stored = user.items.find((s) => s.item.id === id);
        if (stored?.item.kind !== 'file' || !stored.content || !thumbnailTypes.includes(sniff(stored.content))) return problem(404, 'Not Found');
        return new Response(stored.content, {
            status: 200,
            headers: {
                'Content-Type': 'image/webp',
                'Content-Security-Policy': 'sandbox',
                'X-Content-Type-Options': 'nosniff',
                'Cache-Control': 'no-store',
            },
        });
    }

    async #send(user: UserRecord, request: Request): Promise<Response> {
        if (!(request.headers.get('Content-Type') ?? '').startsWith('application/json'))
            return problem(415, 'Unsupported Media Type');

        let parsed: unknown;
        try {
            parsed = await request.json();
        } catch {
            return problem(400, 'The request body could not be read.');
        }
        if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed))
            return problem(400, 'The request body could not be read.');
        const body = parsed as Record<string, unknown>;

        const invalid = (field: string, message: string) =>
            problem(400, 'One or more validation errors occurred.', { [field]: [message] });

        let item: Item;
        let content: Uint8Array<ArrayBuffer> | undefined;
        let sentUpload: string | undefined;
        if (body.kind === 'note') {
            const text = body.text;
            if (typeof text !== 'string' || text.length < 1 || text.length > 65536 || isWhitespaceOnly(text))
                return invalid('text', 'The text must be 1 to 65,536 characters and not only whitespace.');
            item = { kind: 'note', id: newId(), createdAt: new Date().toISOString(), text };
        } else if (body.kind === 'link') {
            const { url, title } = body;
            if (typeof url !== 'string' || url.length > 2048 || !/^https?:\/\/[^\s]+$/i.test(url) || !URL.canParse(url))
                return invalid('url', 'The URL must be an absolute http or https URL.');
            if (title !== undefined && title !== null && (typeof title !== 'string' || title.length > 256 || isWhitespaceOnly(title)))
                return invalid('title', 'The title must be 1 to 256 characters and not only whitespace.');
            item = { kind: 'link', id: newId(), createdAt: new Date().toISOString(), url, title: (title as string | undefined) ?? null };
        } else if (body.kind === 'file') {
            const { uploadId, name } = body;
            const errors: Record<string, string[]> = {};
            if (typeof uploadId !== 'string' || uploadId === '') errors.uploadId = ["The upload's id is required."];
            if (typeof name !== 'string' || isWhitespaceOnly(name)) errors.name = ["The file's name must not be empty or whitespace only."];
            else if (name.length > 255) errors.name = ["The file's name must be at most 255 characters."];
            else if (name === '.' || name === '..' || /[/\\\u0000-\u001f\u007f-\u009f]/.test(name))
                errors.name = ["The file's name must be a name, not a path: no /, \\ or control characters."];
            if (Object.keys(errors).length > 0) return problem(400, 'One or more validation errors occurred.', errors);

            this.#expireUploads();
            const upload = this.#uploads.get(uploadId as string);
            // Sent already, older than an hour, another user's, or none at all: one answer for them all.
            if (upload?.user !== user.name) return invalid('uploadId', 'There is no such upload waiting to be sent.');
            sentUpload = uploadId as string;
            content = upload.content;
            item = {
                kind: 'file',
                id: newId(),
                createdAt: new Date().toISOString(),
                name: name as string,
                size: content.length,
                mediaType: upload.mediaType,
            };
        } else {
            return problem(400, 'The request body could not be read.');
        }

        // As the API, only now: an upload that was sent already is refused as that, and one refused here still waits.
        const tooMany = this.#tooManyItems(user);
        if (tooMany) return tooMany;
        if (sentUpload !== undefined) this.#uploads.delete(sentUpload);

        user.items.unshift({ seq: ++this.#seq, item, ...(content && { content }) });
        this.emit(user.name, 'item-created', item);
        return json(201, item, { Location: `/api/items/${item.id}` });
    }

    /** As the API: 429 before the body is read, 415, 413, 400 for a body it can't read, then the field rules. */
    async #clientError(request: Request): Promise<Response> {
        const limit = this.#options.clientErrorsPerMinute ?? 0;
        if (limit > 0) {
            const now = Date.now();
            this.#clientErrorTimes = this.#clientErrorTimes.filter((t) => now - t < 60_000);
            if (this.#clientErrorTimes.length >= limit) {
                const wait = Math.max(1, Math.ceil((60_000 - (now - this.#clientErrorTimes[0]!)) / 1000));
                return json(429, { title: 'Too Many Requests', status: 429 }, { 'Retry-After': String(wait) });
            }
            this.#clientErrorTimes.push(now);
        }

        // As the API: application/json, and a charset, wherever it is among the parameters, of utf-8 only.
        const [mediaType = '', ...parameters] = (request.headers.get('Content-Type') ?? '').split(';').map((p) => p.trim());
        const charsets = parameters
            .map((p) => /^charset\s*=\s*"?([^"]*)"?$/i.exec(p)?.[1])
            .filter((c): c is string => c !== undefined);
        if (mediaType.toLowerCase() !== 'application/json' || charsets.some((c) => c.toLowerCase() !== 'utf-8'))
            return problem(415, 'Unsupported Media Type');

        const unreadable = () => problem(400, 'The request body could not be read.');
        let bytes: Uint8Array;
        try {
            bytes = new Uint8Array(await request.arrayBuffer());
        } catch {
            return unreadable();
        }
        if (bytes.length > 16 * 1024) return problem(413, 'Content Too Large');

        let parsed: unknown;
        try {
            parsed = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
        } catch {
            return unreadable();
        }
        if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return unreadable();
        const body = parsed as Record<string, unknown>;
        const fields = ['client', 'appVersion', 'message', 'stack'];
        for (const [name, value] of Object.entries(body)) {
            if (!fields.includes(name)) return unreadable();
            if (value !== null && typeof value !== 'string') return unreadable();
        }

        const { client, appVersion, message, stack } = body as Record<string, string | null | undefined>;
        const errors: Record<string, string[]> = {};
        if (client !== 'web' && client !== 'extension' && client !== 'android')
            errors.client = ['The client must be web, extension or android.'];
        if (typeof appVersion !== 'string' || !/^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$/.test(appVersion))
            errors.appVersion = ['The app version must be 1 to 32 letters, digits and . + _ -, starting with a letter or digit.'];
        if (typeof message !== 'string' || isWhitespaceOnly(message))
            errors.message = ['The message must not be empty or whitespace only.'];
        else if (message.length > 500) errors.message = ['The message must be at most 500 characters.'];
        if (typeof stack === 'string' && stack.length > 2000) errors.stack = ['The stack must be at most 2,000 characters.'];
        if (Object.keys(errors).length > 0) return problem(400, 'One or more validation errors occurred.', errors);

        const report: ClientErrorReport = { client: client as ClientKind, appVersion: appVersion!, message: message!, stack: stack ?? null };
        this.clientErrors.push(report);
        this.onClientError?.(report);
        return new Response(null, { status: 204 });
    }

    /** A 429 when the window is full, counting the request otherwise; `undefined` lets it through. */
    #limit(window: MinuteWindow, limit: number | undefined, what: string, auth: boolean, key = ''): Response | undefined {
        if (!limit || limit <= 0) return undefined;
        const wait = window.take(key, limit, this.#now());
        if (wait === null) return undefined;
        return tooManyRequests(wait, `At most ${limit} ${what} a minute. Try again after Retry-After seconds.`, auth);
    }

    #takeForced(request: Request, url: URL): Response | undefined {
        const path = url.pathname.replace(/^\/api\/items\/[^/]+\/thumbnail$/, '/api/items/{id}/thumbnail');
        const isSend = path === '/api/items' && request.method === 'POST';
        const index = this.#forced.findIndex((f) => f.path === path && (f.path !== '/api/items' || isSend) && f.count > 0);
        if (index === -1) return undefined;
        const forced = this.#forced[index]!;
        if (--forced.count === 0) this.#forced.splice(index, 1);
        return tooManyRequests(forced.retryAfterSeconds, 'Too many requests. Try again after Retry-After seconds.', forced.path.startsWith('/api/auth/'));
    }

    #now(): number {
        return (this.#options.now ?? Date.now)();
    }

    async #authBody(request: Request): Promise<Record<string, unknown> | Response> {
        if (!(request.headers.get('Content-Type') ?? '').startsWith('application/json'))
            return problem(415, 'Unsupported Media Type');
        try {
            const body: unknown = await request.json();
            if (typeof body === 'object' && body !== null && !Array.isArray(body)) return body as Record<string, unknown>;
        } catch {
            // Answered below.
        }
        return problem(400, 'The request body could not be read.');
    }

    #issue(installation: Installation): Response {
        const accessToken = `at-${newId()}`;
        const seconds = this.#options.accessTokenSeconds ?? 900;
        this.#accessTokens.set(accessToken, { installation, expiresAt: this.#now() + seconds * 1000 });
        const user = this.#user(installation.user);
        return json(
            200,
            { accessToken, expiresIn: seconds, refreshToken: installation.refreshToken, user: { id: user.id, name: user.displayName } },
            { 'Cache-Control': 'no-store' },
        );
    }

    async #signIn(request: Request): Promise<Response> {
        const body = await this.#authBody(request);
        if (body instanceof Response) return body;
        const { idToken, nonce } = body;
        if (typeof idToken !== 'string' || idToken === '' || typeof nonce !== 'string' || nonce === '')
            return problem(400, 'One or more validation errors occurred.', { idToken: ['The ID token and the nonce are required.'] });

        let claims: { sub?: unknown; nonce?: unknown; name?: unknown };
        try {
            if (!idToken.startsWith('fake-google.')) throw new Error();
            const binary = atob(idToken.slice('fake-google.'.length));
            const bytes = Uint8Array.from(binary, (c) => c.charCodeAt(0));
            claims = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)) as typeof claims;
        } catch {
            return json(401, { type: 'https://tools.ietf.org/html/rfc9110#section-15.5.2', title: 'Unauthorized', status: 401 });
        }
        if (typeof claims.sub !== 'string' || claims.nonce !== nonce)
            return json(401, { type: 'https://tools.ietf.org/html/rfc9110#section-15.5.2', title: 'Unauthorized', status: 401 });

        const name = `google:${claims.sub}`;
        if (!this.#googleUsers.has(name)) {
            if (this.#googleUsers.size >= this.capacity)
                return json(403, {
                    type: 'https://passel.link/problems/full',
                    title: 'Passel is full',
                    status: 403,
                    detail: "Passel has room for no more accounts, so it can't create one for this Google account.",
                });
            this.#googleUsers.set(name, typeof claims.name === 'string' ? claims.name : claims.sub);
        }
        const record = this.#user(name);
        record.displayName = this.#googleUsers.get(name)!;

        return this.#issue(this.#newInstallation(name));
    }

    async #refresh(request: Request): Promise<Response> {
        const body = await this.#authBody(request);
        if (body instanceof Response) return body;
        const { refreshToken } = body;
        if (typeof refreshToken !== 'string' || refreshToken === '')
            return problem(400, 'One or more validation errors occurred.', { refreshToken: ['The refresh token is required.'] });
        this.authRequests.push({ kind: 'refresh', refreshToken });

        for (const installation of this.#installations) {
            if (installation.revoked) continue;
            if (installation.rotated.has(refreshToken)) {
                // A rotated token in use again: taken as a stolen copy, so the installation is signed out.
                this.#revoke(installation);
                return new Response(null, { status: 401 });
            }
            if (installation.refreshToken === refreshToken) {
                installation.rotated.add(refreshToken);
                installation.refreshToken = `rt-${newId()}`;
                installation.lastSeenAt = new Date(this.#now()).toISOString();
                return this.#issue(installation);
            }
        }
        return new Response(null, { status: 401 });
    }

    async #signOut(request: Request): Promise<Response> {
        const body = await this.#authBody(request);
        if (body instanceof Response) return body;
        const { refreshToken } = body;
        if (typeof refreshToken === 'string') {
            this.authRequests.push({ kind: 'sign-out', refreshToken });
            for (const installation of this.#installations)
                if (installation.refreshToken === refreshToken || installation.rotated.has(refreshToken)) this.#revoke(installation);
        }
        return new Response(null, { status: 204 });
    }

    /**
     * Signs an installation out, by any route: its own sign-out, a reused refresh token, another device, or deleting the
     * account. Its tokens stop working, and its open streams end at once, as the API ends them on every instance.
     */
    #revoke(installation: Installation): void {
        installation.revoked = true;
        installation.pushToken = null;
        this.#installations.delete(installation);
        for (const [token, access] of this.#accessTokens) if (access.installation === installation) this.#accessTokens.delete(token);
        for (const stream of [...this.#streams]) {
            if (stream.installation !== installation) continue;
            this.#close(stream);
            stream.controller.close();
        }
    }

    #events(user: UserRecord, request: Request, accessToken?: string, installation?: Installation): Response {
        let open: OpenStream | undefined;
        const body = new ReadableStream<Uint8Array>({
            start: (controller) => {
                open = {
                    user: user.name,
                    request,
                    controller,
                    ping: undefined,
                    ...(accessToken !== undefined && { accessToken }),
                    ...(installation !== undefined && { installation }),
                };
                this.#streams.add(open);
                const retry = this.#options.retryMs ?? 3000;
                controller.enqueue(encoder.encode(`retry: ${retry}\nevent: resync\ndata: {}\n\n`));
                this.#schedulePing(open);
            },
            cancel: () => {
                if (open) this.#close(open);
            },
        });
        request.signal.addEventListener(
            'abort',
            () => {
                if (!open || !this.#streams.has(open)) return;
                this.#close(open);
                open.controller.error(abortError());
            },
            { once: true },
        );
        return new Response(body, {
            status: 200,
            headers: { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' },
        });
    }

    #schedulePing(stream: OpenStream): void {
        const pingMs = this.#options.pingMs ?? 0;
        if (pingMs <= 0) return;
        clearTimeout(stream.ping);
        stream.ping = setTimeout(() => {
            if (!this.#streams.has(stream)) return;
            stream.controller.enqueue(encoder.encode('event: ping\ndata: {}\n\n'));
            this.#schedulePing(stream);
        }, pingMs);
    }

    #close(stream: OpenStream): void {
        clearTimeout(stream.ping);
        this.#streams.delete(stream);
    }

    #user(name: string): UserRecord {
        let record = this.#users.get(name);
        if (!record) {
            record = { id: newId(), name, displayName: name, items: [] };
            this.#users.set(name, record);
        }
        return record;
    }
}

/**
 * An `XMLHttpRequest` that sends through `fetch`, such as a fake's, with a progress event halfway and one at the end.
 * It has only what an upload uses. A test makes it the global one, since jsdom's own goes to the network.
 */
export function fakeXhr(fetch: (url: string, init: RequestInit) => Promise<Response>): typeof XMLHttpRequest {
    class FakeXhr {
        status = 0;
        responseText = '';
        readonly upload: { onprogress: ((event: { loaded: number }) => void) | null } = { onprogress: null };
        onload: (() => void) | null = null;
        onerror: (() => void) | null = null;
        onabort: (() => void) | null = null;
        #method = '';
        #url = '';
        readonly #headers: Record<string, string> = {};
        #responseHeaders = new Headers();
        readonly #controller = new AbortController();

        open(method: string, url: string): void {
            this.#method = method;
            this.#url = url;
        }

        setRequestHeader(name: string, value: string): void {
            this.#headers[name] = value;
        }

        getAllResponseHeaders(): string {
            return [...this.#responseHeaders].map(([name, value]) => `${name}: ${value}\r\n`).join('');
        }

        abort(): void {
            this.#controller.abort();
        }

        send(body: Blob): void {
            void this.#send(body);
        }

        async #send(body: Blob): Promise<void> {
            const { signal } = this.#controller;
            try {
                this.upload.onprogress?.({ loaded: Math.floor(body.size / 2) });
                // jsdom's Blob isn't one Node's Request reads, so the bytes go instead.
                const bytes = await readBlob(body);
                const response = await fetch(this.#url, { method: this.#method, headers: this.#headers, body: bytes, signal });
                this.upload.onprogress?.({ loaded: body.size });
                this.responseText = await response.text();
                this.status = response.status;
                this.#responseHeaders = response.headers;
            } catch {
                if (signal.aborted) this.onabort?.();
                else this.onerror?.();
                return;
            }
            this.onload?.();
        }
    }
    return FakeXhr as unknown as typeof XMLHttpRequest;
}

function readBlob(blob: Blob): Promise<ArrayBuffer> {
    if (typeof blob.arrayBuffer === 'function') return blob.arrayBuffer();
    return new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(reader.result as ArrayBuffer);
        reader.onerror = () => reject(reader.error);
        reader.readAsArrayBuffer(blob);
    });
}

function abortError(): DOMException {
    return new DOMException('The operation was aborted', 'AbortError');
}

function raceAbort<T>(promise: Promise<T>, signal: AbortSignal): Promise<T> {
    if (signal.aborted) return Promise.reject(abortError());
    return new Promise((resolve, reject) => {
        const onAbort = () => reject(abortError());
        signal.addEventListener('abort', onAbort, { once: true });
        promise.then(
            (value) => {
                signal.removeEventListener('abort', onAbort);
                resolve(value);
            },
            (error: unknown) => {
                signal.removeEventListener('abort', onAbort);
                reject(error);
            },
        );
    });
}

function withCors(response: Response): Response {
    const headers = new Headers(response.headers);
    headers.set('Access-Control-Allow-Origin', '*');
    headers.set('Access-Control-Allow-Headers', 'Authorization, Content-Type, Last-Event-ID');
    headers.set('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, OPTIONS');
    headers.set('Access-Control-Expose-Headers', 'Content-Disposition, Retry-After');
    return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}
