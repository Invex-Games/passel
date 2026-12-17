import { describe, expect, it } from 'vitest';
import { apiProxyTarget, defaultApiUrl } from '../src/lib/dev-config.ts';

describe('apiProxyTarget', () => {
    it('defaults to the stub API', () => {
        expect(apiProxyTarget(undefined)).toBe(defaultApiUrl);
        expect(apiProxyTarget('')).toBe(defaultApiUrl);
    });

    it('takes the configured address as an origin, so /api is not doubled', () => {
        expect(apiProxyTarget('https://localhost:7123/')).toBe('https://localhost:7123');
        expect(apiProxyTarget('http://127.0.0.1:5000/api')).toBe('http://127.0.0.1:5000');
    });

    it('refuses an address that is not http or https', () => {
        expect(() => apiProxyTarget('ws://localhost:5000')).toThrow();
    });
});
