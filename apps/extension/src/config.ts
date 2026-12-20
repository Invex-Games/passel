// Build values for the extension. They are read in wxt.config.ts, which runs in Node, so this module must not use
// browser APIs.

/**
 * The manifest `key`: the public key (base64 DER) that fixes the extension's id, so the unpacked development build
 * and the store build share one id and one OAuth client. From docs/decisions/0014-owner-only-steps.md.
 */
export const manifestKey =
    'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7rJ47UjfvYMSoQo1QkZxjKQI0UKAWfKy2WOmYdZLrW0yg0BzM2nggTFTFFV/01mVBzwUz/zZOtU9T9n6luLK43aaN+KDT0UO6hljJuDjm7zWqKP2tKxnrajIxanduLr9QN6oo/71bWh0p3DTLIDfRGZDwzphZr6EoH/OSP/Lpr8dZdLQ4OAYzZtmr1IUHZg3D19mVBidXlF0rX2JRy6G5qysO6b61l8NZTCNyq6N4SOJ9cPMacNib8xllkmMR6uxtdrwc6GpAsLmD8hBRFXzAM2poFtb8L/tNGP8uxtIStaOohgSMKISNjH1qqKfHnWG//i/Dz5wg8C8RzXXCnUHbwIDAQAB';

/** The id the key gives the extension. */
export const extensionId = 'eianfkdfjnjfaampejhlkkhmepenfban';

/**
 * Where the web app is served, with the privacy policy at /privacy and the terms at /terms. Every build links there,
 * since the store listing and Google's consent screen name those addresses.
 */
export const websiteOrigin = 'https://passel.link';

/** Where a production build calls the API ([0003]: the API shares the web app's origin). */
export const productionApiOrigin = websiteOrigin;

/**
 * Where a development build calls the API when nothing is configured: the API's local port under Aspire, which the
 * stub API uses too.
 */
export const developmentApiOrigin = 'http://localhost:5080';

/**
 * The API's origin for a build: `WXT_PASSEL_API_URL` when it is set (the AppHost sets it to the API's address),
 * otherwise the production origin for a production build and the local API's for any other.
 */
export function apiOrigin(mode: string, configured: string | undefined): string {
    const url = configured || (mode === 'production' ? productionApiOrigin : developmentApiOrigin);
    const parsed = new URL(url);
    if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:')
        throw new Error(`WXT_PASSEL_API_URL must be an http or https address, not ${url}`);
    return parsed.origin;
}

/**
 * The extension's Google OAuth client ([0014]): a web application client whose one redirect is the extension's
 * `chromiumapp.org` address, which `chrome.identity.launchWebAuthFlow` serves. It is public, and the API lists it
 * among the audiences it accepts.
 */
export const googleExtensionClientId = '1005486395552-68fd934l2g344j02nr87d074rp57jc25.apps.googleusercontent.com';

/** How the extension signs in: with Google and Passel's tokens, or with the development scheme. */
export type AuthScheme = 'google' | 'dev';

/**
 * The sign-in a build uses: `WXT_PASSEL_AUTH` (`google` or `dev`) when it is set, except that a production build
 * always signs in with Google, so it never sends the development scheme. Other builds use the development scheme by
 * default.
 */
export function authScheme(mode: string, configured: string | undefined): AuthScheme {
    if (mode === 'production') return 'google';
    const value = configured?.trim().toLowerCase();
    if (!value || value === 'dev') return 'dev';
    if (value === 'google') return 'google';
    throw new Error(`WXT_PASSEL_AUTH must be google or dev, not ${configured}`);
}
