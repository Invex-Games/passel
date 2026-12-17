// Renders every output generated from the tokens. Each output is a pure function of the token data and the
// computed colour roles, so the same tokens always give byte-identical files: `npm run generate` writes them, and
// test/generated.test.ts fails when a committed file differs from what this renders.

import { fileURLToPath } from 'node:url';
import { durations, easings, springs } from '../src/tokens/motion.ts';
import { scheme, seed } from '../src/tokens/seed.ts';
import { shapeScale } from '../src/tokens/shape.ts';
import { fontFamily, typeScale } from '../src/tokens/typography.ts';
import { computeRoles } from './colors.ts';

/** The repository's root, which every output path is relative to. */
export const repositoryRoot = fileURLToPath(new URL('../../../', import.meta.url));

const notice = 'Written by `npm run generate` in packages/ui, from the tokens in packages/ui/src/tokens. Do not edit.';

/** `primaryContainer` to `primary-container`. */
const kebabCase = (name: string): string => name.replace(/[A-Z]/g, c => `-${c.toLowerCase()}`);

/** px to rem, at the browser's default 16 px, without trailing zeros. */
const rem = (px: number): string => (px === 0 ? '0' : `${round(px / 16)}rem`);

/** Rounds to 4 decimal places, so the output never depends on floating-point noise. */
const round = (n: number): number => Math.round(n * 10_000) / 10_000;

const cubic = ([x1, y1, x2, y2]: readonly number[]): string => `cubic-bezier(${x1}, ${y1}, ${x2}, ${y2})`;

const lines = (...parts: (string | string[])[]): string => `${parts.flat().join('\n')}\n`;

export interface Roles {
    readonly light: Record<string, string>;
    readonly dark: Record<string, string>;
}

export function computeAllRoles(): Roles {
    return { light: computeRoles(false), dark: computeRoles(true) };
}

// ---- src/tokens/colors.g.ts ------------------------------------------------------------------------------------

function renderColorsTs(roles: Roles): string {
    const mode = (name: string, values: Record<string, string>): string[] => [
        `    ${name}: {`,
        ...Object.entries(values).map(([role, hex]) => `        ${role}: '${hex}',`),
        '    },',
    ];

    return lines(
        `// ${notice}`,
        '',
        '/**',
        ` * Material 3's colour roles, computed from the seed ${seed} with the ${scheme.variant} scheme variant on the`,
        ` * ${scheme.specVersion} colour spec, as \`#rrggbb\` hex.`,
        ' */',
        'export const colors = {',
        mode('light', roles.light),
        mode('dark', roles.dark),
        '} as const;',
        '',
        'export type ColorRole = keyof typeof colors.light;',
    );
}

// ---- src/theme/tokens.css --------------------------------------------------------------------------------------

function colorDeclarations(values: Record<string, string>, indent: string): string[] {
    return Object.entries(values).map(([role, hex]) => `${indent}--md-sys-color-${kebabCase(role)}: ${hex};`);
}

function renderTokensCss(roles: Roles): string {
    const type = Object.entries(typeScale).flatMap(([role, style]) => {
        const name = `--md-sys-typescale-${kebabCase(role)}`;

        return [
            `  ${name}-size: ${rem(style.size)};`,
            `  ${name}-line-height: ${rem(style.lineHeight)};`,
            `  ${name}-weight: ${style.weight};`,
            `  ${name}-tracking: ${rem(style.tracking)};`,
        ];
    });

    const font = [fontFamily.web, ...fontFamily.fallback]
        .map(f => (/[\s]/.test(f) ? `"${f}"` : f))
        .join(', ');

    return lines(
        `/* ${notice} */`,
        '',
        '/*',
        ` * Material 3's design tokens as CSS custom properties. The colour roles come from the seed ${seed}; light is`,
        ' * the default, dark follows prefers-color-scheme, and data-theme="light" or "dark" on the root element',
        ' * overrides both.',
        ' */',
        '',
        ':root {',
        '  color-scheme: light dark;',
        colorDeclarations(roles.light, '  '),
        '',
        `  --md-sys-typescale-font: ${font};`,
        type,
        '',
        Object.entries(shapeScale).map(
            ([role, px]) => `  --md-sys-shape-corner-${kebabCase(role)}: ${role === 'full' ? '9999px' : rem(px)};`,
        ),
        '',
        Object.entries(durations).map(([role, ms]) => `  --md-sys-motion-duration-${kebabCase(role)}: ${ms}ms;`),
        Object.entries(easings).map(([role, points]) => `  --md-sys-motion-easing-${kebabCase(role)}: ${cubic(points)};`),
        '}',
        '',
        '@media (prefers-color-scheme: dark) {',
        '  :root:not([data-theme="light"]) {',
        colorDeclarations(roles.dark, '    '),
        '  }',
        '}',
        '',
        ':root[data-theme="dark"] {',
        '  color-scheme: dark;',
        colorDeclarations(roles.dark, '  '),
        '}',
        '',
        ':root[data-theme="light"] {',
        '  color-scheme: light;',
        '}',
    );
}

