import { AuthSession, MemoryTokenStorage } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { describe, expect, it } from 'vitest';
import { authScheme, extensionId, googleExtensionClientId } from '../src/config.ts';
import { googleAuthUrl, googleScopes, idTokenFrom, signInWithGoogle, type Identity } from '../src/google-sign-in.ts';
import { extensionTokens, sessionKey, type StorageArea } from '../src/session.ts';

const redirectUri = `https://${extensionId}.chromiumapp.org/`;
const origin = 'http://passel.test';

/** Google's window, played by a function that answers the redirect for the page it was sent to. */
function fakeIdentity(answer: (url: URL) => string | undefined | Promise<string | undefined>): Identity & { urls: URL[] } {
    const urls: URL[] = [];
    return {
        urls,
        getRedirectURL: () => redirectUri,
        launchWebAuthFlow: async ({ url }) => {
            const parsed = new URL(url);
            urls.push(parsed);
            return answer(parsed);
        },
    };
}

/** Google signing a subject in: the redirect carries an ID token with the page's nonce, and its state. */
const googleSignsIn = (subject: string) => (url: URL) => {
    const nonce = url.searchParams.get('nonce')!;
    const state = url.searchParams.get('state')!;
    return `${redirectUri}#id_token=${encodeURIComponent(FakePassel.googleIdToken(subject, nonce, 'Sam Example'))}&state=${state}`;
};

function setup() {
    const fake = new FakePassel();
    const storage = new MemoryTokenStorage();
    const session = new AuthSession({ baseUrl: origin, storage, fetch: fake.fetch });
    return { fake, storage, session };
}

describe('googleAuthUrl', () => {
    it('asks Google for an ID token with the scopes the API needs, the nonce and the state', () => {
        const url = new URL(googleAuthUrl({ clientId: googleExtensionClientId, redirectUri, nonce: 'n1', state: 's1' }));
        expect(url.origin + url.pathname).toBe('https://accounts.google.com/o/oauth2/v2/auth');
        expect(Object.fromEntries(url.searchParams)).toEqual({
            client_id: googleExtensionClientId,
            response_type: 'id_token',
            redirect_uri: redirectUri,
            scope: 'openid profile email',
            nonce: 'n1',
            state: 's1',
            prompt: 'select_account',
        });
        expect(googleScopes.split(' ').sort()).toEqual(['email', 'openid', 'profile']);
    });
});

describe('idTokenFrom', () => {
    it('reads the ID token from the fragment', () => {
        expect(idTokenFrom(`${redirectUri}#state=s1&id_token=abc.def.ghi`, 's1')).toBe('abc.def.ghi');
    });

    it('refuses an answer for another attempt, an error, or no token', () => {
        expect(() => idTokenFrom(`${redirectUri}#state=other&id_token=abc`, 's1')).toThrow(/another sign-in/);
        expect(() => idTokenFrom(`${redirectUri}#error=access_denied&state=s1`, 's1')).toThrow(/access_denied/);
        expect(() => idTokenFrom(`${redirectUri}#state=s1`, 's1')).toThrow(/no ID token/);
    });
});

