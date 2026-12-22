import { describe, expect, it, vi } from 'vitest';
import { fileToSave, openFilesPage } from '../src/files-page.ts';

function opener() {
    const create = vi.fn(async (_options: { url: string }) => {});
    return { create, browser: { runtime: { getURL: (path: string) => `chrome-extension://passel${path}` }, tabs: { create } } };
}

describe('the page in a tab', () => {
    it('opens to send files', async () => {
        const { browser, create } = opener();
        await openFilesPage(browser);
        expect(create).toHaveBeenCalledWith({ url: 'chrome-extension://passel/files.html' });
        expect(fileToSave('')).toBeNull();
    });

    it('opens to save a file, whose id it reads back from its address', async () => {
        const { browser, create } = opener();
        await openFilesPage(browser, 'a/b&c=d');
        const { url } = create.mock.calls[0]![0];
        expect(fileToSave(new URL(url).hash)).toBe('a/b&c=d');
    });

    it('takes an address without an id as nothing to save', () => {
        expect(fileToSave('#save=')).toBeNull();
        expect(fileToSave('#other=1')).toBeNull();
    });
});
