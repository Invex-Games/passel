// @vitest-environment jsdom
import { ApiClient, AuthSession, localLock, MemoryTokenStorage, newNonce, saveFile, type Downloader } from '@passel/core';
import { FakePassel } from '@passel/core/testing';
import { describe, expect, it, vi } from 'vitest';
import { deleteAccount, downloadExport } from '../src/lib/account.ts';

const origin = 'http://passel.test';

function devClient(fake = new FakePassel()) {
    return { fake, api: new ApiClient({ baseUrl: origin, fetch: fake.fetch, retryDelays: [] }) };
}

async function googleClient(fake = new FakePassel()) {
    const storage = new MemoryTokenStorage();
    const session = new AuthSession({ baseUrl: origin, storage, lock: localLock(), fetch: fake.fetch });
    const nonce = newNonce();
    const user = await session.signInWithGoogle(FakePassel.googleIdToken('sam', nonce, 'Sam Example'), nonce);
    const api = new ApiClient({ baseUrl: origin, credentials: session, fetch: fake.fetch, retryDelays: [] });
    return { fake, storage, session, user, api };
}

/** A downloader that records the link it clicks, in jsdom's document. */
function recorder() {
    const clicks: Array<{ href: string; download: string; inDocument: boolean }> = [];
    const blobs = new Map<string, Blob>();
    const revoked: string[] = [];
    const downloader: Downloader = {
        document,
        createObjectURL: (blob) => {
            const url = `blob:${origin}/${blobs.size}`;
            blobs.set(url, blob);
            return url;
        },
        revokeObjectURL: (url) => void revoked.push(url),
    };
    document.addEventListener('click', (event) => {
        const link = event.target as HTMLAnchorElement;
        if (link.tagName !== 'A') return;
        event.preventDefault();
        clicks.push({ href: link.href, download: link.download, inDocument: document.body.contains(link) });
    });
    return { downloader, clicks, blobs, revoked };
}

describe('downloadExport', () => {
    it('saves the export as a file named by the API, holding the user’s items', async () => {
        const { fake, api } = devClient();
        fake.store('dev', { kind: 'note', text: 'Pick up milk' });
        const { downloader, clicks, blobs } = recorder();

        await downloadExport(api, downloader);

        expect(clicks).toHaveLength(1);
        expect(clicks[0]!.download).toMatch(/^passel-export-\d{4}-\d{2}-\d{2}\.json$/);
        expect(clicks[0]!.inDocument).toBe(true);
        const saved = JSON.parse(await blobs.get(clicks[0]!.href)!.text());
        expect(saved).toMatchObject({ user: { name: 'dev' }, items: [{ kind: 'note', text: 'Pick up milk' }] });
        // The link is gone once clicked.
        expect(document.querySelector('a[download]')).toBeNull();
    });

    it('revokes the file’s URL a minute later, once the download has started', () => {
        vi.useFakeTimers();
        try {
            const { downloader, clicks, revoked } = recorder();
            saveFile({ body: new Blob(['{}']), fileName: 'passel-export-2026-12-21.json' }, downloader);
            expect(revoked).toEqual([]);
            vi.advanceTimersByTime(60_000);
            expect(revoked).toEqual([clicks[0]!.href]);
        } finally {
            vi.useRealTimers();
        }
    });

    it('saves nothing when the export fails', async () => {
        const { fake, api } = devClient();
        fake.intercept = () => new Response(null, { status: 500 });
        const { downloader, clicks } = recorder();
        await expect(downloadExport(api, downloader)).rejects.toMatchObject({ status: 500 });
        expect(clicks).toEqual([]);
    });
});

describe('deleteAccount', () => {
    it('under the development scheme, asks the API for the id, then deletes the account', async () => {
        const { fake, api } = devClient();
        fake.store('dev', { kind: 'note', text: 'mine' });
        const ondeleted = vi.fn();

        await deleteAccount({ api, ondeleted });
        expect(ondeleted).toHaveBeenCalledOnce();
        expect(fake.hasUser('dev')).toBe(false);
    });

    it('with Google, deletes the signed-in account, then signs this device out', async () => {
        const { fake, storage, session, user, api } = await googleClient();
        const order: string[] = [];
        session.subscribe((state) => order.push(state.status));

        await deleteAccount({ api, userId: user.id, ondeleted: () => order.push('deleted'), signOut: () => session.forgetDeleted(user.id) });

        expect(fake.hasUser('google:sam')).toBe(false);
        expect(session.state.status).toBe('signed-out');
        expect(await storage.load()).toBeNull();
        // The page hears of the deletion before the sign-out, so it shows the deleted page, not the sign-in page.
        expect(order.slice(-2)).toEqual(['deleted', 'signed-out']);
    });

    it('deletes nothing, and stays signed in, when the id is not the signed-in account’s (400)', async () => {
        const { fake, session, api } = await googleClient();
        const ondeleted = vi.fn();
        const signOut = vi.fn(() => session.signOut());

        await expect(deleteAccount({ api, userId: 'Rb4nT8kWq2Lm9Zx3VcP7sYd', ondeleted, signOut })).rejects.toMatchObject({
            status: 400,
        });
        expect(fake.hasUser('google:sam')).toBe(true);
        expect(ondeleted).not.toHaveBeenCalled();
        expect(signOut).not.toHaveBeenCalled();
        expect(session.state.status).toBe('signed-in');
    });
});
