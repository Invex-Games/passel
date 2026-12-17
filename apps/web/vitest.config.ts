import { defineConfig } from 'vitest/config';

// The unit tests don't need SvelteKit's plugins, so they don't load vite.config.ts.
export default defineConfig({
    test: {
        include: ['test/**/*.test.ts'],
    },
});
