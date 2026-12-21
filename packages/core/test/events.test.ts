import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ApiClient } from '../src/api.ts';
import { EventStream, type ConnectionState, type FeedEvent } from '../src/events.ts';
import { FakePassel } from '../testing/fake-server.ts';
import { origin } from './helpers.ts';

const isStream = (request: Request) => new URL(request.url).pathname === '/api/events';

function connect(options: { retryMs?: number; random?: number; user?: string } = {}) {
    const fake = new FakePassel({ retryMs: options.retryMs });
    const api = new ApiClient({ baseUrl: origin, fetch: fake.fetch, user: options.user });
    const events: FeedEvent[] = [];
    const states: ConnectionState[] = [];
    const stream = new EventStream({
        api,
        random: () => options.random ?? 0,
        onEvent: (e) => events.push(e),
        onStateChange: (s) => states.push(s),
    });
    const connections = () => fake.requests.filter((r) => r === 'GET /api/events').length;
    return { fake, stream, events, states, connections };
}

const tick = (ms = 0) => vi.advanceTimersByTimeAsync(ms);

describe('EventStream', () => {
    beforeEach(() => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'Date'] });
    });
    afterEach(() => {
        vi.useRealTimers();
    });

    it('opens the stream and passes on its events', async () => {
        const { fake, stream, events, states } = connect();
        stream.start();
        await tick();
        fake.emit('dev', 'item-deleted', { id: 'a1' });
        fake.emit('dev', 'ping', {});
        await tick();
        expect(events).toEqual([{ type: 'resync' }, { type: 'item-deleted', id: 'a1' }]);
        expect(states).toEqual(['connecting', 'open']);
        stream.stop();
        expect(fake.openStreams()).toBe(0);
    });

    it('passes on nothing that was already read when it stopped', async () => {
        const { fake, stream, events } = connect();
        stream.start();
        await tick();
        expect(events).toEqual([{ type: 'resync' }]);
        // The read finishes at once, but the code after it runs only once stop() has returned.
        fake.emit('dev', 'resync', {});
        stream.stop();
        await tick();
        expect(events).toEqual([{ type: 'resync' }]);
    });

    it("reconnects after the server's retry, plus jitter", async () => {
        const { fake, stream, connections } = connect({ retryMs: 1000, random: 1 });
        stream.start();
        await tick();
        fake.closeStreams();
        await tick(1499);
        expect(connections()).toBe(1);
        await tick(1);
        expect(connections()).toBe(2);
        stream.stop();
    });

    it('waits 3 s when the server sent no retry', async () => {
        const { fake, stream, connections } = connect();
        fake.intercept = (request) =>
            isStream(request) && connections() === 1
                ? new Response('event: resync\ndata: {}\n\n', { headers: { 'Content-Type': 'text/event-stream' } })
                : undefined;
        stream.start();
        await tick(2999);
        expect(connections()).toBe(1);
        await tick(1);
        expect(connections()).toBe(2);
        stream.stop();
    });

    it('doubles the wait after each failed attempt, up to 60 s, and resets once a stream opens', async () => {
        const { fake, stream, connections } = connect({ retryMs: 3000 });
        let failing = true;
        fake.intercept = (request) => (isStream(request) && failing ? new Response(null, { status: 503 }) : undefined);
        stream.start();
        await tick();

        const waits: number[] = [];
        for (let attempt = 1; attempt <= 6; attempt++) {
            let waited = 0;
            while (connections() === attempt) {
                await tick(500);
                waited += 500;
            }
            waits.push(waited);
        }
        expect(waits).toEqual([6000, 12000, 24000, 48000, 60000, 60000]);

        failing = false;
        await tick(60_000);
        const opened = connections();
        fake.closeStreams();
        await tick(2999);
        expect(connections()).toBe(opened);
        await tick(1);
        expect(connections()).toBe(opened + 1);
        stream.stop();
    });

    it('backs off from a 200 that is not an event stream', async () => {
        const { fake, stream, states, connections } = connect();
        fake.intercept = (request) => (isStream(request) ? new Response('<html></html>', { headers: { 'Content-Type': 'text/html' } }) : undefined);
        stream.start();
        await tick();
        expect(states).not.toContain('open');
        await tick(5999);
        expect(connections()).toBe(1);
        await tick(1);
        expect(connections()).toBe(2);
        stream.stop();
    });

    it('treats 45 s without bytes as a dead stream', async () => {
        const { fake, stream, connections } = connect();
        stream.start();
        await tick();
        await tick(44_000);
        fake.emit('dev', 'ping', {});
        await tick(44_000);
        expect(connections()).toBe(1);
        expect(fake.openStreams()).toBe(1);
        await tick(1000);
        expect(fake.openStreams()).toBe(0);
        await tick(3000);
        expect(connections()).toBe(2);
        stream.stop();
    });

    it('stops for good on a 401', async () => {
        const { stream, states, connections } = connect({ user: 'bad!user' });
        stream.start();
        await tick(120_000);
        expect(connections()).toBe(1);
        expect(states.at(-1)).toBe('signed-out');
    });

    it('sends the last event id when it reconnects', async () => {
        const { fake, stream } = connect();
        const headers: Array<string | null> = [];
        fake.intercept = (request) => {
            if (isStream(request)) headers.push(request.headers.get('Last-Event-ID'));
            return undefined;
        };
        stream.start();
        await tick();
        fake.write('dev', 'id: e17\nevent: ping\ndata: {}\n\n');
        fake.closeStreams();
        await tick(3000);
        expect(headers).toEqual([null, 'e17']);
        stream.stop();
    });

    it('stops reconnecting when stopped while waiting', async () => {
        const { fake, stream, states, connections } = connect();
        stream.start();
        await tick();
        fake.closeStreams();
        await tick();
        expect(states.at(-1)).toBe('waiting');
        stream.stop();
        await tick(60_000);
        expect(connections()).toBe(1);
        expect(states.at(-1)).toBe('stopped');
    });
});
