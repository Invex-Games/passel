import { describe, expect, it } from 'vitest';
import { shapeScale } from '../src/tokens/shape.ts';
import { durations, springs } from '../src/tokens/motion.ts';
import { typeScale } from '../src/tokens/typography.ts';

describe('the type scale', () => {
    it.each(['display', 'headline', 'title', 'body', 'label'])('gets smaller from large to small in %s', group => {
        const sizes = ['Large', 'Medium', 'Small'].map(s => typeScale[`${group}${s}` as keyof typeof typeScale].size);

        expect([...sizes].sort((a, b) => b - a)).toEqual(sizes);
    });

    it('never sets a line height below the size', () => {
        for (const style of Object.values(typeScale)) {
            expect(style.lineHeight).toBeGreaterThanOrEqual(style.size);
        }
    });
});

describe('the shape scale', () => {
    it('grows from none to full', () => {
        const radii = Object.values(shapeScale);

        expect([...radii].sort((a, b) => a - b)).toEqual(radii);
    });
});

describe('the motion', () => {
    it('never overshoots on effects springs', () => {
        for (const role of ['fastEffects', 'defaultEffects', 'slowEffects'] as const) {
            expect(springs[role].dampingRatio).toBe(1);
        }
    });

    it('gets slower from fast to slow', () => {
        expect(springs.fastSpatial.stiffness).toBeGreaterThan(springs.defaultSpatial.stiffness);
        expect(springs.defaultSpatial.stiffness).toBeGreaterThan(springs.slowSpatial.stiffness);
        expect(Object.values(durations)).toEqual([...Object.values(durations)].sort((a, b) => a - b));
    });
});
