import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import {
    buildReport,
    ClientErrorReporter,
    installErrorReporting,
    retryAfterMs,
    stackFrames,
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

    it('answers 400 for a body that fails while it is read', async () => {
        const fake = new FakePassel();
        const body = new ReadableStream({
            pull(controller) {
                controller.error(new Error('connection reset'));
            },
        });
        const response = await fake.fetch(`${origin}/api/client-errors`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body,
            duplex: 'half',
        } as RequestInit);
        expect(response.status).toBe(400);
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

/** An error with a stack of its own, as an engine would write it. */
function errorWith<T extends Error>(error: T, stack: string): T {
    error.stack = stack;
    return error;
}

const frame = `${site}/_app/immutable/chunks/feed.Bq3x.js`;

describe('the reporter', () => {
    it('sends the error type and its frames, without credentials, to the endpoint', async () => {
        const { fake, reporter } = setup();
        let seen: Request | undefined;
        fake.intercept = (request) => {
            seen = request;
            return undefined;
        };
        const error = errorWith(
            new TypeError("Cannot read properties of undefined (reading 'kind')"),
            `TypeError: Cannot read properties of undefined (reading 'kind')\n    at renderItem (${frame}:1:2045)\n    at ${frame}:1:3310`,
        );

        expect(await reporter.report(error)).toBe('sent');
        expect(fake.clientErrors).toEqual([
            { client: 'web', appVersion: '1.4.0', message: 'TypeError', stack: `    at renderItem (${frame}:1:2045)\n    at ${frame}:1:3310` },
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

    it.each(accepted.filter(([name]) => name !== 'android.json'))('builds a report the API takes, like %s', async (name, fixtureReport) => {
        const fake = new FakePassel();
        const error = errorWith(new Error('anything'), fixtureReport.stack ?? 'Error: anything');
        const report = buildReport(error, fixtureReport.client, fixtureReport.appVersion, { allowedOrigins: [site] });
        expect(report.client).toBe(fixtureReport.client);
        expect((await post(fake, JSON.stringify(report))).status).toBe(204);
        expect(name).toMatch(/\.json$/);
    });

    it('never sends the error message, which may quote what the user sent', () => {
        let parseError: unknown;
        try {
            JSON.parse('my secret note, not JSON');
        } catch (e) {
            parseError = e;
        }
        const notes = [
            parseError,
            new Error('Could not save "my secret note"'),
            new TypeError("password: 'correct horse' and Bearer abc"),
            errorWith(new Error('multi\nline secret'), `Error: multi\nline secret\n    at f (${frame}:1:1)`),
        ];
        for (const error of notes) {
            const report = buildReport(error, 'web', '1', { allowedOrigins: [site] });
            expect(JSON.stringify(report)).not.toMatch(/secret|correct|horse|abc/);
        }
        expect(buildReport(parseError, 'web', '1').message).toBe('SyntaxError');
    });

    it('drops the whole V8 message before the frames, frame-shaped lines included', () => {
        const message = `Could not save\nprivate meeting agenda@${site}/a.js:1:2\n    at secret plan (${site}/b.js:3:4)`;
        const error = errorWith(new Error(message), `Error: ${message}\n    at save (${frame}:5:6)`);
        expect(buildReport(error, 'web', '1', { allowedOrigins: [site] }).stack).toBe(`    at save (${frame}:5:6)`);

        const renamed = errorWith(new Error('x'), `Error: private note@${site}/a.js:1:2\n    at save (${frame}:5:6)`);
        renamed.name = 'ApiError';
        renamed.message = 'changed';
        expect(buildReport(renamed, 'web', '1', { allowedOrigins: [site] }).stack).toBe(`    at save (${frame}:5:6)`);
    });

    it('reads a huge stack quickly whatever its header', () => {
        const huge = errorWith(new Error('x'), `Error: other\n${'line\n'.repeat(2_000_000)}    at save (${frame}:5:6)`);
        const firefox = errorWith(new Error('x'), `${'save@${frame}:1:2\n'.repeat(500_000)}`);
        const started = performance.now();
        expect(buildReport(huge, 'web', '1', { allowedOrigins: [site] }).stack).toBeNull();
        expect(buildReport(firefox, 'web', '1', { allowedOrigins: [site] }).stack!.split('\n')).toHaveLength(30);
        expect(performance.now() - started).toBeLessThan(1000);
    });

    it('gives the error name only when it looks like one code set', () => {
        const named = new Error('x');
        named.name = 'ApiError';
        expect(buildReport(named, 'web', '1').message).toBe('ApiError');
        named.name = 'my private note';
        expect(buildReport(named, 'web', '1').message).toBe('Error');
    });

    it('gives a value that is not an error only its type', () => {
        expect(buildReport({ text: 'my secret note' }, 'web', '1').message).toBe('Rejected with a value of type object');
        expect(buildReport(undefined, 'web', '1')).toMatchObject({ message: 'Rejected with undefined', stack: null });
        expect(buildReport(null, 'web', '1').message).toBe('Rejected with null');
        expect(buildReport('my private meeting note', 'web', '1').message).toBe('Rejected with a string');
        expect(buildReport(new Error(''), 'web', '1').message).toBe('Error');
    });

    it('cuts the stack to 2,000, which the API takes', async () => {
        const { fake, reporter } = setup();
        const lines = Array.from({ length: 200 }, (_, i) => `    at f${i} (${frame}:1:${i})`).join('\n');
        expect(await reporter.report(errorWith(new Error('x'), `Error: x\n${lines}`))).toBe('sent');
        const sent = fake.clientErrors[0]!.stack!;
        expect(sent.length).toBeLessThanOrEqual(2000);
        expect(sent.split('\n').length).toBeGreaterThan(20);
        expect(sent.split('\n').every((line) => /^ {4}at f\d+ \(.*:1:\d+\)$/.test(line))).toBe(true);
    });

    it('drops a report the API refuses with a 400, and sends the next', async () => {
        const { fake, reporter } = setup();
        let calls = 0;
        fake.intercept = () => (calls++ === 0 ? new Response(null, { status: 400 }) : undefined);
        expect(await reporter.report(new Error('one'))).toBe('refused');
        expect(await reporter.report(new TypeError('two'))).toBe('sent');
        expect(calls).toBe(2);
        expect(fake.clientErrors.map((r) => r.message)).toEqual(['TypeError']);
    });

    it('drops a report that gets a 429, and sends nothing until Retry-After has passed', async () => {
        const { fake, clock, reporter } = setup();
        let calls = 0;
        fake.intercept = () => (calls++ === 0 ? new Response(null, { status: 429, headers: { 'Retry-After': '30' } }) : undefined);
        expect(await reporter.report(new Error('one'))).toBe('refused');
        clock.now = 29_999;
        expect(await reporter.report(new TypeError('two'))).toBe('paused');
        expect(calls).toBe(1);
        clock.now = 30_000;
        expect(await reporter.report(new RangeError('three'))).toBe('sent');
        expect(fake.clientErrors.map((r) => r.message)).toEqual(['RangeError']);
    });

    it('sends each different error once', async () => {
        const { fake, reporter } = setup({ maxPerMinute: 100 });
        const make = (at: string) => errorWith(new Error('again'), `Error: again\n    at loop (${frame}:${at})`);
        expect(await reporter.report(make('1:1'))).toBe('sent');
        expect(await reporter.report(make('1:1'))).toBe('duplicate');
        expect(await reporter.report(make('2:1'))).toBe('sent');
        expect(fake.clientErrors).toHaveLength(2);
    });

    it('sends at most a few a minute, so a crash loop cannot flood the endpoint', async () => {
        const { fake, clock, reporter } = setup({ maxPerMinute: 3 });
        const at = (i: number) => errorWith(new Error('loop'), `Error: loop\n    at f (${frame}:1:${i})`);
        const outcomes = [];
        for (let i = 0; i < 10; i++) outcomes.push(await reporter.report(at(i)));
        expect(outcomes.filter((o) => o === 'sent')).toHaveLength(3);
        expect(outcomes.slice(3).every((o) => o === 'capped')).toBe(true);
        clock.now = 60_000;
        expect(await reporter.report(at(99))).toBe('sent');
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
        Object.defineProperty(hostile, 'stack', {
            get() {
                throw new Error('getter');
            },
        });
        Object.defineProperty(hostile, 'name', {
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
        expect(fake.clientErrors.map((r) => r.message)).toEqual(['Error', 'Script error', 'TypeError', 'Rejected with a string']);

        stop();
        target.dispatchEvent(Object.assign(new Event('error'), { error: new RangeError('after') }));
        await new Promise((resolve) => setTimeout(resolve, 0));
        expect(fake.clientErrors).toHaveLength(4);
    });
});

describe('stackFrames', () => {
    const frames = (stack: string) => stackFrames(stack, { allowedOrigins: [site, 'chrome-extension://eianfkdfjnjfaampejhlkkhmepenfban'] });

    it('keeps V8 frames, without the message lines before them', () => {
        expect(frames(`TypeError: my note\nsecond line of it\n    at async render (${frame}:1:2)\n    at new Feed (${frame}:3:4)\n    at ${frame}:5:6`)).toBe(
            `    at async render (${frame}:1:2)\n    at new Feed (${frame}:3:4)\n    at ${frame}:5:6`,
        );
    });

    it('reads Firefox and Safari frames', () => {
        expect(frames(`render@${frame}:1:2\n@${frame}:3:4\nmap@[native code]`)).toBe(
            `    at render (${frame}:1:2)\n    at ${frame}:3:4\n    at map ([native code])`,
        );
    });

    it('keeps only the origin and path of an allowed script URL, and the position', () => {
        expect(frames(`    at f (${site}/a.js?password=pin:739251:1:2)`)).toBe(`    at f (${site}/a.js:1:2)`);
        expect(frames(`    at f (${site}/a.js#x)`)).toBe(`    at f (${site}/a.js)`);
        expect(frames('    at f (chrome-extension://eianfkdfjnjfaampejhlkkhmepenfban/popup.js?x=1:3:4)')).toBe(
            '    at f (chrome-extension://eianfkdfjnjfaampejhlkkhmepenfban/popup.js:3:4)',
        );
    });

    it('replaces any other URL, and one with credentials', () => {
        expect(frames('    at f (https://example.com/private/plan.js:1:2)')).toBe('    at f ([url]:1:2)');
        expect(frames(`    at f (https://alice:hunter2@passel.link/a.js:1:2)`)).toBe('    at f ([url]:1:2)');
        expect(frames('    at f (https://passel.link.evil.test/a.js:1:2)')).toBe('    at f ([url]:1:2)');
        expect(frames('    at eval (eval at run (https://passel.link/a.js:1:1), <anonymous>:1:1)')).toBe('    at eval ([url]:1:1)');
        expect(frames('    at f (<anonymous>)')).toBe('    at f (<anonymous>)');
    });

    it('replaces a function name that is not one code wrote', () => {
        expect(frames(`my "secret" note@${frame}:1:2`)).toBe(`    at ? (${frame}:1:2)`);
        expect(frames(`private meeting agenda@${frame}:1:2`)).toBe(`    at ? (${frame}:1:2)`);
        expect(frames(`Feed/<.load@${frame}:1:2`)).toBe(`    at Feed/<.load (${frame}:1:2)`);
    });

    it('drops every line that is not a frame', () => {
        expect(frames('Error: my secret note\nand more of it')).toBeNull();
        expect(frames('')).toBeNull();
    });

    it('reads a huge stack quickly, and keeps at most 30 frames', () => {
        const started = performance.now();
        const result = frames(`${'!'.repeat(1_000_000)}\n${`    at f (${frame}:1:2)\n`.repeat(10_000)}${':1'.repeat(50_000)}`);
        expect(performance.now() - started).toBeLessThan(1000);
        expect(result).toBeNull();
        expect(frames('    at f (<anonymous>)\n'.repeat(100))!.split('\n')).toHaveLength(30);
    });
});

describe('truncate', () => {
    it('never splits a surrogate pair, and replaces a lone one', () => {
        expect(truncate('ab😀', 3)).toBe('ab');
        expect(truncate('ab😀', 4)).toBe('ab😀');
        expect(truncate('a\ud800b', 10)).toBe('a\ufffdb');
    });
});
