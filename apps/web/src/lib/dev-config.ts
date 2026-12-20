// Build and development configuration, read by vite.config.ts in Node and by the app in the browser.

/**
 * Where the dev server sends `/api` when PASSEL_API_URL isn't set: the API's local port under Aspire, which the stub
 * API uses too.
 */
export const defaultApiUrl = 'http://localhost:5080';

/** The origin the Vite dev server proxies `/api` to. The AppHost sets PASSEL_API_URL to the API's address. */
export function apiProxyTarget(configured: string | undefined): string {
    const parsed = new URL(configured || defaultApiUrl);
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:')
        throw new Error(`PASSEL_API_URL must be an http or https address, not ${configured}`);
    return parsed.origin;
}

/**
 * The version a build reports in its error reports: PASSEL_VERSION when it is set, otherwise the package's version,
 * otherwise `0.0.0`.
 */
export function appVersion(configured: string | undefined, packageVersion: string | undefined): string {
    return configured?.trim() || packageVersion?.trim() || '0.0.0';
}

/**
 * The web app's Google OAuth client ([0014]). It is public: Google's sign-in hands it to every visitor, and the API
 * lists it among the audiences it accepts.
 */
export const googleWebClientId = '1005486395552-bd6seqrn67uo2nehmaprpgvhfm3dvp2l.apps.googleusercontent.com';

/** How the web app signs in: with Google and Passel's tokens, or with the development scheme. */
export type AuthScheme = 'google' | 'dev';

/**
 * The sign-in a build uses. A production build always signs in with Google, so it never sends the development scheme.
 * Any other build uses the development scheme unless VITE_PASSEL_AUTH is `google`: Google signs in only on the
 * origins the web client lists, which today is `https://passel.link` alone.
 */
export function authScheme(production: boolean, configured: string | undefined): AuthScheme {
    if (production) return 'google';
    const value = configured?.trim().toLowerCase();
    if (!value || value === 'dev') return 'dev';
    if (value === 'google') return 'google';
    throw new Error(`VITE_PASSEL_AUTH must be google or dev, not ${configured}`);
}
