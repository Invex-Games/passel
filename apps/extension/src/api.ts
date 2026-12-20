// The one API client setup that the popup and the background service worker share, so they can't drift apart.

import { ApiClient, defaultDevUser } from '@passel/core';

/** The development user to sign in as: `WXT_PASSEL_DEV_USER`, or `dev`. */
export const devUser: string = import.meta.env.WXT_PASSEL_DEV_USER || defaultDevUser;

/** A client for the API's origin, which the extension's host permission covers, so it needs no CORS. */
export function createApiClient(): ApiClient {
    return new ApiClient({ baseUrl: __PASSEL_API_ORIGIN__, user: devUser });
}