describe('signInWithGoogle', () => {
    it('signs in through Google’s window and stores Passel’s tokens', async () => {
        const { fake, storage, session } = setup();
        const identity = fakeIdentity(googleSignsIn('sam'));
        const outcome = await signInWithGoogle({ identity, session, clientId: googleExtensionClientId });

        expect(outcome).toMatchObject({ kind: 'signed-in', user: { name: 'Sam Example' } });
        expect(identity.urls[0]!.searchParams.get('nonce')).toMatch(/^[0-9a-f]{32}$/);
        expect(identity.urls[0]!.searchParams.get('state')).not.toBe(identity.urls[0]!.searchParams.get('nonce'));
        expect((await storage.load())?.refreshToken).toMatch(/^rt-/);
        expect(fake.installations('google:sam')).toBe(1);
    });

    it('answers full when Passel has no room for a new account, and stores nothing', async () => {
        const { fake, storage, session } = setup();
        fake.capacity = 0;
        const outcome = await signInWithGoogle({ identity: fakeIdentity(googleSignsIn('sam')), session, clientId: googleExtensionClientId });
        expect(outcome).toEqual({ kind: 'full' });
        expect(await storage.load()).toBeNull();
    });

    it('answers cancelled when the user closes Google’s window or says no', async () => {
        const { session } = setup();
        const closed = fakeIdentity(() => Promise.reject(new Error('The user did not approve access.')));
        expect(await signInWithGoogle({ identity: closed, session, clientId: googleExtensionClientId })).toEqual({ kind: 'cancelled' });
        const denied = fakeIdentity((url) => `${redirectUri}#error=access_denied&state=${url.searchParams.get('state')}`);
        expect(await signInWithGoogle({ identity: denied, session, clientId: googleExtensionClientId })).toEqual({ kind: 'cancelled' });
    });

    it('answers failed when Google’s page can’t load or answers for another attempt', async () => {
        const { session } = setup();
        const broken = fakeIdentity(() => Promise.reject(new Error('Authorization page could not be loaded.')));
        expect(await signInWithGoogle({ identity: broken, session, clientId: googleExtensionClientId })).toMatchObject({ kind: 'failed' });
        const wrongState = fakeIdentity(() => `${redirectUri}#id_token=abc&state=someone-else`);
        expect(await signInWithGoogle({ identity: wrongState, session, clientId: googleExtensionClientId })).toMatchObject({ kind: 'failed' });
    });

    it('answers failed when the API refuses Google’s token', async () => {
        const { session } = setup();
        const identity = fakeIdentity((url) => `${redirectUri}#id_token=not-google&state=${url.searchParams.get('state')}`);
        expect(await signInWithGoogle({ identity, session, clientId: googleExtensionClientId })).toEqual({
            kind: 'failed',
            message: 'Passel didn’t accept the sign-in from Google. Try again.',
        });
    });
});

describe('extensionTokens', () => {
    function fakeArea() {
        const items = new Map<string, unknown>();
        const listeners = new Set<(changes: Record<string, unknown>, area: string) => void>();
        const area: StorageArea = {
            get: async (key) => (items.has(key) ? { [key]: items.get(key) } : {}),
            set: async (values) => {
                for (const [k, v] of Object.entries(values)) items.set(k, v);
                for (const l of listeners) l(Object.fromEntries(Object.keys(values).map((k) => [k, {}])), 'local');
            },
            remove: async (key) => {
                items.delete(key);
                for (const l of listeners) l({ [key]: {} }, 'local');
            },
        };
        const changes = { addListener: (l: never) => void listeners.add(l), removeListener: (l: never) => void listeners.delete(l) };
        return { area, changes, items, listeners };
    }

    it('keeps the session under one key in chrome.storage.local', async () => {
        const { area, changes, items } = fakeArea();
        const tokens = extensionTokens(area, changes);
        expect(await tokens.load()).toBeNull();
        const session = { accessToken: 'a', accessTokenExpiresAt: 1, refreshToken: 'r', user: { id: 'u', name: 'Sam' } };
        await tokens.save(session);
        expect(items.get(sessionKey)).toEqual(session);
        expect(await tokens.load()).toEqual(session);
        await tokens.clear();
        expect(await tokens.load()).toBeNull();
    });

    it('tells the popup when the worker changes the session, and nothing else', async () => {
        const { area, changes, listeners } = fakeArea();
        const tokens = extensionTokens(area, changes);
        let heard = 0;
        const stop = tokens.watch!(() => heard++);
        await area.set({ other: 1 });
        await tokens.save({ accessToken: 'a', accessTokenExpiresAt: 1, refreshToken: 'r', user: { id: 'u', name: null } });
        for (const l of listeners) l({ [sessionKey]: {} }, 'sync');
        stop();
        await tokens.clear();
        expect(heard).toBe(1);
    });
});

describe('authScheme', () => {
    it('always signs a production build in with Google', () => {
        expect(authScheme('production', undefined)).toBe('google');
        expect(authScheme('production', 'dev')).toBe('google');
    });

    it('uses the development scheme in other builds unless WXT_PASSEL_AUTH is google', () => {
        expect(authScheme('development', undefined)).toBe('dev');
        expect(authScheme('development', 'google')).toBe('google');
        expect(() => authScheme('development', 'other')).toThrow();
    });
});
