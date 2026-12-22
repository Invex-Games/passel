// What kind of file a file is, for its icon and the words beside its size. Only a hint for people: nothing opens a
// file by it.

import type { FileItem } from '@passel/core';

export type FileType =
    'image' | 'video' | 'audio' | 'pdf' | 'document' | 'spreadsheet' | 'presentation' | 'archive' | 'other';

const extensions: Record<Exclude<FileType, 'other'>, string> = {
    image: 'avif bmp gif heic heif ico jpeg jpg png svg tif tiff webp',
    video: 'avi m4v mkv mov mp4 mpeg mpg webm wmv',
    audio: 'aac aiff flac m4a mid midi mp3 oga ogg opus wav wma',
    pdf: 'pdf',
    document: 'doc docx epub htm html json log md odt pages rtf tex txt xml yaml yml',
    spreadsheet: 'csv numbers ods tsv xls xlsm xlsx',
    presentation: 'key odp ppt pptx',
    archive: '7z bz2 gz jar rar tar tgz xz zip zst',
};

const byExtension = new Map<string, FileType>(
    Object.entries(extensions).flatMap(([type, list]) => list.split(' ').map((e) => [e, type as FileType] as const)),
);

const archives = new Set(['application/zip', 'application/gzip', 'application/vnd.rar', 'application/x-7z-compressed']);

/** The type that a file's name suggests, or `null` when its extension isn't one the list has. */
function typeByName(name: string): FileType | null {
    const dot = name.lastIndexOf('.');
    return (dot > 0 && byExtension.get(name.slice(dot + 1).toLowerCase())) || null;
}

/**
 * A file's type. The media type comes first, because the API read it from the content. Where the content only says
 * "a zip" (as an Office document is), "text" or nothing at all, the name's extension says more. Without a media
 * type, as before a file is uploaded, only the name counts.
 */
export function fileType({ name, mediaType }: Pick<FileItem, 'name'> & Partial<Pick<FileItem, 'mediaType'>>): FileType {
    const [family] = (mediaType ?? '').split('/', 1);
    if (family === 'image' || family === 'video' || family === 'audio') return family;
    if (mediaType === 'application/pdf') return 'pdf';
    const named = typeByName(name);
    if (named) return named;
    if (family === 'text') return 'document';
    return archives.has(mediaType ?? '') ? 'archive' : 'other';
}

const labels: Record<FileType, string | null> = {
    image: 'Image',
    video: 'Video',
    audio: 'Audio',
    pdf: 'PDF',
    document: 'Document',
    spreadsheet: 'Spreadsheet',
    presentation: 'Presentation',
    archive: 'Archive',
    other: null,
};

/** The type in words, or `null` when there is nothing to say. */
export function fileTypeLabel(type: FileType): string | null {
    return labels[type];
}
