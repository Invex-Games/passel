// Files that arrive by drag and drop or from the clipboard, picked apart from everything else those can carry.

/** Whether a drag carries files, rather than text or a link. The files themselves can be read only once dropped. */
export function carriesFiles(data: DataTransfer | null): boolean {
    return data?.types.includes('Files') ?? false;
}

export interface DroppedFiles {
    readonly files: File[];
    /** How many folders were dropped. A folder's bytes can't be read like a file's, so it can't be sent. */
    readonly folders: number;
}

/** The files in a drop. It must be read during the event: the browser empties the drop afterwards. */
export function droppedFiles(data: DataTransfer | null): DroppedFiles {
    const items = [...(data?.items ?? [])].filter((item) => item.kind === 'file');
    const folders = items.filter((item) => item.webkitGetAsEntry()?.isDirectory).length;
    if (folders === 0) return { files: [...(data?.files ?? [])], folders };
    const files = items.filter((item) => !item.webkitGetAsEntry()?.isDirectory).map((item) => item.getAsFile());
    return { files: files.filter((file) => file !== null), folders };
}

/**
 * The files in a paste, or none when it is a paste of text. Text copied from an office app comes with a picture of
 * itself, and pasting that must still paste the text. Copied files come with no text, or on a Mac with their names.
 */
export function pastedFiles(data: DataTransfer | null): File[] {
    const files = [...(data?.files ?? [])];
    if (files.length === 0) return files;
    const names = new Set(files.map((file) => file.name));
    const lines = (data?.getData('text/plain') ?? '').split(/[\r\n]+/).filter((line) => line.trim() !== '');
    return lines.every((line) => names.has(line)) ? files : [];
}
