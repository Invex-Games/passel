/**
 * Material 3's shape scale: corner radii in px (dp in the app). Cards and sheets take the large end; buttons and
 * the floating action button are full pills.
 */
export const shapeScale = {
    none: 0,
    extraSmall: 4,
    small: 8,
    medium: 12,
    large: 16,
    largeIncreased: 20,
    extraLarge: 28,
    extraLargeIncreased: 32,
    extraExtraLarge: 48,
    /** A full pill: half the height of anything Passel draws, and more. */
    full: 9999,
} as const satisfies Record<string, number>;

export type ShapeRole = keyof typeof shapeScale;
