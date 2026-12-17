import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { renderAll, repositoryRoot } from '../scripts/render.ts';

const outputs = [...renderAll()];

describe('the generated files', () => {
    it('are byte-identical when rendered twice', () => {
        expect([...renderAll()]).toEqual(outputs);
    });

    it.each(outputs)('%s is up to date (run `npm run generate` in packages/ui if not)', (path, expected) => {
        const committed = readFileSync(join(repositoryRoot, path), 'utf8');

        expect(committed).toBe(expected);
    });

    it.each(outputs)('%s has LF line endings and ends with one newline', (_, content) => {
        expect(content).not.toContain('\r');
        expect(content.endsWith('\n') && !content.endsWith('\n\n')).toBe(true);
    });
});
