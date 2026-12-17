import { describe, expect, it } from 'vitest';
import { svelteSpring } from '../src/motion.ts';
import { springs } from '../src/tokens/motion.ts';

/** Steps a spring from 0 to 1 the way Svelte's `Spring` does, one 60 fps frame at a time. */
function simulate(options: { stiffness: number; damping: number }, frames = 600) {
    let last = 0;
    let current = 0;
    let peak = 0;
    let settledAt = -1;
    for (let frame = 0; frame < frames; frame++) {
        const velocity = current - last;
        const acceleration = options.stiffness * (1 - current) - options.damping * velocity;
        last = current;
        current += velocity + acceleration;
        peak = Math.max(peak, current);
        if (settledAt < 0 && Math.abs(1 - current) < 0.001 && Math.abs(current - last) < 0.001) settledAt = frame;
    }
    return { peak, settledAt };
}

const spatial = ['fastSpatial', 'defaultSpatial', 'slowSpatial'] as const;

describe('svelteSpring', () => {
    it('converts per second to per frame', () => {
        expect(svelteSpring({ dampingRatio: 0.5, stiffness: 900 })).toEqual({ stiffness: 0.25, damping: 0.5 });
    });

    it.each(spatial)('steps %s with a little overshoot, settling within a second', (role) => {
        const { peak, settledAt } = simulate(svelteSpring(springs[role]));
        expect(peak).toBeGreaterThan(1);
        expect(peak).toBeLessThan(1.25);
        expect(settledAt).toBeGreaterThan(0);
        expect(settledAt).toBeLessThan(60);
    });

    it.each(['fastEffects', 'defaultEffects', 'slowEffects'] as const)('refuses %s, which is too stiff to step', (role) => {
        expect(() => svelteSpring(springs[role])).toThrow(RangeError);
    });
});
