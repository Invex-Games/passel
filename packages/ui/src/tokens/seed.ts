/**
 * Passel's brand seed, derived once from `resources/icon-512.png` with the Material colour utilities' quantiser and
 * scorer (`scripts/derive-seed.ts`), and recorded in AGENTS.md's Design convention. Every colour role comes from it.
 */
export const seed = '#00AAFF';

/**
 * How the colour roles are computed from the seed: one scheme variant, one version of the colour spec, standard
 * contrast. Vibrant on the 2025 spec keeps the brand blue as the primary container and tints the surfaces, which
 * is the bold Material You look the Design section asks for; the 2021 spec's surfaces are close to grey.
 * Changing either value and running `npm run generate` recomputes every output.
 */
export const scheme = {
    variant: 'vibrant',
    specVersion: '2025',
    contrastLevel: 0,
} as const;
