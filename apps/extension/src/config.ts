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
