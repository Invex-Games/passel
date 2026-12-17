// Development configuration, read by vite.config.ts in Node and by the app in the browser.

/** Where the dev server sends `/api` when PASSEL_API_URL isn't set: the stub API's default port. */
export const defaultApiUrl = 'http://localhost:5080';

/** The origin the Vite dev server proxies `/api` to. PR 6's AppHost sets PASSEL_API_URL to the API's address. */
export function apiProxyTarget(configured: string | undefined): string {
    const parsed = new URL(configured || defaultApiUrl);
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:')
        throw new Error(`PASSEL_API_URL must be an http or https address, not ${configured}`);
    return parsed.origin;
}
