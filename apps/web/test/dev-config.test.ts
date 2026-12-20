import { describe, expect, it } from 'vitest';
import { apiProxyTarget, appVersion, authScheme, defaultApiUrl } from '../src/lib/dev-config.ts';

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

describe('appVersion', () => {
    it('takes PASSEL_VERSION, then the package version, then 0.0.0', () => {
        expect(appVersion('1.4.0', '0.0.0')).toBe('1.4.0');
        expect(appVersion(' ', '0.1.0')).toBe('0.1.0');
        expect(appVersion(undefined, undefined)).toBe('0.0.0');
    });
});

describe('authScheme', () => {
    it('always signs a production build in with Google', () => {
        expect(authScheme(true, undefined)).toBe('google');
        expect(authScheme(true, 'dev')).toBe('google');
    });

    it('uses the development scheme in any other build unless told to use Google', () => {
        expect(authScheme(false, undefined)).toBe('dev');
        expect(authScheme(false, '')).toBe('dev');
        expect(authScheme(false, 'dev')).toBe('dev');
        expect(authScheme(false, ' Google ')).toBe('google');
    });

    it('refuses anything else', () => {
        expect(() => authScheme(false, 'bearer')).toThrow();
    });
});
