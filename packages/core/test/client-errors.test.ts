import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import {
    buildReport,
    ClientErrorReporter,
    installErrorReporting,
    retryAfterMs,
    scrub,
    toAppVersion,
    truncate,
    type ClientErrorReport,
    type ClientErrorReporterOptions,
} from '../src/client-errors.ts';
import { FakePassel, type FakePasselOptions } from '../testing/fake-server.ts';
import { origin } from './helpers.ts';

const fixtures = new URL('../../../docs/api/fixtures/client-errors/', import.meta.url);
const fixture = <T>(name: string): T => JSON.parse(readFileSync(new URL(name, fixtures), 'utf8')) as T;

interface RejectedCase {
    readonly name: string;
    readonly body?: unknown;
    readonly rawBody?: string;
    readonly contentType?: string | null;
    readonly status: number;
    readonly errors?: string[];
}

const accepted = ['web.json', 'extension.json', 'android.json'].map((name) => [name, fixture<ClientErrorReport>(name)] as const);
const rejected = fixture<{ cases: RejectedCase[] }>('rejected.json').cases;

const site = 'https://passel.link';

function post(fake: FakePassel, body: BodyInit | null, contentType: string | null = 'application/json', headers: Record<string, string> = {}) {
    const h = new Headers(headers);
    if (contentType !== null) h.set('Content-Type', contentType);
    return fake.fetch(`${origin}/api/client-errors`, { method: 'POST', headers: h, body });
}

/** A reporter of a fake API, with a clock the test moves. */
function setup(options: Partial<ClientErrorReporterOptions> = {}, fakeOptions: FakePasselOptions = {}) {
    const fake = new FakePassel(fakeOptions);
    const clock = { now: 0 };
    const reporter = new ClientErrorReporter({
        client: 'web',
        appVersion: '1.4.0',
        baseUrl: origin,
        fetch: fake.fetch,
        now: () => clock.now,
        allowedOrigins: [site],
        ...options,
    });
    return { fake, clock, reporter };
}

describe('the stub API', () => {
    it.each(accepted)('takes %s with a 204 and no credentials', async (_, report) => {
        const fake = new FakePassel();
        const response = await post(fake, JSON.stringify(report));
        expect(response.status).toBe(204);
        expect(await response.text()).toBe('');
        expect(fake.clientErrors).toEqual([report]);
    });

    it('ignores an Authorization header, and makes no user', async () => {
        const fake = new FakePassel();
        const response = await post(fake, JSON.stringify(accepted[0]![1]), 'application/json', { Authorization: 'Dev someone' });
        expect(response.status).toBe(204);
        expect(fake.items('someone')).toEqual([]);
    });

    it.each(rejected.map((c) => [c.name, c] as const))('refuses %s', async (_, c) => {
        const fake = new FakePassel();
        // A byte body, so that fetch adds no Content-Type of its own.
        const raw = new TextEncoder().encode(c.rawBody ?? JSON.stringify(c.body));
        const response = await post(fake, raw, c.contentType === undefined ? 'application/json' : c.contentType);
        expect(response.status).toBe(c.status);
        if (c.errors) {
            const problem = (await response.json()) as { errors: Record<string, string[]> };
            expect(Object.keys(problem.errors).sort()).toEqual([...c.errors].sort());
        }
        expect(fake.clientErrors).toEqual([]);
    });

    it('refuses a message or a stack over its limit, and takes one at it', async () => {
        const fake = new FakePassel();
        const base = { client: 'web', appVersion: '1.4.0' };
        expect((await post(fake, JSON.stringify({ ...base, message: 'x'.repeat(501) }))).status).toBe(400);
        expect((await post(fake, JSON.stringify({ ...base, message: 'x', stack: 'y'.repeat(2001) }))).status).toBe(400);
        expect((await post(fake, JSON.stringify({ ...base, message: 'x'.repeat(500), stack: 'y'.repeat(2000) }))).status).toBe(204);
    });

    it('refuses a charset other than utf-8 wherever it is among the parameters', async () => {
        const fake = new FakePassel();
        const body = JSON.stringify(accepted[0]![1]);
        expect((await post(fake, body, 'application/json; profile=test; charset=iso-8859-1')).status).toBe(415);
        expect((await post(fake, body, 'application/json; profile=test; charset="UTF-8"')).status).toBe(204);
        expect((await post(fake, body, 'application/json; charset=utf-8')).status).toBe(204);
    });

    it('answers 429 with Retry-After past its limit', async () => {
        const fake = new FakePassel({ clientErrorsPerMinute: 1 });
        const body = JSON.stringify(accepted[0]![1]);
        expect((await post(fake, body)).status).toBe(204);
        const response = await post(fake, body);
        expect(response.status).toBe(429);
        expect(Number(response.headers.get('Retry-After'))).toBeGreaterThan(0);
    });
});

