// Reports a client's unhandled errors to `POST /api/client-errors` (docs/api/README.md#client-errors). A report holds
// the client, its version, the error's type and its stack frames, and nothing of the error's own message, which may
// quote what the user sent, because the API logs a report as it is ([0010], [0011]). The reporter sends without
// credentials, never retries, and caps itself, so a crash loop can't flood the endpoint. It never throws.

/** The clients that report, as the contract names them. */
export type ClientKind = 'web' | 'extension' | 'android';

/** The body of `POST /api/client-errors`: these four properties and no others. */
export interface ClientErrorReport {
    readonly client: ClientKind;
    readonly appVersion: string;
    readonly message: string;
    readonly stack: string | null;
}

/** The contract's limits, in UTF-16 code units. */
export const maxMessageLength = 500;
export const maxStackLength = 2_000;

/** The version a report carries when the app's own doesn't fit the contract. */
export const fallbackAppVersion = '0.0.0';

const appVersionPattern = /^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$/;

/**
 * The app's version as the contract takes it: 1 to 32 letters, digits and `.` `+` `_` `-`, starting with a letter or
 * digit. A longer one is cut (a build's version can be up to 64 characters), and one that still doesn't fit is
 * `0.0.0`, so a report is never refused for its version.
 */
export function toAppVersion(version: string | undefined | null): string {
    const cut = (version ?? '').trim().slice(0, 32);
    return appVersionPattern.test(cut) ? cut : fallbackAppVersion;
}

export interface ReportOptions {
    /**
     * The origins whose script URLs a stack frame keeps, without their query or fragment: the app's own. A frame on any
     * other origin shows `[url]`. Origins are compared exactly.
     */
    readonly allowedOrigins?: readonly string[];
}

/** The most stack frames a report carries. */
export const maxFrames = 30;

/** How much of a stack is read: a few times the limit, so that a huge one stays quick. */
const readStackLength = 16_000;

/** A function name as code writes it, V8's `async` and `new` and `Object.<anonymous>` included. */
// No spaces but after those two words, so a line of a message such as `my note@https://…` is not taken for a name.
const functionName = /^(?:(?:async|new) )?[\w$.<>[\]/-]{1,100}$/;
/** An error's name as code sets it: `TypeError`, `ApiError`. */
const errorName = /^[A-Za-z_$][\w$]{0,63}$/;

/**
 * The frames of a stack, one per line as `    at fn (url:line:column)`, and nothing else: no message, and no
 * text but function names, script URLs and positions. V8's `at fn (url:1:2)` and `at url:1:2` and Firefox's and
 * Safari's `fn@url:1:2` are read; any other line, such as the message V8 puts first, is dropped. At most 30 whole frames, and
 * no more than fit the contract's 2,000 characters. A script URL keeps
 * only its origin and path, and only on an allowed origin; any other is `[url]`. Null when no line is a frame.
 */
export function stackFrames(stack: string, options: ReportOptions = {}): string | null {
    const allowed = new Set(options.allowedOrigins ?? []);
    const frames: string[] = [];
    // Whole frames only, as many as fit the contract's limit, rather than one cut short.
    let length = 0;
    for (const raw of stack.slice(0, readStackLength).split('\n')) {
        if (frames.length >= maxFrames) break;
        const frame = parseFrame(raw.trim());
        if (frame === null) continue;
        const location = scrubLocation(frame.location, allowed);
        const line = truncate(frame.name ? `    at ${frame.name} (${location})` : `    at ${location}`, maxStackLength);
        length += line.length + (frames.length > 0 ? 1 : 0);
        if (length > maxStackLength) break;
        frames.push(line);
    }
    return frames.length > 0 ? frames.join('\n') : null;
}

function parseFrame(line: string): { name: string; location: string } | null {
    if (line.startsWith('at ')) {
        const rest = line.slice(3);
        // The first ` (`: a name has none, and an `eval` frame's location holds more.
        const open = rest.indexOf(' (');
        if (open >= 0 && rest.endsWith(')')) return { name: cleanName(rest.slice(0, open)), location: rest.slice(open + 2, -1) };
        return { name: '', location: rest };
    }
    const at = line.indexOf('@');
    if (at < 0) return null;
    return { name: cleanName(line.slice(0, at)), location: line.slice(at + 1) };
}

function cleanName(name: string): string {
    const trimmed = name.trim();
    if (trimmed === '') return '';
    return functionName.test(trimmed) ? trimmed : '?';
}

