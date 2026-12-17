import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compile } from 'tailwindcss';
import { beforeAll, describe, expect, it } from 'vitest';
import { focusRing } from '../src/components/focus.ts';

const require = createRequire(import.meta.url);
const themeDirectory = fileURLToPath(new URL('../src/theme/', import.meta.url));

/** Resolves the imports an app's stylesheet makes, the way Vite would. The font's CSS is left out. */
async function loadStylesheet(id: string, base: string) {
    if (id === '@fontsource-variable/roboto-flex') {
        return { path: id, base, content: '' };
    }

    const path =
        id === 'tailwindcss'
            ? require.resolve('tailwindcss/index.css')
            : id === '@passel/ui/theme.css'
              ? join(themeDirectory, 'theme.css')
              : id.startsWith('tailwindcss/')
                ? require.resolve(id)
                : join(base, id);

    return { path, base: dirname(path), content: readFileSync(path, 'utf8') };
}

let css = '';

beforeAll(async () => {
    const compiler = await compile('@import "tailwindcss";\n@import "@passel/ui/theme.css";\n', {
        base: themeDirectory,
        loadStylesheet,
    });

    css = compiler.build([
        'bg-primary-container',
        'text-on-primary-container',
        'bg-surface-container-high',
        'text-display-large',
        'rounded-xl',
        'rounded-full',
        'font-sans',
        'ease-emphasized-decelerate',
        'bg-blue-500',
        'text-red-600',
        ...focusRing.split(' '),
    ]);
});

/** The declarations of one utility's rule. */
function rule(className: string): string {
    const match = new RegExp(`\\.${className.replace(/[-]/g, '\\-')} \\{([^}]*)\\}`).exec(css);

    return match?.[1] ?? '';
}

describe('the Tailwind theme', () => {
    it('maps colour utilities to the Material roles', () => {
        expect(rule('bg-primary-container')).toContain('background-color: var(--md-sys-color-primary-container)');
        expect(rule('text-on-primary-container')).toContain('color: var(--md-sys-color-on-primary-container)');
        expect(rule('bg-surface-container-high')).toContain('var(--md-sys-color-surface-container-high)');
    });

    it('has no raw colours', () => {
        expect(rule('bg-blue-500')).toBe('');
        expect(rule('text-red-600')).toBe('');
    });

    it('maps the type scale, the shapes and the easing', () => {
        expect(rule('text-display-large')).toContain('font-size: var(--md-sys-typescale-display-large-size)');
        expect(rule('text-display-large')).toContain('line-height: var(--tw-leading, var(--md-sys-typescale-display-large-line-height))');
        expect(rule('rounded-xl')).toContain('border-radius: var(--md-sys-shape-corner-extra-large)');
        expect(rule('font-sans')).toContain('var(--md-sys-typescale-font)');
        expect(rule('ease-emphasized-decelerate')).toContain('var(--md-sys-motion-easing-emphasized-decelerate)');
    });

    it('draws a solid focus ring, which outline-none would otherwise hide', () => {
        // outline-none sets --tw-outline-style to none, and outline-3 reads it, so the ring must set the style itself.
        const solid = /\.focus-visible\\:outline-solid:focus-visible \{[^}]*--tw-outline-style: solid/.exec(css);
        expect(solid).not.toBeNull();
    });

    it('keeps the tokens in the stylesheet', () => {
        expect(css).toContain('--md-sys-color-primary-container: #00a9fd;');
    });
});
