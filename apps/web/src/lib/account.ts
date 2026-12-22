// Exporting and deleting the account, from the account screen ([docs/api](../../../../docs/api/README.md#deleting-and-exporting-the-account)).

import { saveFile, type ApiClient, type Downloader } from '@passel/core';

/**
 * Fetches the export of the items and saves it as `passel-export-<date>.json`. Rejects with the `ApiError` that stopped
 * it. The files are the other half, which core's `FileExporter` saves.
 */
export async function downloadExport(api: ApiClient, downloader?: Downloader): Promise<void> {
    saveFile(await api.exportAccount(), downloader);
}

export interface DeleteAccountOptions {
    readonly api: ApiClient;
    /**
     * The id of the account the user confirmed deleting: the Google sign-in's user. Under the development scheme,
     * where the page has only a name, it is `GET /api/me`'s.
     */
    readonly userId?: string;
    /**
     * Called once the API has deleted the account, before the sign-out, so the page can show that it's deleted
     * rather than the sign-in page that the sign-out would show.
     */
    readonly ondeleted?: () => void;
    /** Forgets this device's sign-in once the account is gone. Under the development scheme there is none. */
    readonly signOut?: () => Promise<void>;
}

/**
 * Deletes the account, then signs this device out. Rejects with the `ApiError` that stopped it, and then nothing
 * is deleted, unless the API couldn't be reached (`outcomeUnknown`), when trying again finishes the job.
 */
export async function deleteAccount({ api, userId, ondeleted, signOut }: DeleteAccountOptions): Promise<void> {
    const id = userId ?? (await api.me()).id;
    await api.deleteAccount(id);
    ondeleted?.();
    // The API has already revoked every token, so the sign-out only clears this device's storage, unless another
    // account signed in meanwhile; the other tabs hear that and sign out too.
    await signOut?.();
}