/** A frame's `url:line:column`, as origin and path on an allowed origin, or `[url]`; `native` and the like as they are. */
function scrubLocation(location: string, allowed: ReadonlySet<string>): string {
    if (location === 'native' || location === '<anonymous>' || location === '[native code]') return location;
    const start = positionStart(location);
    const position = location.slice(start);
    const bare = location.slice(0, start);
    let url: URL;
    try {
        url = new URL(bare);
    } catch {
        return '[url]' + position;
    }
    if (url.username || url.password) return '[url]' + position;
    // `new URL(...).origin` is "null" for schemes such as chrome-extension: in some engines, so compare by prefix too.
    const origin = url.origin;
    const kept = [...allowed].some((o) => o !== 'null' && (origin === o || bare === o || bare.startsWith(`${o}/`)));
    if (!kept) return '[url]' + position;
    const cut = bare.search(/[?#]/);
    return (cut < 0 ? bare : bare.slice(0, cut)) + position;
}

/** Where a frame's `:line` or `:line:column` at the end of a location starts, or its length. Linear. */
function positionStart(location: string): number {
    let start = location.length;
    for (let part = 0; part < 2; part++) {
        let i = start;
        while (i > 0 && location.charCodeAt(i - 1) >= 48 && location.charCodeAt(i - 1) <= 57) i--;
        if (i === start || i === 0 || location[i - 1] !== ':') break;
        start = i - 1;
    }
    return start;
}

/**
 * Cuts text to at most `max` UTF-16 code units without splitting a surrogate pair, after replacing any lone
 * surrogate: the API can't read one.
 */
export function truncate(text: string, max: number): string {
    const whole = typeof text.toWellFormed === 'function' ? text.toWellFormed() : text;
    if (whole.length <= max) return whole;
    let end = max;
    const last = whole.charCodeAt(end - 1);
    if (last >= 0xd800 && last <= 0xdbff) end--;
    return whole.slice(0, end);
}

/** An `ErrorEvent` without an `error`, as for a cross-origin script's "Script error.". */
class ScriptError {}

/**
 * Builds a report from anything thrown or rejected. The message is only the error's type, such as `TypeError`, and
 * the stack only its frames: an error's own message, and anything else a value holds, may quote what the user sent,
 * and no scrubbing of free text can be sure to catch it ([0010]). A value that isn't an error gives only its type.
 */
export function buildReport(
    error: unknown,
    client: ClientKind,
    appVersion: string,
    options: ReportOptions = {},
): ClientErrorReport {
    let stack: string | null = null;
    try {
        if (error instanceof Error && typeof error.stack === 'string') stack = stackFrames(withoutHeader(error), options);
    } catch {
        // A getter that throws: no stack.
    }
    return {
        client,
        appVersion: toAppVersion(appVersion),
        message: truncate(describe(error), maxMessageLength),
        stack: stack === null ? null : truncate(stack, maxStackLength),
    };
}

/**
 * The stack without the message V8 puts before the frames, `Name: message`, which may run over several lines, some of
 * them shaped like frames. Firefox's and Safari's stacks have no header, and are left as they are.
 */
function withoutHeader(error: Error): string {
    const stack = error.stack!;
    const header = error.message ? `${error.name}: ${error.message}` : String(error.name);
    if (stack.startsWith(header)) return stack.slice(header.length);
    // A message can't be found in the stack (a name or message changed after it was made): skip lines until one is a
    // V8 frame, if the stack has any. Only as much as stackFrames reads, so that a huge stack stays quick.
    const lines = stack.slice(0, readStackLength).split('\n');
    const first = lines.findIndex((line) => line.trimStart().startsWith('at '));
    return first > 0 ? lines.slice(first).join('\n') : stack;
}

function describe(error: unknown): string {
    try {
        if (error instanceof Error) return typeof error.name === 'string' && errorName.test(error.name) ? error.name : 'Error';
        if (error instanceof ScriptError) return 'Script error';
        if (typeof error === 'string') return 'Rejected with a string';
        if (error === null) return 'Rejected with null';
        if (error === undefined) return 'Rejected with undefined';
        return `Rejected with a value of type ${typeof error}`;
    } catch {
        return 'Error';
    }
}

/** A clock in ms, for tests. */
export type Clock = () => number;

export interface ClientErrorReporterOptions extends ReportOptions {
    readonly client: ClientKind;
    /** The app's version; cut or replaced to fit the contract (see `toAppVersion`). */
    readonly appVersion: string;
    /**
     * The API's origin, such as `https://passel.link`, with no trailing `/api`. Empty (the default) posts to the
     * relative `/api/client-errors`, as the web app does.
     */
    readonly baseUrl?: string;
    /** The `fetch` to call. Defaults to the global one. */
    readonly fetch?: typeof globalThis.fetch;
    readonly now?: Clock;
    /** The most reports sent in any minute. Well under the API's 10 a minute from one address. */
    readonly maxPerMinute?: number;
    /** How many different errors it remembers so as not to send them again. */
    readonly rememberedErrors?: number;
}

/** Why a report wasn't sent, or `sent`. For tests and the stub; the app ignores it. */
export type ReportOutcome = 'sent' | 'skipped' | 'duplicate' | 'capped' | 'paused' | 'refused' | 'failed';

const minuteMs = 60_000;

/**
 * Sends error reports, at most a few a minute, each different error once. It drops a report the API refuses, with a
 * 400 or a 429, and one that gets no answer: it never queues or retries. After a 429 it sends nothing until
 * `Retry-After` has passed. Nothing it does throws or rejects.
 */
export class ClientErrorReporter {
    readonly endpoint: string;
    readonly #options: ClientErrorReporterOptions;
    readonly #fetch: typeof globalThis.fetch;
    readonly #now: Clock;
    readonly #maxPerMinute: number;
    readonly #remembered: number;
    readonly #seen = new Set<string>();
    readonly #sentAt: number[] = [];
    #pausedUntil = 0;

    constructor(options: ClientErrorReporterOptions) {
        this.#options = options;
        let base = options.baseUrl ?? '';
        while (base.endsWith('/')) base = base.slice(0, -1);
        this.endpoint = `${base}/api/client-errors`;
        const f = options.fetch ?? globalThis.fetch;
        // Called unbound, the browser's fetch throws "Illegal invocation".
        this.#fetch = (input, init) => f(input, init);
        this.#now = options.now ?? Date.now;
        this.#maxPerMinute = options.maxPerMinute ?? 3;
        this.#remembered = options.rememberedErrors ?? 50;
    }

    /** Reports an error, unless it was reported already, the cap is reached or the API asked for a pause. */
    async report(error: unknown): Promise<ReportOutcome> {
        try {
            if (isIgnored(error)) return 'skipped';
            const { client, appVersion } = this.#options;
            const report = buildReport(error, client, appVersion, this.#options);
            return await this.#send(report);
        } catch {
            return 'failed';
        }
    }

    async #send(report: ClientErrorReport): Promise<ReportOutcome> {
        const key = `${report.message}\n${report.stack ?? ''}`;
        if (this.#seen.has(key)) return 'duplicate';

        const now = this.#now();
        if (now < this.#pausedUntil) return 'paused';
        while (this.#sentAt.length > 0 && now - this.#sentAt[0]! >= minuteMs) this.#sentAt.shift();
        if (this.#sentAt.length >= this.#maxPerMinute) return 'capped';

        this.#remember(key);
        this.#sentAt.push(now);

        let response: Response;
        try {
            response = await this.#fetch(this.endpoint, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(report),
                credentials: 'omit',
                cache: 'no-store',
                // Lets a report of an error during unload still go.
                keepalive: true,
            });
        } catch {
            return 'failed';
        }
        await response.body?.cancel().catch(() => {});

        if (response.ok) return 'sent';
        if (response.status === 429) this.#pausedUntil = this.#now() + retryAfterMs(response.headers.get('Retry-After'));
        return 'refused';
    }

    #remember(key: string): void {
        this.#seen.add(key);
        if (this.#seen.size > this.#remembered) this.#seen.delete(this.#seen.values().next().value!);
    }
}

/** A cancelled request isn't an error worth reporting. */
function isIgnored(error: unknown): boolean {
    try {
        return (error instanceof Error || error instanceof DOMException) && error.name === 'AbortError';
    } catch {
        return false;
    }
}

/** `Retry-After` in ms: delay seconds or an HTTP date. A minute when it is missing or can't be read. */
export function retryAfterMs(value: string | null, now: number = Date.now()): number {
    if (value === null) return minuteMs;
    const trimmed = value.trim();
    if (/^\d+$/.test(trimmed)) return Number(trimmed) * 1000;
    const date = Date.parse(trimmed);
    return Number.isNaN(date) ? minuteMs : Math.max(0, date - now);
}

/** The events a page or a service worker raises for an unhandled error. */
export interface ErrorEventTarget {
    addEventListener(type: 'error' | 'unhandledrejection', listener: (event: Event) => void): void;
    removeEventListener(type: 'error' | 'unhandledrejection', listener: (event: Event) => void): void;
}

/**
 * Reports a page's or a service worker's unhandled errors and rejections: `window` in a page, `self` in a service
 * worker. Answers a function that stops it.
 */
export function installErrorReporting(target: ErrorEventTarget, reporter: ClientErrorReporter): () => void {
    const onError = (event: Event) => {
        try {
            const e = event as ErrorEvent;
            // Without `error`, as for a cross-origin script's "Script error.", nothing is known but that it happened.
            void reporter.report(e.error ?? new ScriptError());
        } catch {
            // Never throws into the app.
        }
    };
    const onRejection = (event: Event) => {
        try {
            void reporter.report((event as PromiseRejectionEvent).reason);
        } catch {
            // Never throws into the app.
        }
    };
    target.addEventListener('error', onError);
    target.addEventListener('unhandledrejection', onRejection);
    return () => {
        target.removeEventListener('error', onError);
        target.removeEventListener('unhandledrejection', onRejection);
    };
}
