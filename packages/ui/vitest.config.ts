import { defineConfig } from 'vitest/config';

export default defineConfig({
    test: {
        include: ['test/**/*.test.ts'],
        server: {
            deps: {
                // @material/material-color-utilities 0.4.0 has relative imports without their `.js` extension, which
                // Node's loader refuses. Inlining it lets Vite resolve them (scripts/register.ts does the same for Node).
                inline: ['@material/material-color-utilities'],
            },
        },
    },
});
