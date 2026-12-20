// The extension's sign-in storage: `chrome.storage.local`, which the popup and the background service worker share,
// so a sign-in in one is the other's at once. The browser calls are passed in, so its tests run in Node.

import { parseStoredSession, type StoredSession, type TokenStorage } from '@passel/core';

/** The part of a `chrome.storage` area the sign-in uses. */
export interface StorageArea {
    get(key: string): Promise<Record<string, unknown>>;
    set(items: Record<string, unknown>): Promise<void>;
    remove(key: string): Promise<void>;
}

/** `chrome.storage.onChanged`, which tells every context of the extension about a change. */
export interface StorageChanges {
    addListener(listener: (changes: Record<string, unknown>, areaName: string) => void): void;
    removeListener(listener: (changes: Record<string, unknown>, areaName: string) => void): void;
}

export const sessionKey = 'passel.session';

/** Keeps the sign-in in `chrome.storage.local`, and hears the popup or the worker change it. */
export function extensionTokens(area: StorageArea, changes: StorageChanges, areaName = 'local'): TokenStorage {
    return {
        load: async () => parseStoredSession((await area.get(sessionKey))[sessionKey]),
        save: (session: StoredSession) => area.set({ [sessionKey]: session }),
        clear: () => area.remove(sessionKey),
        watch: (onChange) => {
            const listener = (changed: Record<string, unknown>, name: string) => {
                if (name === areaName && sessionKey in changed) onChange();
            };
            changes.addListener(listener);
            return () => changes.removeListener(listener);
        },
    };
}
