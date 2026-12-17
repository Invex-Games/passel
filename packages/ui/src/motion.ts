import type { SpringToken } from './tokens/motion.ts';

/** The options Svelte's `Spring` takes: a stiffness and a damping per frame at 60 frames a second. */
export interface SvelteSpringOptions {
    readonly stiffness: number;
    readonly damping: number;
}

/**
 * Converts a Material spring (a damping ratio and a stiffness in s⁻², for a mass of 1) to Svelte's `Spring`
 * options. Svelte steps the spring once per 1/60 s frame and measures velocity per frame, so its stiffness is
 * k / 60² and its damping is the damping coefficient 2ζ√k / 60.
 *
 * Svelte's one step per frame is only stable for soft springs, which Material's spatial springs are. Its effects
 * springs (stiffness 800 and more, critically damped) are not: they throw here, and colour and opacity changes
 * use CSS transitions with the duration tokens instead.
 */
export function svelteSpring(token: SpringToken): SvelteSpringOptions {
    const stiffness = token.stiffness / 3600;
    const damping = (2 * token.dampingRatio * Math.sqrt(token.stiffness)) / 60;
    if (stiffness + damping >= 1)
        throw new RangeError('This spring is too stiff for Svelte to step once a frame: use a CSS transition');
    return { stiffness, damping };
}
