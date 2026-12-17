import { argbFromHex, Contrast, Hct, hexFromArgb } from '@material/material-color-utilities';
import { describe, expect, it } from 'vitest';
import { colors } from '../src/tokens/colors.g.ts';
import { seed } from '../src/tokens/seed.ts';

const modes = ['light', 'dark'] as const;

const tone = (hex: string): number => Hct.fromInt(argbFromHex(hex)).tone;

const contrast = (a: string, b: string): number => Contrast.ratioOfTones(tone(a), tone(b));

/** Text roles and the surfaces they sit on, which Material 3 holds to 4.5:1 at standard contrast. */
const textPairs: [string, string][] = [
    ['onPrimary', 'primary'],
    ['onPrimaryContainer', 'primaryContainer'],
    ['onSecondary', 'secondary'],
    ['onSecondaryContainer', 'secondaryContainer'],
    ['onTertiary', 'tertiary'],
    ['onTertiaryContainer', 'tertiaryContainer'],
    ['onError', 'error'],
    ['onErrorContainer', 'errorContainer'],
    ['onPrimaryFixed', 'primaryFixed'],
    ['onSecondaryFixed', 'secondaryFixed'],
    ['onTertiaryFixed', 'tertiaryFixed'],
    ['inverseOnSurface', 'inverseSurface'],
    ['onBackground', 'background'],
    ...['surface', 'surfaceDim', 'surfaceBright', 'surfaceContainerLowest', 'surfaceContainerLow', 'surfaceContainer',
        'surfaceContainerHigh', 'surfaceContainerHighest'].flatMap((s): [string, string][] => [
        ['onSurface', s],
        ['onSurfaceVariant', s],
    ]),
];

describe('the colour roles', () => {
    it('have the same roles in light and dark', () => {
        expect(Object.keys(colors.dark)).toEqual(Object.keys(colors.light));
    });

    it.each(modes)('are all #rrggbb hex in %s', mode => {
        for (const hex of Object.values(colors[mode])) {
            expect(hex).toMatch(/^#[0-9a-f]{6}$/);
        }
    });

    it('differ between light and dark', () => {
        expect(colors.dark.surface).not.toBe(colors.light.surface);
        expect(tone(colors.dark.surface)).toBeLessThan(20);
        expect(tone(colors.light.surface)).toBeGreaterThan(90);
    });

    it.each(modes)('give text 4.5:1 contrast on its surface in %s', mode => {
        const roles: Record<string, string> = colors[mode];
        const failures = textPairs
            .map(([text, surface]) => ({ text, surface, ratio: contrast(roles[text]!, roles[surface]!) }))
            .filter(p => p.ratio < 4.5);

        expect(failures).toEqual([]);
    });

    it('keep the brand blue as the primary container', () => {
        const brand = Hct.fromInt(argbFromHex(seed));

        for (const mode of modes) {
            const container = Hct.fromInt(argbFromHex(colors[mode].primaryContainer));

            expect(Math.abs(container.hue - brand.hue)).toBeLessThan(5);
            expect(Math.abs(container.chroma - brand.chroma)).toBeLessThan(10);
        }
    });

    it('tint the surfaces with the brand rather than leaving them grey', () => {
        for (const mode of modes) {
            expect(Hct.fromInt(argbFromHex(colors[mode].surfaceContainer)).chroma).toBeGreaterThan(10);
        }
    });

    it('round-trip through the library', () => {
        for (const mode of modes) {
            for (const hex of Object.values(colors[mode])) {
                expect(hexFromArgb(argbFromHex(hex))).toBe(hex);
            }
        }
    });
});
