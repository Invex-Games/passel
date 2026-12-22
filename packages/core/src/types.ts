// The shapes in docs/api/openapi.yaml, and the parsing that keeps clients working when the API adds to them.

/** A note, as the API returns it. */
export interface Note {
    readonly kind: 'note';
    readonly id: string;
    /** UTC with millisecond precision, for display only: clients keep the API's order. */
    readonly createdAt: string;
    readonly text: string;
}

/** A link, as the API returns it. */
export interface Link {
    readonly kind: 'link';
    readonly id: string;
    readonly createdAt: string;
    readonly url: string;
    readonly title: string | null;
}

/** A file, as the API returns it. Its bytes are fetched apart, with `ApiClient.downloadFile`. */
export interface FileItem {
    readonly kind: 'file';
    readonly id: string;
    readonly createdAt: string;
    /** A name, not a path: at most 255 characters, with no `/`, `\` or control characters. */
    readonly name: string;
    /** In bytes; it may be 0. */
    readonly size: number;
    /** What the API told from the file's first bytes: for an icon, not to be relied on. */
    readonly mediaType: string;
}

/** An item: every kind this client knows. Items of other kinds are skipped where they are read. */
export type Item = Note | Link | FileItem;

/** One page of the feed, newest first. `nextCursor` is `null` on the last page. */
export interface ItemPage {
    readonly items: readonly Item[];
    readonly nextCursor: string | null;
}

/** The signed-in user. */
export interface User {
    readonly id: string;
    readonly name: string | null;
}

/** What to send: a note, a link with an optional title, or a file that was uploaded, with its name. */
export type SendItemRequest =
    | { readonly kind: 'note'; readonly text: string }
    | { readonly kind: 'link'; readonly url: string; readonly title?: string | null }
    | { readonly kind: 'file'; readonly uploadId: string; readonly name: string };

/** A finished upload, which waits an hour for a send to name it. */
export interface Upload {
    readonly id: string;
    readonly size: number;
    readonly mediaType: string;
}

/** An RFC 9457 problem, as ASP.NET Core writes it. Every property is optional. */
export interface Problem {
    readonly type?: string;
    readonly title?: string;
    readonly status?: number;
    readonly detail?: string;
    readonly traceId?: string;
    readonly errors?: Readonly<Record<string, readonly string[]>>;
}

function isRecord(value: unknown): value is Record<string, unknown> {
    return typeof value === 'object' && value !== null && !Array.isArray(value);
}

/**
 * Reads one item, or answers `undefined` for an item of a kind this client doesn't know, or one that isn't an
 * item at all. Unknown properties are ignored.
 */
export function parseItem(value: unknown): Item | undefined {
    if (!isRecord(value)) return undefined;
    const { kind, id, createdAt } = value;
    if (typeof id !== 'string' || typeof createdAt !== 'string' || Number.isNaN(Date.parse(createdAt))) return undefined;

    if (kind === 'note') {
        const { text } = value;
        return typeof text === 'string' ? { kind, id, createdAt, text } : undefined;
    }

    if (kind === 'link') {
        const { url, title } = value;
        if (typeof url !== 'string') return undefined;
        if (title !== null && title !== undefined && typeof title !== 'string') return undefined;
        return { kind, id, createdAt, url, title: title ?? null };
    }

    if (kind === 'file') {
        const { name, size, mediaType } = value;
        if (typeof name !== 'string' || !isSize(size) || typeof mediaType !== 'string') return undefined;
        return { kind, id, createdAt, name, size, mediaType };
    }

    return undefined;
}

const isSize = (value: unknown): value is number => typeof value === 'number' && Number.isFinite(value) && value >= 0;

/** Reads the answer to an upload. */
export function parseUpload(value: unknown): Upload {
    if (!isRecord(value) || typeof value.id !== 'string' || value.id === '' || !isSize(value.size) || typeof value.mediaType !== 'string')
        throw new TypeError('The response is not an upload');
    return { id: value.id, size: value.size, mediaType: value.mediaType };
}

/** Reads a page, skipping the items it can't read. */
export function parseItemPage(value: unknown): ItemPage {
    if (!isRecord(value) || !Array.isArray(value.items))
        throw new TypeError('The response is not a page of items');
    const { nextCursor } = value;
    if (nextCursor !== null && typeof nextCursor !== 'string')
        throw new TypeError('The page has no valid nextCursor');
    const items = value.items.map(parseItem).filter((item): item is Item => item !== undefined);
    return { items, nextCursor };
}

