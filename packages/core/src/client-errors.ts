// Reports a client's unhandled errors to `POST /api/client-errors` (docs/api/README.md#client-errors). A report holds
// the client, its version, and the error's message and stack, scrubbed of URLs' queries, of URLs on other sites and of
// anything that looks like a token, because the API logs them as they are ([0010], [0011]). The reporter sends
// without credentials, never retries, and caps itself, so a crash loop can't flood the endpoint. It never throws.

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

export interface ScrubOptions {
    /**
     * The origins whose URLs are kept, without their query or fragment: the app's own, where its scripts are. A URL on
     * any other origin may be something the user sent, so it becomes `[url]`. Origins are compared exactly.
     */
    readonly allowedOrigins?: readonly string[];
}

// A URL with a scheme, up to the next space, backtick or angle bracket. Quotes, brackets and parentheses can be part
// of a path, so they belong to the URL, but those at its end are given back (see scrubUrl).
const absoluteUrl = /\b[a-z][a-z0-9+.-]*:\/\/[^\s`<>]+/gi;
// A scheme-relative URL, `//host/path`, which no stack frame has: always `[url]`. Not one inside a URL (`https://`)
// or a path (`a//b`).
const schemeRelativeUrl = /(?<![\w:/\\])\/\/[^\s`<>/][^\s`<>]*/g;
// What ends a URL in text rather than belongs to it: `(https://…/x.js:1:2)`, `"https://…"`, `https://…/a.`.
const urlEnd = new Set(')]}\'".,;!');
// A run of text that may hold a relative path with a query or a fragment (see scrubRelative). It matches whole runs
// between delimiters, so it can't backtrack.
// Quotes, parentheses and brackets belong to the run, as they can be part of a query: those at its end are given back.
const pathLike = /[^\s"`<>]+/g;
// A JSON Web Token: three base64url parts, the first of them a JSON object.
const jwt = /\beyJ[\w-]{4,}\.[\w-]{4,}\.[\w-]*/g;
// An Authorization header's value. Bearer and Basic in any case, as schemes are; Dev as Passel's clients send it, so
// that "dev server" in a message is left alone.
const authorization = /\b(Dev|[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])(\s+)[^\s"',;)]+/g;
// A secret-looking name and its value: `token=…`, `"password": "…"`, `api_key: …`, also as the last part of a longer
// name (`client_secret`, `code_verifier`), which `\b` would miss since `_` is a word character. A quoted value is taken whole,
// spaces, escaped quotes and escaped line breaks included, and one whose quote never closes to the end; an unquoted
// one up to a delimiter.
const namedSecret =
    /(?<![A-Za-z0-9])((?:access|refresh|id)_token|token|secret|password|passwd|session(?:id)?|sig|signature|auth|authorization|api[_-]?key|nonce|verifier|credentials?)(["']?\s*[:=]\s*)("(?:[^"\\]|\\[\s\S])*(?:"|\\?$)|'(?:[^'\\]|\\[\s\S])*(?:'|\\?$)|(?!(?:Bearer|Basic|Dev)\b)[^\s"'&,;)]+)/gi;
// A long opaque run with letters and digits, such as a token, a key or an item's id.
const opaqueRun = /[A-Za-z0-9_+=-]{20,}/g;
// A double-quoted string, across lines and past escaped quotes. V8 quotes the text it couldn't parse (`"hello" is not
// valid JSON`), which may be what the user sent; property names, which help, are in single quotes.
// One that never closes, as when the text was cut, is dropped to the end.
const doubleQuoted = /"(?:[^"\\]|\\[\s\S])*(?:"|\\?$)/g;
/** The message a JSON parse error is reported with: the engine's own quotes the text it couldn't parse. */
export const jsonParseMessage = 'The text is not valid JSON';
/** How much of a message or a stack is scrubbed: a few times the limit, so that scrubbing a huge one stays quick. */
const scrubbedLength = 8_000;

/**
 * Removes from an error's message or stack what a report may not carry: queries and fragments of URLs, URLs on other
 * origins, tokens and secrets, long opaque values, and double-quoted text. What is left says where the error was.
 */
export function scrub(text: string, options: ScrubOptions = {}): string {
    const allowed = new Set(options.allowedOrigins ?? []);
    return text
        .replace(absoluteUrl, (url) => scrubUrl(url, allowed))
        .replace(schemeRelativeUrl, (url) => '[url]' + url.slice(urlEndStart(url)))
        .replace(pathLike, scrubRelative)
        .replace(jwt, '[token]')
        .replace(authorization, '$1$2[token]')
        .replace(namedSecret, (_, name: string, separator: string, value: string) => {
            const quote = value[0] === '"' || value[0] === "'" ? value[0] : '';
            return `${name}${separator}${quote}[redacted]${quote}`;
        })
        .replace(opaqueRun, (run) => (/[0-9]/.test(run) && /[A-Za-z]/.test(run) ? '[id]' : run))
        .replace(doubleQuoted, '"…"');
}

/** A URL on an allowed origin without its query or fragment, or `[url]`, followed by the punctuation after it. */
function scrubUrl(match: string, allowed: ReadonlySet<string>): string {
    const end = urlEndStart(match);
    return scrubBareUrl(match.slice(0, end), allowed) + match.slice(end);
}

/** Where the punctuation that ends a URL in text starts. A scan from the end: a `[…]+$` regex is quadratic. */
function urlEndStart(match: string): number {
    let end = match.length;
    while (end > 0 && urlEnd.has(match[end - 1]!)) end--;
    return end;
}

function scrubBareUrl(url: string, allowed: ReadonlySet<string>): string {
    const tail = url.slice(positionStart(url));
    const bare = url.slice(0, url.length - tail.length);
    let origin: string;
    try {
        const parsed = new URL(bare);
        // A user name or a password is a credential, and the origin doesn't show it. A double quote is in no script's
        // URL, so one inside may be quoted text running on.
        if (parsed.username || parsed.password || bare.includes('"')) return '[url]';
        origin = parsed.origin;
    } catch {
        return '[url]';
    }
    // `new URL(...).origin` is "null" for schemes such as chrome-extension: in some engines, so compare by prefix too.
    const kept = [...allowed].some((o) => o !== 'null' && (origin === o || bare === o || bare.startsWith(`${o}/`)));
    if (!kept) return '[url]';
    const end = bare.search(/[?#]/);
    return (end < 0 ? bare : bare.slice(0, end)) + tail;
}

/**
 * Drops the query or the fragment of a relative path (`/items?private#agenda`), and one that holds a parameter on its
 * own (`#access_token=…`), keeping a stack frame's `:line:column`. A `?` that ends a sentence is left alone.
 */
function scrubRelative(run: string): string {
    const at = run.search(/[?#]/);
    if (at < 0) return run;
    if (!run.slice(0, at).includes('/') && !run.slice(at + 1).includes('=')) return run;
    // The whole query goes, up to the punctuation that closes the run, such as a stack frame's `)`.
    let end = run.length;
    while (end > at + 1 && urlEnd.has(run[end - 1]!)) end--;
    const core = run.slice(0, end);
    const position = positionStart(core);
    return run.slice(0, at) + (position > at ? core.slice(position) : '') + run.slice(end);
}

/** Where a stack frame's `:line` or `:line:column` at the end of a URL starts, or the URL's length. Linear. */
function positionStart(url: string): number {
    let start = url.length;
    for (let part = 0; part < 2; part++) {
        let i = start;
        while (i > 0 && url.charCodeAt(i - 1) >= 48 && url.charCodeAt(i - 1) <= 57) i--;
        if (i === start || i === 0 || url[i - 1] !== ':') break;
        start = i - 1;
    }
    return start;
}

/**
 * Cuts text to at most `max` UTF-16 code units without splitting a surrogate pair, after replacing any lone
 * surrogate: the API can't read one.
 */
export function truncate(text: string, max: number): string {
    const whole = text.toWellFormed();
    if (whole.length <= max) return whole;
    let end = max;
    const last = whole.charCodeAt(end - 1);
    if (last >= 0xd800 && last <= 0xdbff) end--;
    return whole.slice(0, end);
}

/** The message of an `ErrorEvent` without an `error`, which the browser wrote (such as "Script error."). */
class BrowserMessage {
    readonly text: string;

    constructor(text: string) {
        this.text = text;
    }
}

/**
 * Builds a report from anything thrown or rejected, scrubbed and cut to the contract's limits. The message is the
 * error's name and message, as a stack's first line has them; a value that isn't an error, a string included, gives
 * only its type, since it may be anything at all, even what the user wrote.
 */
export function buildReport(
    error: unknown,
    client: ClientKind,
    appVersion: string,
    options: ScrubOptions = {},
): ClientErrorReport {
    let message = describe(error);
    let stack: string | null = null;
    try {
        if (error instanceof Error && typeof error.stack === 'string' && error.stack.trim() !== '') stack = error.stack;
    } catch {
        // A getter that throws: no stack.
    }

    // A JSON parse error quotes what it couldn't parse, which may be what the user sent, in ways no pattern can be sure
    // to catch (embedded quotes, a snippet cut short). So it is reported with a message of its own, and a stack that
    // starts with the engine's message (V8's does) starts with that one instead.
    if (isJsonParseError(error)) {
        const generic = `SyntaxError: ${jsonParseMessage}`;
        if (stack !== null) stack = stack.startsWith(message) ? generic + stack.slice(message.length) : stripFirstLine(stack, message);
        message = generic;
    }

    message = truncate(scrub(message.slice(0, scrubbedLength), options).trim(), maxMessageLength);
    if (message.trim() === '') message = 'Error';
    stack = stack === null ? null : truncate(scrub(stack.slice(0, scrubbedLength), options), maxStackLength);
    return { client, appVersion: toAppVersion(appVersion), message, stack };
}

function isJsonParseError(error: unknown): boolean {
    try {
        return error instanceof SyntaxError && typeof error.message === 'string' && /JSON/i.test(error.message);
    } catch {
        return false;
    }
}

/** A stack that doesn't start with the message (Firefox's and Safari's are frames only) loses nothing. */
function stripFirstLine(stack: string, message: string): string {
    const firstLine = stack.split('\n', 1)[0]!;
    return firstLine.includes(message.slice(message.indexOf(': ') + 2)) ? stack.slice(firstLine.length + 1) : stack;
}

function describe(error: unknown): string {
    try {
        if (error instanceof Error) {
            const name = typeof error.name === 'string' && error.name ? error.name : 'Error';
            const text = typeof error.message === 'string' ? error.message : '';
            return text ? `${name}: ${text}` : name;
        }
        if (error instanceof BrowserMessage) return error.text;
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

export interface ClientErrorReporterOptions extends ScrubOptions {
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
            // Without `error`, as for a cross-origin script's "Script error.", only the message is known.
            void reporter.report(
                e.error ?? new BrowserMessage(typeof e.message === 'string' && e.message ? e.message : 'Script error'),
            );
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
