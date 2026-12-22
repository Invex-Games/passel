import { ApiClient } from '../src/api.ts';
import { FakePassel, type FakePasselOptions } from '../testing/fake-server.ts';

export const origin = 'http://passel.test';

/** A fake API and a client of it, signed in as `user`, retrying at once so tests don't wait. */
export function setup(options: FakePasselOptions & { user?: string } = {}) {
    const fake = new FakePassel(options);
    const api = new ApiClient({ baseUrl: origin, user: options.user, fetch: fake.fetch, retryDelays: [0, 0, 0], random: () => 0 });
    return { fake, api };
}

/** Lets pending promises and zero-delay timers run. */
export async function settle(rounds = 10): Promise<void> {
    for (let i = 0; i < rounds; i++) await new Promise((resolve) => setTimeout(resolve, 0));
}

/**
 * Holds back the requests that match until `release` is called, so a test can make things happen while they are
 * in flight: `before` the fake handles them, or `after` (holding back the response). `release` lets the oldest go.
 */
export function hold(fake: FakePassel, match: (request: Request) => boolean, when: 'before' | 'after' = 'before') {
    const waiting: Array<() => void> = [];
    let held = 0;
    const previous = fake.intercept;
    fake.intercept = async (request, next) => {
        if (!match(request)) return previous?.(request, next);
        held++;
        const response = when === 'after' ? await next() : undefined;
        await new Promise<void>((resolve) => waiting.push(resolve));
        return response ?? previous?.(request, next);
    };
    return {
        get held() {
            return held;
        },
        get waiting() {
            return waiting.length;
        },
        release() {
            waiting.shift()?.();
        },
    };
}

export const isFirstPage = (request: Request) =>
    request.method === 'GET' && new URL(request.url).pathname === '/api/items' && !new URL(request.url).searchParams.has('cursor');

export const isOlderPage = (request: Request) =>
    request.method === 'GET' && new URL(request.url).pathname === '/api/items' && new URL(request.url).searchParams.has('cursor');

export const isDelete = (request: Request) => request.method === 'DELETE';

export const isStream = (request: Request) => new URL(request.url).pathname === '/api/events';

export const isSend = (request: Request) => request.method === 'POST' && new URL(request.url).pathname === '/api/items';
