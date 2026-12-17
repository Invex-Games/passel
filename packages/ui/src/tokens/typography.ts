/** The typeface for every role: Roboto Flex, variable, self-hosted through `@fontsource-variable/roboto-flex`. */
export const fontFamily = {
    /** The family name `@fontsource-variable/roboto-flex` registers. */
    web: 'Roboto Flex Variable',
    /** The family name the Flutter app declares in its `pubspec.yaml`. */
    app: 'Roboto Flex',
    /** The fallbacks on the web, while the font loads or if it can't. */
    fallback: ['Roboto', 'system-ui', 'sans-serif'],
} as const;

/** One role of the type scale. Sizes and line heights are in px (sp in the app); tracking is in px too. */
export interface TypeStyle {
    readonly size: number;
    readonly lineHeight: number;
    readonly weight: number;
    readonly tracking: number;
}

/**
 * Material 3's type scale: display, headline, title, body and label, each large, medium and small. Passel leans on
 * the large sizes; the scale itself is Material's own.
 */
export const typeScale = {
    displayLarge: { size: 57, lineHeight: 64, weight: 400, tracking: -0.25 },
    displayMedium: { size: 45, lineHeight: 52, weight: 400, tracking: 0 },
    displaySmall: { size: 36, lineHeight: 44, weight: 400, tracking: 0 },
    headlineLarge: { size: 32, lineHeight: 40, weight: 400, tracking: 0 },
    headlineMedium: { size: 28, lineHeight: 36, weight: 400, tracking: 0 },
    headlineSmall: { size: 24, lineHeight: 32, weight: 400, tracking: 0 },
    titleLarge: { size: 22, lineHeight: 28, weight: 400, tracking: 0 },
    titleMedium: { size: 16, lineHeight: 24, weight: 500, tracking: 0.15 },
    titleSmall: { size: 14, lineHeight: 20, weight: 500, tracking: 0.1 },
    bodyLarge: { size: 16, lineHeight: 24, weight: 400, tracking: 0.5 },
    bodyMedium: { size: 14, lineHeight: 20, weight: 400, tracking: 0.25 },
    bodySmall: { size: 12, lineHeight: 16, weight: 400, tracking: 0.4 },
    labelLarge: { size: 14, lineHeight: 20, weight: 500, tracking: 0.1 },
    labelMedium: { size: 12, lineHeight: 16, weight: 500, tracking: 0.5 },
    labelSmall: { size: 11, lineHeight: 16, weight: 500, tracking: 0.5 },
} as const satisfies Record<string, TypeStyle>;

export type TypeRole = keyof typeof typeScale;
