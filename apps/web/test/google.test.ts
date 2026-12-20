// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest';
import { googleWebClientId } from '../src/lib/dev-config.ts';
import { googleScriptUrl, loadGoogleIdentity, renderGoogleButton, type GoogleIdentity } from '../src/lib/google.ts';

function fakeGoogle() {
    const configs: Array<Parameters<GoogleIdentity['initialize']>[0]> = [];
    const google: GoogleIdentity = {
        initialize: (config) => void configs.push(config),
        renderButton: vi.fn((parent: HTMLElement) => {
            parent.appendChild(document.createElement('iframe'));
        }),
        disableAutoSelect: () => {},
    };
    return { google, configs };
}

describe('renderGoogleButton', () => {
    it('initializes with the web client and a new nonce, and hands the ID token over with that nonce', () => {
        const { google, configs } = fakeGoogle();
        const parent = document.createElement('div');
        const oncredential = vi.fn();
        renderGoogleButton(google, parent, { clientId: googleWebClientId, oncredential });

        expect(configs).toHaveLength(1);
        const [config] = configs;
        expect(config!.client_id).toBe(googleWebClientId);
        expect(config!.nonce).toMatch(/^[0-9a-f]{32}$/);
        expect(config!.auto_select).toBe(false);
        expect(parent.querySelectorAll('iframe')).toHaveLength(1);

        config!.callback({ credential: 'id-token' });
        expect(oncredential).toHaveBeenCalledWith('id-token', config!.nonce);
        config!.callback({});
        expect(oncredential).toHaveBeenCalledOnce();
    });

    it('uses a new nonce for every attempt, and replaces the old button', () => {
        const { google, configs } = fakeGoogle();
        const parent = document.createElement('div');
        renderGoogleButton(google, parent, { clientId: googleWebClientId, oncredential: () => {} });
        renderGoogleButton(google, parent, { clientId: googleWebClientId, oncredential: () => {} });
        expect(configs[0]!.nonce).not.toBe(configs[1]!.nonce);
        expect(parent.querySelectorAll('iframe')).toHaveLength(1);
    });
});

describe('loadGoogleIdentity', () => {
    it('adds Google’s script once, and answers google.accounts.id when it loads', async () => {
        const { google } = fakeGoogle();
        const first = loadGoogleIdentity();
        const second = loadGoogleIdentity();
        const scripts = document.head.querySelectorAll(`script[src="${googleScriptUrl}"]`);
        expect(scripts).toHaveLength(1);

        window.google = { accounts: { id: google } };
        scripts[0]!.dispatchEvent(new Event('load'));
        await expect(first).resolves.toBe(google);
        await expect(second).resolves.toBe(google);
        await expect(loadGoogleIdentity()).resolves.toBe(google);
    });
});
