/**
 * A spring, as Material 3's expressive motion scheme gives it: a damping ratio (1 is critically damped, lower
 * overshoots) and a stiffness, for a mass of 1. Flutter takes these directly
 * (`SpringDescription.withDampingRatio`); the web converts them for Svelte's `Spring`.
 */
export interface SpringToken {
    readonly dampingRatio: number;
    readonly stiffness: number;
}

/**
 * Material 3's expressive motion scheme. Spatial springs move things (position, size, shape) and may overshoot;
 * effects springs change colour and opacity and never do. Each comes fast, default and slow.
 */
export const springs = {
    fastSpatial: { dampingRatio: 0.6, stiffness: 800 },
    defaultSpatial: { dampingRatio: 0.8, stiffness: 380 },
    slowSpatial: { dampingRatio: 0.8, stiffness: 200 },
    fastEffects: { dampingRatio: 1, stiffness: 3800 },
    defaultEffects: { dampingRatio: 1, stiffness: 1600 },
    slowEffects: { dampingRatio: 1, stiffness: 800 },
} as const satisfies Record<string, SpringToken>;

export type SpringRole = keyof typeof springs;

/**
 * Material 3's duration scale in ms, with its easing curves below, for what a spring can't drive: CSS
 * transitions, and the reduced-motion fallback, which swaps a spring for a short fade.
 */
export const durations = {
    short1: 50,
    short2: 100,
    short3: 150,
    short4: 200,
    medium1: 250,
    medium2: 300,
    medium3: 350,
    medium4: 400,
    long1: 450,
    long2: 500,
    long3: 550,
    long4: 600,
    extraLong1: 700,
    extraLong2: 800,
    extraLong3: 900,
    extraLong4: 1000,
} as const satisfies Record<string, number>;

/** Cubic Bézier control points (x1, y1, x2, y2). */
export const easings = {
    standard: [0.2, 0, 0, 1],
    standardDecelerate: [0, 0, 0, 1],
    standardAccelerate: [0.3, 0, 1, 1],
    emphasizedDecelerate: [0.05, 0.7, 0.1, 1],
    emphasizedAccelerate: [0.3, 0, 0.8, 0.15],
} as const satisfies Record<string, readonly [number, number, number, number]>;
