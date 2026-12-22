import { svelte } from '@sveltejs/vite-plugin-svelte';
import { defineConfig } from 'vitest/config';

export default defineConfig({
    plugins: [svelte()],
    // Component tests mount Svelte's browser build in jsdom.
    resolve: process.env.VITEST ? { conditions: ['browser'] } : undefined,
    test: {
        include: ['test/**/*.test.ts'],
        // Svelte sources that @passel/ui depends on, which Node can't load as they are.
        server: { deps: { inline: ['bits-ui'] } },
    },
});
