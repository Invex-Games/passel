// The one API client setup that the popup and the background service worker share, so they can't drift apart.

import { ApiClient, AuthSession, defaultDevUser, webLock } from '@passel/core';
import { browser } from 'wxt/browser';
import { extensionTokens } from './session.ts';

/** The development user to sign in as: `WXT_PASSEL_DEV_USER`, or `dev`. */
export const devUser: string = import.meta.env.WXT_PASSEL_DEV_USER || defaultDevUser;

/**
 * The Google sign-in, when the build uses one. The popup and the worker each have their own, over the same storage,
 * and refresh in turn under one Web Lock, which an extension's pages and its service worker share.
 */
export function createSession(): AuthSession | null {
    if (__PASSEL_AUTH__ !== 'google') return null;
    return new AuthSession({
        baseUrl: __PASSEL_API_ORIGIN__,
        storage: extensionTokens(browser.storage.local, browser.storage.onChanged),
        lock: webLock('passel-auth'),
    });
}

/**
 * A client for the API's origin, which the extension's host permission covers, so it needs no CORS. It signs in
 * with the session's tokens, or as the development user when there is no session.
 */
export function createApiClient(session: AuthSession | null): ApiClient {
    return session
        ? new ApiClient({ baseUrl: __PASSEL_API_ORIGIN__, credentials: session })
        : new ApiClient({ baseUrl: __PASSEL_API_ORIGIN__, user: devUser });
}
