// The extension's page in a tab (`files.html`), and when the popup leads there. Chrome closes a popup as soon as
// something else takes the focus, which stops whatever it was uploading or downloading. A tab stays open, so it sends
// every file, and saves the ones that take a while. Opening it needs no permission.

/**
 * The largest file the popup saves itself: 5 MB, which arrives before most people click away. Once its bytes are in,
 * the browser has the file, and closing the popup no longer matters.
 */
export const popupSaveLimit = 5 * 1024 * 1024;

/** The parts of the browser's API that opening the page takes. */
export interface PageOpener {
    readonly runtime: { getURL(path: '/files.html'): string };
    readonly tabs: { create(options: { url: string }): Promise<unknown> };
}

/** Opens the page in a new tab, to send files or, given an item's id, to save that file. The popup closes with it. */
export async function openFilesPage({ runtime, tabs }: PageOpener, saveId?: string): Promise<void> {
    const hash = saveId === undefined ? '' : `#${new URLSearchParams({ save: saveId })}`;
    await tabs.create({ url: runtime.getURL('/files.html') + hash });
}

/** The id of the file that the page was opened to save, from its address, or `null`. */
export function fileToSave(hash: string): string | null {
    return new URLSearchParams(hash.replace(/^#/, '')).get('save') || null;
}