// ---- src/theme/theme.css ---------------------------------------------------------------------------------------

/** Material's shape names to Tailwind's radius names, so `rounded-xl` is Material's extra-large corner. */
const radiusNames: Partial<Record<keyof typeof shapeScale, string>> = {
    extraSmall: 'xs',
    small: 'sm',
    medium: 'md',
    large: 'lg',
    largeIncreased: 'lg-increased',
    extraLarge: 'xl',
    extraLargeIncreased: 'xl-increased',
    extraExtraLarge: '2xl',
};

function renderThemeCss(roles: Roles): string {
    const text = Object.keys(typeScale).flatMap(role => {
        const name = kebabCase(role);
        const source = `--md-sys-typescale-${name}`;

        return [
            `  --text-${name}: var(${source}-size);`,
            `  --text-${name}--line-height: var(${source}-line-height);`,
            `  --text-${name}--letter-spacing: var(${source}-tracking);`,
            `  --text-${name}--font-weight: var(${source}-weight);`,
        ];
    });

    return lines(
        `/* ${notice} */`,
        '',
        '/*',
        " * Passel's theme for Tailwind CSS v4. Import it after Tailwind:",
        ' *',
        ' *   @import "tailwindcss";',
        ' *   @import "@passel/ui/theme.css";',
        ' *',
        ' * Utilities then name Material 3 roles (bg-primary-container, text-on-surface, text-display-large,',
        ' * rounded-xl, ease-emphasized-decelerate). Tailwind\'s own palette, type sizes and radii are cleared, so a',
        ' * raw colour such as bg-blue-500 does not exist. The theme is inline: utilities use the custom properties',
        ' * directly, so dark mode switches them at runtime.',
        ' */',
        '',
        '@import "@fontsource-variable/roboto-flex";',
        '@import "./tokens.css";',
        '',
        '@theme inline {',
        '  --color-*: initial;',
        Object.keys(roles.light).map(role => `  --color-${kebabCase(role)}: var(--md-sys-color-${kebabCase(role)});`),
        '',
        '  --font-sans: var(--md-sys-typescale-font);',
        '',
        '  --text-*: initial;',
        text,
        '',
        '  --radius-*: initial;',
        Object.entries(radiusNames).map(
            ([role, name]) => `  --radius-${name}: var(--md-sys-shape-corner-${kebabCase(role)});`,
        ),
        '',
        '  --ease-*: initial;',
        Object.keys(easings).map(role => `  --ease-${kebabCase(role)}: var(--md-sys-motion-easing-${kebabCase(role)});`),
        '}',
    );
}

// ---- apps/mobile/lib/theme/passel_tokens.g.dart ----------------------------------------------------------------

const dartColor = (hex: string): string => `Color(0xFF${hex.slice(1).toUpperCase()})`;

/**
 * A Dart constant declaration, laid out as `dart format` lays it out: on one line when it fits in 80 columns,
 * otherwise one argument per line with a trailing comma.
 */
function dartConst(type: string, name: string, constructor: string, args: string[]): string[] {
    const oneLine = `  static const ${type} ${name} = ${constructor}(${args.join(', ')});`;

    return oneLine.length <= 80
        ? [oneLine]
        : [`  static const ${type} ${name} = ${constructor}(`, ...args.map(a => `    ${a},`), '  );'];
}

/** A Dart double literal: always with a decimal point, so the file reads the same whatever the value. */
const dartDouble = (n: number): string => (Number.isInteger(n) ? `${n}.0` : `${round(n)}`);

