// Exporting and deleting the account, from the account screen ([docs/api](../../../../docs/api/README.md#deleting-and-exporting-the-account)).

import type { AccountExport, ApiClient } from '@passel/core';

/** What a download needs from the page: making an object URL for the file, and clicking a link to it. */
export interface Downloader {
    readonly document: Pick<Document, 'createElement' | 'body'>;
    readonly createObjectURL: (blob: Blob) => string;
    readonly revokeObjectURL: (url: string) => void;
}

const browserDownloader = (): Downloader => ({
    document,
    createObjectURL: (blob) => URL.createObjectURL(blob),
    revokeObjectURL: (url) => URL.revokeObjectURL(url),
});

/** Saves a file, as a link with `download` would: the browser puts it in the downloads. */
export function saveFile(file: AccountExport, downloader: Downloader = browserDownloader()): void {
    const url = downloader.createObjectURL(file.body);
    const link = downloader.document.createElement('a');
    link.href = url;
    link.download = file.fileName;
    link.rel = 'noopener';
    link.hidden = true;
    downloader.document.body.append(link);
    try {
        link.click();
    } finally {
        link.remove();
        // The click starts the download from the URL; revoking it at once can cancel that in some browsers.
        setTimeout(() => downloader.revokeObjectURL(url), 60_000);
    }
}

/** Fetches the export and saves it as `passel-export-<date>.json`. Rejects with the `ApiError` that stopped it. */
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
