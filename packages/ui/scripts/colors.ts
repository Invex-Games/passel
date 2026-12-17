// Computes Material 3's colour roles from the seed with @material/material-color-utilities. Only the generator and
// the tests run this; the apps read the results from the generated src/tokens/colors.g.ts, so they never load the
// colour library themselves.

import {
    argbFromHex,
    DynamicScheme,
    Hct,
    hexFromArgb,
    MaterialDynamicColors,
    SchemeExpressive,
    SchemeTonalSpot,
    SchemeVibrant,
} from '@material/material-color-utilities';
import { scheme, seed } from '../src/tokens/seed.ts';

/** Roles the scheme has that aren't in the library's list of every colour for the 2025 spec. */
const extraRoles = ['surface_variant', 'surface_tint', 'shadow', 'scrim'];

/** `primary_container` to `primaryContainer`, the name of the scheme's getter. */
export const camelCase = (name: string): string => name.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase());

const variants = {
    vibrant: SchemeVibrant,
    expressive: SchemeExpressive,
    tonalSpot: SchemeTonalSpot,
} as const;

export function createScheme(isDark: boolean): DynamicScheme {
    const Variant = variants[scheme.variant];

    return new Variant(Hct.fromInt(argbFromHex(seed)), isDark, scheme.contrastLevel, scheme.specVersion);
}

/** Every role's name, in the library's order, then the extra roles. */
export function roleNames(): string[] {
    const names = new MaterialDynamicColors().allColors.map(c => c.name);

    return [...names, ...extraRoles.filter(n => !names.includes(n))].map(camelCase);
}

/** The roles for one mode, as lower-case `#rrggbb` hex, keyed by camel-case role name. */
export function computeRoles(isDark: boolean): Record<string, string> {
    const dynamicScheme = createScheme(isDark) as unknown as Record<string, number>;

    return Object.fromEntries(
        roleNames().map(name => {
            const argb = dynamicScheme[name];

            if (typeof argb !== 'number') {
                throw new Error(`The colour scheme has no role called ${name}`);
            }

            return [name, hexFromArgb(argb)];
        }),
    );
}
