import { svelte } from '@sveltejs/vite-plugin-svelte';
import { defineConfig } from 'vitest/config';

// The unit tests don't need SvelteKit's plugins, so they don't load vite.config.ts. Component tests mount Svelte's
// browser build in jsdom, so the components they mount use nothing from `$app`.
export default defineConfig({
    plugins: [svelte()],
    resolve: process.env.VITEST ? { conditions: ['browser'] } : undefined,
    test: {
        include: ['test/**/*.test.ts'],
        setupFiles: ['test/setup.ts'],
        server: {
            deps: {
                // The web app gets Bits UI through @passel/ui, so the Svelte plugin doesn't know to compile its
                // .svelte files; inlining it hands them to the plugin.
                inline: ['bits-ui'],
            },
        },
    },
});
