import { hexFromArgb } from '@material/material-color-utilities';
import { describe, expect, it } from 'vitest';
import { deriveSeed } from '../scripts/derive-seed.ts';
import { seed } from '../src/tokens/seed.ts';

describe('the seed', () => {
    it('is what the quantiser and scorer derive from the icon', () => {
        expect(hexFromArgb(deriveSeed()).toUpperCase()).toBe(seed);
    });
});
