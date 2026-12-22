import { describe, expect, it } from 'vitest';
import { fileType, fileTypeLabel } from '../src/components/file-type.ts';

describe('fileType', () => {
    it.each([
        ['photo', 'image/heic', 'image'],
        ['clip.mov', 'video/quicktime', 'video'],
        ['song', 'audio/mpeg', 'audio'],
        ['menu', 'application/pdf', 'pdf'],
        ['photos.zip', 'application/zip', 'archive'],
        ['backup', 'application/gzip', 'archive'],
        ['notes', 'text/plain', 'document'],
        ['firmware', 'application/octet-stream', 'other'],
    ])('reads %s, %s, as %s', (name, mediaType, type) => {
        expect(fileType({ name, mediaType })).toBe(type);
    });

    it('takes the name’s word where the content only says a zip, text or nothing', () => {
        expect(fileType({ name: 'Budget.XLSX', mediaType: 'application/zip' })).toBe('spreadsheet');
        expect(fileType({ name: 'talk.pptx', mediaType: 'application/zip' })).toBe('presentation');
        expect(fileType({ name: 'people.csv', mediaType: 'text/plain' })).toBe('spreadsheet');
        expect(fileType({ name: 'old.doc', mediaType: 'application/octet-stream' })).toBe('document');
    });

    it('takes the content’s word over the name', () => {
        expect(fileType({ name: 'really-a-photo.pdf', mediaType: 'image/png' })).toBe('image');
    });

    it('goes by the name alone before a file is uploaded', () => {
        expect(fileType({ name: 'holiday.jpg' })).toBe('image');
        expect(fileType({ name: '.zip' })).toBe('other');
        expect(fileType({ name: 'constructor.toString' })).toBe('other');
    });

    it('says nothing about a file it can’t place', () => {
        expect(fileTypeLabel('pdf')).toBe('PDF');
        expect(fileTypeLabel('other')).toBeNull();
    });
});