describe('the reporter', () => {
    it('sends the four properties, without credentials, to the endpoint', async () => {
        const { fake, reporter } = setup();
        let seen: Request | undefined;
        fake.intercept = (request) => {
            seen = request;
            return undefined;
        };
        const error = new TypeError("Cannot read properties of undefined (reading 'kind')");
        error.stack = `TypeError: Cannot read properties of undefined (reading 'kind')\n    at renderItem (${site}/_app/immutable/chunks/feed.Bq3x.js:1:2045)`;

        expect(await reporter.report(error)).toBe('sent');
        expect(fake.clientErrors).toEqual([
            { client: 'web', appVersion: '1.4.0', message: "TypeError: Cannot read properties of undefined (reading 'kind')", stack: error.stack },
        ]);
        expect(seen!.url).toBe(`${origin}/api/client-errors`);
        expect(seen!.method).toBe('POST');
        expect(seen!.credentials).toBe('omit');
        expect(seen!.headers.get('Authorization')).toBeNull();
        expect(seen!.headers.get('Content-Type')).toBe('application/json');
    });

    it('posts to the relative path with no base URL', () => {
        expect(new ClientErrorReporter({ client: 'web', appVersion: '1' }).endpoint).toBe('/api/client-errors');
        expect(new ClientErrorReporter({ client: 'web', appVersion: '1', baseUrl: `${site}//` }).endpoint).toBe(`${site}/api/client-errors`);
    });

    it.each(accepted)('builds %s unchanged from the same error', (_, report) => {
        const error = new Error();
        const colon = report.message.indexOf(': ');
        error.name = report.message.slice(0, colon);
        error.message = report.message.slice(colon + 2);
        if (report.stack === null) delete (error as { stack?: string }).stack;
        else error.stack = report.stack;
        expect(buildReport(error, report.client, report.appVersion, { allowedOrigins: [site] })).toEqual(report);
    });

    it('cuts the message to 500 and the stack to 2,000, which the API takes', async () => {
        const { fake, reporter } = setup();
        const error = new Error('m'.repeat(600));
        error.stack = 's'.repeat(3000);
        expect(await reporter.report(error)).toBe('sent');
        expect(fake.clientErrors[0]!.message).toHaveLength(500);
        expect(fake.clientErrors[0]!.stack).toHaveLength(2000);
    });

    it('gives a value that is not an error only its type', () => {
        expect(buildReport({ text: 'my secret note' }, 'web', '1').message).toBe('Rejected with a value of type object');
        expect(buildReport(undefined, 'web', '1')).toMatchObject({ message: 'Rejected with undefined', stack: null });
        expect(buildReport(null, 'web', '1').message).toBe('Rejected with null');
        expect(buildReport('my private meeting note', 'web', '1').message).toBe('Rejected with a string');
        expect(buildReport(new Error(''), 'web', '1').message).toBe('Error');
        expect(buildReport('   ', 'web', '1').message).toBe('Rejected with a string');
    });

    it('drops a report the API refuses with a 400, and sends the next', async () => {
        const { fake, reporter } = setup();
        let calls = 0;
        fake.intercept = () => (calls++ === 0 ? new Response(null, { status: 400 }) : undefined);
        expect(await reporter.report(new Error('one'))).toBe('refused');
        expect(await reporter.report(new Error('two'))).toBe('sent');
        expect(calls).toBe(2);
        expect(fake.clientErrors.map((r) => r.message)).toEqual(['Error: two']);
    });

    it('drops a report that gets a 429, and sends nothing until Retry-After has passed', async () => {
        const { fake, clock, reporter } = setup();
        let calls = 0;
        fake.intercept = () => (calls++ === 0 ? new Response(null, { status: 429, headers: { 'Retry-After': '30' } }) : undefined);
        expect(await reporter.report(new Error('one'))).toBe('refused');
        clock.now = 29_999;
        expect(await reporter.report(new Error('two'))).toBe('paused');
        expect(calls).toBe(1);
        clock.now = 30_000;
        expect(await reporter.report(new Error('three'))).toBe('sent');
        expect(fake.clientErrors.map((r) => r.message)).toEqual(['Error: three']);
    });

    it('sends each different error once', async () => {
        const { fake, reporter } = setup({ maxPerMinute: 100 });
        const make = () => {
            const e = new Error('again');
            e.stack = 'Error: again\n    at loop';
            return e;
        };
        expect(await reporter.report(make())).toBe('sent');
        expect(await reporter.report(make())).toBe('duplicate');
        expect(await reporter.report(new Error('other'))).toBe('sent');
        expect(fake.clientErrors).toHaveLength(2);
    });

    it('sends at most a few a minute, so a crash loop cannot flood the endpoint', async () => {
        const { fake, clock, reporter } = setup({ maxPerMinute: 3 });
        const outcomes = [];
        for (let i = 0; i < 10; i++) outcomes.push(await reporter.report(new Error(`loop ${i}`)));
        expect(outcomes.filter((o) => o === 'sent')).toHaveLength(3);
        expect(outcomes.slice(3).every((o) => o === 'capped')).toBe(true);
        clock.now = 60_000;
        expect(await reporter.report(new Error('later'))).toBe('sent');
        expect(fake.clientErrors).toHaveLength(4);
    });

    it('never throws or rejects', async () => {
        const failing = new ClientErrorReporter({
            client: 'web',
            appVersion: '1',
            fetch: () => {
                throw new Error('fetch failed');
            },
        });
        expect(await failing.report(new Error('x'))).toBe('failed');

        const rejecting = new ClientErrorReporter({ client: 'web', appVersion: '1', fetch: () => Promise.reject(new TypeError('Failed to fetch')) });
        expect(await rejecting.report(new Error('x'))).toBe('failed');

        const hostile = new Error('x');
        Object.defineProperty(hostile, 'message', {
            get() {
                throw new Error('getter');
            },
        });
        const { reporter } = setup();
        await expect(reporter.report(hostile)).resolves.toBeTypeOf('string');
    });

    it('skips an aborted request', async () => {
        const { fake, reporter } = setup();
        expect(await reporter.report(new DOMException('The operation was aborted', 'AbortError'))).toBe('skipped');
        expect(fake.requests).toEqual([]);
    });

    it('replaces an app version that the API would refuse', () => {
        expect(toAppVersion('1.4.0+12')).toBe('1.4.0+12');
        expect(toAppVersion('1.4.0-alpha.12.' + 'x'.repeat(50))).toHaveLength(32);
        expect(toAppVersion('')).toBe('0.0.0');
        expect(toAppVersion('1.4 beta')).toBe('0.0.0');
        expect(toAppVersion(undefined)).toBe('0.0.0');
        expect(buildReport(new Error('x'), 'web', '-bad').appVersion).toBe('0.0.0');
    });

    it('parses Retry-After as seconds or a date', () => {
        expect(retryAfterMs('5')).toBe(5000);
        expect(retryAfterMs(null)).toBe(60_000);
        expect(retryAfterMs('soon')).toBe(60_000);
        expect(retryAfterMs('Thu, 01 Jan 1970 00:00:10 GMT', 0)).toBe(10_000);
    });
});