function renderDart(roles: Roles): string {
    const colorClass = (name: string, doc: string, values: Record<string, string>): string[] => [
        `/// ${doc}`,
        `abstract final class ${name} {`,
        ...Object.entries(values).map(([role, hex]) => `  static const Color ${role} = ${dartColor(hex)};`),
        '}',
        '',
    ];

    return lines(
        `// ${notice}`,
        '//',
        "// Passel's design tokens for the Flutter app, as constants. The colour roles were computed once, in",
        "// packages/ui, with the Material colour utilities; don't recompute them with Dart's colour library.",
        '',
        "import 'dart:ui' show Color;",
        '',
        `/// The brand seed, from the Passel icon. The fallback when dynamic colour isn't available.`,
        `const Color passelSeed = ${dartColor(seed.toLowerCase())};`,
        '',
        colorClass(
            'PasselColorsLight',
            `The light colour roles: the ${scheme.variant} scheme variant on the ${scheme.specVersion} colour spec.`,
            roles.light,
        ),
        colorClass(
            'PasselColorsDark',
            `The dark colour roles: the ${scheme.variant} scheme variant on the ${scheme.specVersion} colour spec.`,
            roles.dark,
        ),
        '/// One role of the type scale. Sizes, line heights and tracking are in logical pixels.',
        'final class PasselTypeStyle {',
        '  const PasselTypeStyle({',
        '    required this.size,',
        '    required this.lineHeight,',
        '    required this.weight,',
        '    required this.tracking,',
        '  });',
        '',
        '  final double size;',
        '  final double lineHeight;',
        '  final int weight;',
        '  final double tracking;',
        '}',
        '',
        "/// The type face: Roboto Flex, bundled with the app.",
        `const String passelFontFamily = '${fontFamily.app}';`,
        '',
        "/// Material 3's type scale.",
        'abstract final class PasselTypeScale {',
        Object.entries(typeScale).flatMap(([role, s]) =>
            dartConst('PasselTypeStyle', role, 'PasselTypeStyle', [
                `size: ${dartDouble(s.size)}`,
                `lineHeight: ${dartDouble(s.lineHeight)}`,
                `weight: ${s.weight}`,
                `tracking: ${dartDouble(s.tracking)}`,
            ]),
        ),
        '}',
        '',
        "/// Material 3's shape scale: corner radii in logical pixels.",
        'abstract final class PasselShape {',
        Object.entries(shapeScale).map(([role, px]) => `  static const double ${role} = ${dartDouble(px)};`),
        '}',
        '',
        '/// A spring from the expressive motion scheme, for a mass of 1:',
        '/// `SpringDescription.withDampingRatio(mass: 1, stiffness: s.stiffness, ratio: s.dampingRatio)`.',
        'final class PasselSpring {',
        '  const PasselSpring({required this.dampingRatio, required this.stiffness});',
        '',
        '  final double dampingRatio;',
        '  final double stiffness;',
        '}',
        '',
        "/// A cubic Bézier easing curve, as Flutter's `Cubic(x1, y1, x2, y2)` takes it.",
        'final class PasselEasing {',
        '  const PasselEasing(this.x1, this.y1, this.x2, this.y2);',
        '',
        '  final double x1;',
        '  final double y1;',
        '  final double x2;',
        '  final double y2;',
        '}',
        '',
        "/// Material 3's expressive motion: springs, durations and easing curves.",
        'abstract final class PasselMotion {',
        Object.entries(springs).flatMap(([role, s]) =>
            dartConst('PasselSpring', role, 'PasselSpring', [
                `dampingRatio: ${dartDouble(s.dampingRatio)}`,
                `stiffness: ${dartDouble(s.stiffness)}`,
            ]),
        ),
        '',
        Object.entries(durations).map(
            ([role, ms]) => `  static const Duration ${role} = Duration(milliseconds: ${ms});`,
        ),
        '',
        Object.entries(easings).flatMap(([role, p]) =>
            dartConst('PasselEasing', role, 'PasselEasing', p.map(dartDouble)),
        ),
        '}',
    );
}

// ---- All outputs -----------------------------------------------------------------------------------------------

/** Every generated file, keyed by its path relative to the repository root, with `/` separators. */
export function renderAll(roles: Roles = computeAllRoles()): Map<string, string> {
    return new Map([
        ['packages/ui/src/tokens/colors.g.ts', renderColorsTs(roles)],
        ['packages/ui/src/theme/tokens.css', renderTokensCss(roles)],
        ['packages/ui/src/theme/theme.css', renderThemeCss(roles)],
        ['apps/mobile/lib/theme/passel_tokens.g.dart', renderDart(roles)],
    ]);
}
