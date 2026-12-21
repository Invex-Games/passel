// The one API client setup that the popup and the background service worker share, so they can't drift apart.

import { ApiClient, AuthSession, defaultDevUser, webLock, type AuthSessionOptions } from '@passel/core';
import { browser } from 'wxt/browser';
import { extensionTokens } from './session.ts';

/** The development user to sign in as: `WXT_PASSEL_DEV_USER`, or `dev`. */
export const devUser: string = import.meta.env.WXT_PASSEL_DEV_USER || defaultDevUser;

/**
 * The Google sign-in, when the build uses one. The popup and the worker each have their own, over the same storage,
 * and refresh in turn under one Web Lock, which an extension's pages and its service worker share.
 */
export function createSession(options: Pick<AuthSessionOptions, 'refreshRetries' | 'maxRefreshWaitMs'> = {}): AuthSession | null {
    if (__PASSEL_AUTH__ !== 'google') return null;
    return new AuthSession({
        baseUrl: __PASSEL_API_ORIGIN__,
        storage: extensionTokens(browser.storage.local, browser.storage.onChanged),
        lock: webLock('passel-auth'),
        ...options,
    });
}

/**
 * How long the service worker waits out a refresh refused with 429: once, and for at most 20 s. Chrome may stop a
 * worker that only waits on a timer for about 30 s, which would leave a send's badge on "…" with nothing sent; past
 * that the 429 is answered, and the badge says how long to wait.
 */
export const workerRefreshWait = { refreshRetries: 1, maxRefreshWaitMs: 20_000 } as const;

/**
 * A client for the API's origin, which the extension's host permission covers, so it needs no CORS. It signs in
 * with the session's tokens, or as the development user when there is no session.
 */
export function createApiClient(session: AuthSession | null): ApiClient {
    return session
        ? new ApiClient({ baseUrl: __PASSEL_API_ORIGIN__, credentials: session })
        : new ApiClient({ baseUrl: __PASSEL_API_ORIGIN__, user: devUser });
}
