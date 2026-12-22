import { describe, expect, it } from 'vitest';
import { carriesFiles, droppedFiles, pastedFiles } from '../src/components/file-input.ts';
import { transfer } from './transfer.ts';

const file = (name: string) => new File(['x'], name);

describe('files from a drag or the clipboard', () => {
    it('tells a drag of files from one of text or a link', () => {
        expect(carriesFiles(transfer({ files: [file('a.txt')] }))).toBe(true);
        expect(carriesFiles(transfer({ text: 'https://example.com' }))).toBe(false);
        expect(carriesFiles(null)).toBe(false);
    });

    it('takes every file of a drop, and counts the folders apart', () => {
        const [a, b] = [file('a.txt'), file('b.txt')];
        expect(droppedFiles(transfer({ files: [a, b] }))).toEqual({ files: [a, b], folders: 0 });
        expect(droppedFiles(transfer({ files: [a, file('Holiday'), b], folders: ['Holiday'] }))).toEqual({ files: [a, b], folders: 1 });
        expect(droppedFiles(null)).toEqual({ files: [], folders: 0 });
    });

    it('takes a pasted picture, and copied files, with or without their names as text', () => {
        const [a, b] = [file('a.txt'), file('b.txt')];
        expect(pastedFiles(transfer({ files: [a] }))).toEqual([a]);
        expect(pastedFiles(transfer({ files: [a, b], text: 'a.txt\rb.txt' }))).toEqual([a, b]);
    });

    it('leaves a paste of text alone, even when a picture of the text comes with it', () => {
        expect(pastedFiles(transfer({ text: 'hello' }))).toEqual([]);
        expect(pastedFiles(transfer({ files: [file('image.png')], text: 'Total\t42' }))).toEqual([]);
        expect(pastedFiles(null)).toEqual([]);
    });
});
