// Works out Passel's brand seed from the icon, with the Material colour utilities' own quantiser and scorer
// (QuantizerCelebi to 128 colours, then Score), the same pipeline as their sourceColorFromImage. The seed was
// derived once and recorded in src/tokens/seed.ts and in AGENTS.md's Design convention; this script is kept so the
// derivation can be checked, and test/seed.test.ts runs it again.
//
//   npm run derive-seed --workspace @passel/ui

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { hexFromArgb, sourceColorFromImageBytes } from '@material/material-color-utilities';
import { PNG } from 'pngjs';

/** The icon the seed comes from. */
export const iconPath = fileURLToPath(new URL('../../../resources/icon-512.png', import.meta.url));

/** The seed, as ARGB, derived from the icon's fully opaque pixels. */
export function deriveSeed(path: string = iconPath): number {
    const png = PNG.sync.read(readFileSync(path));

    return sourceColorFromImageBytes(new Uint8ClampedArray(png.data));
}

if (import.meta.main) {
    console.log(hexFromArgb(deriveSeed()).toUpperCase());
}
