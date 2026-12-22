// The rules for files that the clients share: the limits, the name a file is sent with, and how its size reads.

import { truncate } from './client-errors.ts';
import { isBlank } from './types.ts';

/** The largest file the API takes: 100 MB, in bytes. */
export const maxFileSize = 104_857_600;

/** The API's longest file name, in UTF-16 code units. */
export const maxFileNameLength = 255;

// What the API refuses in a name: a path's separators, and control characters (.NET's `char.IsControl`).
const refusedInName = /[/\\\u0000-\u001f\u007f-\u009f]/g;

/**
 * The name to send a file with: its own, with the few characters the API refuses replaced by `_`, and cut to 255
 * code units before its extension. So a file is never uploaded only for its name to be refused.
 */
export function uploadName(name: string): string {
    const clean = name.replace(refusedInName, '_');
    if (isBlank(clean) || clean === '.' || clean === '..') return 'file';
    if (clean.length <= maxFileNameLength) return truncate(clean, maxFileNameLength);
    const dot = clean.lastIndexOf('.');
    // A long "extension" is only the end of a name that has a dot in it.
    const extension = dot > 0 && clean.length - dot <= 32 ? clean.slice(dot) : '';
    return truncate(clean.slice(0, clean.length - extension.length), maxFileNameLength - extension.length) + extension;
}

const units = ['KB', 'MB', 'GB'] as const;

/** A size for people, such as `178 KB` or `1.5 MB`. Units are binary, as the limits are: 100 MB is 104,857,600 bytes. */
export function formatSize(bytes: number): string {
    if (bytes < 1024) return bytes === 1 ? '1 byte' : `${bytes} bytes`;
    let value = bytes / 1024;
    let unit = 0;
    // By the rounded value, so that a byte under 1 MB reads 1 MB, not 1,024 KB.
    while (Math.round(value) >= 1024 && unit < units.length - 1) {
        value /= 1024;
        unit++;
    }
    return `${value.toLocaleString(undefined, { maximumFractionDigits: value < 9.95 ? 1 : 0 })} ${units[unit]}`;
}

/** What a page or a popup needs to save a file: making an object URL for it, and clicking a link to it. */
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

/** Bytes to save, and the name to save them under. */
export interface SavedFile {
    readonly body: Blob;
    readonly fileName: string;
}

/**
 * Saves a file, as a link with `download` would: the browser puts it in the downloads, and replaces what the
 * device's file system doesn't allow in the name. The object URL is on this page's own origin, so nothing may open
 * it: it is only ever downloaded.
 */
export function saveFile(file: SavedFile, downloader: Downloader = browserDownloader()): void {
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