describe('installErrorReporting', () => {
    it('reports unhandled errors and rejections, until it is stopped', async () => {
        const { fake, reporter } = setup({ maxPerMinute: 100 });
        const target = new EventTarget();
        const stop = installErrorReporting(target, reporter);

        target.dispatchEvent(Object.assign(new Event('error'), { error: new Error('thrown'), message: 'Uncaught Error: thrown' }));
        target.dispatchEvent(Object.assign(new Event('error'), { error: null, message: 'Script error.' }));
        target.dispatchEvent(Object.assign(new Event('unhandledrejection'), { reason: new TypeError('rejected') }));
        target.dispatchEvent(Object.assign(new Event('error'), { error: 'my note', message: 'Uncaught my note' }));
        await new Promise((resolve) => setTimeout(resolve, 0));
        expect(fake.clientErrors.map((r) => r.message)).toEqual(['Error: thrown', 'Script error.', 'TypeError: rejected', 'Rejected with a string']);

        stop();
        target.dispatchEvent(Object.assign(new Event('error'), { error: new Error('after') }));
        await new Promise((resolve) => setTimeout(resolve, 0));
        expect(fake.clientErrors).toHaveLength(4);
    });
});

describe('scrub', () => {
    const scrubbed = (text: string) => scrub(text, { allowedOrigins: [site, 'chrome-extension://eianfkdfjnjfaampejhlkkhmepenfban'] });

    it('drops the query and the fragment of the app own URLs, keeping the line and column', () => {
        expect(scrubbed(`at f (${site}/_app/chunk.js?v=2&token=abc:1:2045)`)).toBe(`at f (${site}/_app/chunk.js:1:2045)`);
        expect(scrubbed(`Failed to load ${site}/items?cursor=c42#frag`)).toBe(`Failed to load ${site}/items`);
        expect(scrubbed(`(${site}/a(b).js?q='x':1:2).`)).toBe(`(${site}/a(b).js:1:2).`);
        expect(scrubbed(`${site}/#access_token=xyz`)).toBe(`${site}/`);
        expect(scrubbed('at chrome-extension://eianfkdfjnjfaampejhlkkhmepenfban/popup.html?x=1:3:4')).toBe(
            'at chrome-extension://eianfkdfjnjfaampejhlkkhmepenfban/popup.html:3:4',
        );
    });

    it('replaces URLs on other origins, which may be what the user sent', () => {
        expect(scrubbed('Failed to fetch https://example.com/private/plan.pdf')).toBe('Failed to fetch [url]');
        expect(scrubbed('https://passel.link.evil.test/x')).toBe('[url]');
        expect(scrubbed(`at f (https://alice:hunter2@passel.link/app.js:1:2)`)).toBe('at f ([url])');
        expect(scrubbed('Failed https://example.com/"draft"/private/plans.pdf now')).toBe('Failed [url] now');
        expect(scrubbed(`"${site}/a.js" and "${site}/"x"/y"`)).toBe(`"…" and "…"`);
        expect(scrubbed('Failed to load //alice:hunter2@example.com/private/plan.pdf.')).toBe('Failed to load [url].');
        expect(scrubbed(`at f (${site}/a//b.js:1:2) // x`)).toBe(`at f (${site}/a//b.js:1:2) // x`);
        const relative = buildReport(new Error('Failed to load //alice:hunter2@example.com/private/plan.pdf'), 'web', '1');
        expect(relative.message).toBe('Error: Failed to load [url]');
        expect(relative.stack).not.toContain('hunter2');
        expect(scrub('http://localhost:5173/src/app.ts:3:1')).toBe('[url]');
        expect(scrubbed("Failed: https://example.com/plans/bob's-surprise(party)[1].pdf, sorry")).toBe('Failed: [url], sorry');
        expect(scrubbed("at x ('https://example.com/it's(mine)')")).toBe("at x ('[url])')");
    });

    it('scrubs long runs of punctuation and digits in linear time', () => {
        const started = performance.now();
        scrub(`https://example.com/${'!'.repeat(50_000)}x ${site}/a${':1'.repeat(50_000)}x`);
        buildReport(new Error('!'.repeat(1_000_000)), 'web', '1');
        expect(performance.now() - started).toBeLessThan(1000);
    });

    it('drops a query after a relative path', () => {
        expect(scrubbed('GET /api/items?cursor=c42&limit=50 failed')).toBe('GET /api/items failed');
        expect(scrubbed('/callback#id_token=abc.def')).toBe('/callback');
        expect(scrubbed('Failed GET /items?private-meeting#agenda')).toBe('Failed GET /items');
        expect(scrubbed('at /x.js?private:1:2')).toBe('at /x.js:1:2');
        expect(scrubbed('Really? Is it #1?')).toBe('Really? Is it #1?');
        expect(scrubbed('GET /items?note=private(meeting) failed')).toBe('GET /items) failed');
        expect(scrubbed("/items?note=alice's-private-plan")).toBe('/items');
        expect(scrubbed('see /items?note=[private]{x}.')).toBe('see /items}.');
        expect(scrubbed('at f (/x.js?v=1:1:2)')).toBe('at f (/x.js:1:2)');
        expect(scrubbed("(reading 'kind')")).toBe("(reading 'kind')");
    });

    it('redacts tokens and secrets', () => {
        expect(scrubbed('eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl')).toBe('[token]');
        expect(scrubbed('Authorization: Bearer abc.def-ghi')).toBe('Authorization: Bearer [token]');
        expect(scrubbed('header Dev someone refused')).toBe('header Dev [token] refused');
        expect(scrubbed('token=abc123 password: hunter2')).toBe('token=[redacted] password: [redacted]');
        expect(scrubbed("{'api_key': 'k-1'}")).toBe("{'api_key': '[redacted]'}");
        expect(scrubbed("password: 'correct horse battery staple' then")).toBe("password: '[redacted]' then");
        expect(scrubbed('"password": "correct \\"horse\\" staple", x')).toBe('"…": "…", x');
        expect(scrub('password = "correct horse battery staple"')).toBe('password = "…"');
        expect(scrubbed("secret: 'never closed")).toBe("secret: '[redacted]'");
        expect(scrubbed('Authorization: bearer abc.def')).toBe('Authorization: bearer [token]');
        expect(scrubbed('BASIC dXNlcjpwYXNz')).toBe('BASIC [token]');
        expect(scrubbed('the dev server stopped')).toBe('the dev server stopped');
        expect(scrubbed('password=[hunter2] token=[private-value]')).toBe('password=[redacted] token=[redacted]');
        expect(scrubbed("client_secret: 'correct horse battery staple'")).toBe("client_secret: '[redacted]'");
        expect(scrubbed('code_verifier=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ')).toBe('code_verifier=[redacted]');
        expect(scrubbed('x-api-key: k1 user-credentials=c2')).toBe('x-api-key: [redacted] user-credentials=[redacted]');
        expect(scrubbed("password: 'correct\\\nhorse battery' then")).toBe("password: '[redacted]' then");
        expect(scrubbed("password: 'cut short\\")).toBe("password: '[redacted]'");
        expect(scrubbed('token=[redacted]')).toBe('token=[redacted]');
        expect(scrubbed(`Item ${'x7Kp2mQ9vR4tL8wN3bZ6cHf'} not found`)).toBe('Item [id] not found');
    });

    it('drops quoted text across lines and past escaped quotes', () => {
        expect(scrubbed('Could not parse "private\nmeeting agenda"')).toBe('Could not parse "…"');
        expect(scrubbed('Could not parse "say \\"hi\\" to bob" now')).toBe('Could not parse "…" now');
    });

    it('keeps what says where the error was', () => {
        const text = "TypeError: Cannot read properties of undefined (reading 'kind')\n    at renderItem (feed.ts:12:3)";
        expect(scrubbed(text)).toBe(text);
    });

    it('drops the text a failed JSON parse quotes, which may be what the user sent', () => {
        let error: unknown;
        try {
            JSON.parse('my secret note, not JSON');
        } catch (e) {
            error = e;
        }
        const report = buildReport(error, 'web', '1');
        expect(report.message).toBe('SyntaxError: The text is not valid JSON');
        expect(report.stack).toMatch(/^SyntaxError: The text is not valid JSON\n\s+at /);
        expect(report.stack ?? '').not.toContain('secret');

        // Quotes no pattern pairs up: an embedded one, and a snippet the engine cut short.
        const odd = new SyntaxError('Unexpected token \'s\', "say "my secret" now" is not valid JSON');
        odd.stack = `SyntaxError: ${odd.message}\n    at parse (feed.ts:1:1)`;
        expect(buildReport(odd, 'web', '1')).toMatchObject({
            message: 'SyntaxError: The text is not valid JSON',
            stack: 'SyntaxError: The text is not valid JSON\n    at parse (feed.ts:1:1)',
        });
        const firefox = new SyntaxError('JSON.parse: unexpected character "my secret"');
        firefox.stack = 'parse@feed.ts:1:1';
        expect(buildReport(firefox, 'web', '1').stack).toBe('parse@feed.ts:1:1');
        expect(scrubbed('cut short: "my secret note that never')).toBe('cut short: "…"');
        expect(scrubbed('Could not parse "private meeting agenda\\')).toBe('Could not parse "…"');
        expect(scrubbed('Could not parse "private\\\nmeeting" now')).toBe('Could not parse "…" now');
        expect(scrubbed('Could not parse "private\\\\')).toBe('Could not parse "…"');
        const cut = new Error(`Could not parse "${'private meeting agenda '.repeat(500)}"`);
        cut.stack = `Error: ${cut.message}\n    at f (x.js:1:1)`;
        const cutReport = buildReport(cut, 'web', '1');
        expect(cutReport.message).toBe('Error: Could not parse "…"');
        expect(cutReport.stack).toBe('Error: Could not parse "…"');
        expect(scrubbed('Unexpected token \'m\', "my secret "... is not valid JSON')).toBe('Unexpected token \'m\', "…"... is not valid JSON');
    });
});

describe('truncate', () => {
    it('never splits a surrogate pair, and replaces a lone one', () => {
        expect(truncate('ab😀', 3)).toBe('ab');
        expect(truncate('ab😀', 4)).toBe('ab😀');
        expect(truncate('a\ud800b', 10)).toBe('a\ufffdb');
    });
});
