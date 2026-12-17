// Passel's design tokens, as data. The colour roles are generated (src/tokens/colors.g.ts), so importing this
// module never loads the colour library.

export { colors, type ColorRole } from './tokens/colors.g.ts';
export { durations, easings, springs, type SpringRole, type SpringToken } from './tokens/motion.ts';
export { scheme, seed } from './tokens/seed.ts';
export { shapeScale, type ShapeRole } from './tokens/shape.ts';
export { fontFamily, typeScale, type TypeRole, type TypeStyle } from './tokens/typography.ts';