/** Reads the signed-in user. */
export function parseUser(value: unknown): User {
    if (!isRecord(value) || typeof value.id !== 'string')
        throw new TypeError('The response is not a user');
    const { name } = value;
    return { id: value.id, name: typeof name === 'string' ? name : null };
}

/** Reads a problem body; anything else answers `null`. */
export function parseProblem(value: unknown): Problem | null {
    return isRecord(value) ? (value as Problem) : null;
}

/**
 * Whether the text is empty or whitespace only. The API's test is .NET's `string.IsNullOrWhiteSpace`, so this is
 * only a hint for disabling a Send button: the API's answer decides.
 */
export function isBlank(text: string): boolean {
    return text.trim().length === 0;
}

/** Which client a device is. */
export type DeviceKind = 'android' | 'web' | 'extension';

const deviceKinds: readonly string[] = ['android', 'web', 'extension'] satisfies DeviceKind[];

/** One of the user's devices: one sign-in of one client, as `GET /api/devices` lists it. */
export interface Device {
    /** The public id to sign it out by: its session's, never its installation's. */
    readonly id: string;
    /** What the device calls itself, or `null` until it says. */
    readonly name: string | null;
    /** Which client it is, or `null` until it says, or when it is a kind this client doesn't know. */
    readonly kind: DeviceKind | null;
    readonly signedInAt: string;
    /** When it last signed in or refreshed its tokens: up to 15 minutes behind real use. */
    readonly lastSeenAt: string;
    /** Whether this is the caller's own device. */
    readonly current: boolean;
    /** Whether new items are pushed to it. */
    readonly push: boolean;
}

/** What a device says about itself, with `PUT /api/devices/current`. */
export interface DeviceDescription {
    /** 1 to 64 characters, with no control characters. */
    readonly name: string;
    readonly kind: DeviceKind;
}

const isTimestamp = (value: unknown): value is string => typeof value === 'string' && !Number.isNaN(Date.parse(value));

/**
 * Reads one device, or `undefined` for one that isn't a device at all. Unlike an item of an unknown kind, a device
 * with an unknown `kind` or name is kept, with `null` there, so that it can still be seen and signed out.
 */
export function parseDevice(value: unknown): Device | undefined {
    if (!isRecord(value)) return undefined;
    const { id, name, kind, signedInAt, lastSeenAt, current, push } = value;
    if (typeof id !== 'string' || id === '' || !isTimestamp(signedInAt) || !isTimestamp(lastSeenAt)) return undefined;
    return {
        id,
        name: typeof name === 'string' && name.trim() !== '' ? name : null,
        kind: typeof kind === 'string' && deviceKinds.includes(kind) ? (kind as DeviceKind) : null,
        signedInAt,
        lastSeenAt,
        current: current === true,
        push: push === true,
    };
}

/** Reads the device list, in the API's order (most recently seen first), skipping entries that aren't devices. */
export function parseDeviceList(value: unknown): Device[] {
    if (!isRecord(value) || !Array.isArray(value.devices)) throw new TypeError('The response is not a list of devices');
    return value.devices.map(parseDevice).filter((device): device is Device => device !== undefined);
}

/** Passel's tokens, as `POST /api/auth/google` and `POST /api/auth/refresh` answer them. */
export interface Tokens {
    readonly accessToken: string;
    /** Seconds the access token has from the response. */
    readonly expiresIn: number;
    readonly refreshToken: string;
    readonly user: User;
}

/** Reads a token response. */
export function parseTokens(value: unknown): Tokens {
    if (
        !isRecord(value) ||
        typeof value.accessToken !== 'string' ||
        value.accessToken === '' ||
        typeof value.refreshToken !== 'string' ||
        value.refreshToken === '' ||
        typeof value.expiresIn !== 'number' ||
        !Number.isFinite(value.expiresIn)
    )
        throw new TypeError('The response is not a set of tokens');
    return {
        accessToken: value.accessToken,
        expiresIn: value.expiresIn,
        refreshToken: value.refreshToken,
        user: parseUser(value.user),
    };
}
