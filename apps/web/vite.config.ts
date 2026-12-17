import adapter from '@sveltejs/adapter-static';
import tailwindcss from '@tailwindcss/vite';
import { withPwa } from '@vite-pwa/sveltekit';
import { defineConfig, loadEnv } from 'vite';

/** Where the dev server sends `/api` when PASSEL_API_URL isn't set: the stub API's default port. */
const defaultApiUrl = 'http://localhost:5080';

export default defineConfig(({ mode }) => {
    const env = loadEnv(mode, process.cwd(), 'PASSEL_');

    return {
        plugins: [
            tailwindcss(),
            withPwa(
                {
                    // Every page is prerendered as a shell and runs in the browser ([0004]).
                    adapter: adapter(),
                },
                {
                    strategies: 'generateSW',
                    registerType: 'autoUpdate',
                    manifest: {
                        name: 'Passel',
                        short_name: 'Passel',
                        description: 'Send links, notes and files between your own devices',
                        theme_color: '#00a9fd',
                        background_color: '#f4f6ff',
                        display: 'standalone',
                        icons: [
                            { src: '/icons/icon-256.png', sizes: '256x256', type: 'image/png' },
                            { src: '/icons/icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'any' },
                        ],
                    },
                    generateSW: {
                        // The app shell works offline; the API never comes from the cache.
                        navigateFallback: '/',
                        navigateFallbackDenylist: [/^\/api(\/|$)/],
                    },
                },
            ),
        ],
        server: {
            // The browser calls relative /api paths, so the app and the API share an origin as in production
            // ([0003]). PR 6's AppHost sets PASSEL_API_URL to the API's address.
            proxy: {
                '/api': {
                    target: env.PASSEL_API_URL || defaultApiUrl,
                    changeOrigin: true,
                    secure: false,
                },
            },
        },
    };
});
