import { createHash } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import {
    apiOrigin,
    developmentApiOrigin,
    extensionId,
    manifestKey,
    productionApiOrigin,
    websiteOrigin,
} from '../src/config.ts';

describe('the manifest key', () => {
    it('gives the extension its recorded id', () => {
        // Chrome's id: the first 128 bits of the key's SHA-256, each hex digit 0-f written as a letter a-p.
        const hash = createHash('sha256').update(Buffer.from(manifestKey, 'base64')).digest('hex').slice(0, 32);
        const id = [...hash].map((digit) => String.fromCharCode(97 + parseInt(digit, 16))).join('');
        expect(id).toBe(extensionId);
    });
});

describe('apiOrigin', () => {
    it('defaults to production for a production build and to the stub otherwise', () => {
        expect(apiOrigin('production', undefined)).toBe(productionApiOrigin);
        expect(apiOrigin('development', '')).toBe(developmentApiOrigin);
    });

    it('takes the configured address, as an origin', () => {
        expect(apiOrigin('development', 'https://localhost:7123/')).toBe('https://localhost:7123');
        expect(apiOrigin('production', 'http://127.0.0.1:5000/api')).toBe('http://127.0.0.1:5000');
    });

    it('refuses an address that is not http or https', () => {
        expect(() => apiOrigin('development', 'ftp://example.com')).toThrow();
    });
});

describe('websiteOrigin', () => {
    it('is passel.link, where the store listing and the consent screen find the privacy policy', () => {
        expect(new URL('/privacy', websiteOrigin).href).toBe('https://passel.link/privacy');
    });
});
