import adapter from '@sveltejs/adapter-static';
import tailwindcss from '@tailwindcss/vite';
import { withPwa } from '@vite-pwa/sveltekit';
import { defineConfig, loadEnv } from 'vite';
import { apiProxyTarget, appVersion } from './src/lib/dev-config.ts';

export default defineConfig(({ mode }) => {
    const env = loadEnv(mode, process.cwd(), 'PASSEL_');

    return {
        define: {
            // The version error reports carry: PASSEL_VERSION when the build sets it, otherwise the package's.
            __PASSEL_VERSION__: JSON.stringify(appVersion(env.PASSEL_VERSION, process.env.npm_package_version)),
        },
        plugins: [
            tailwindcss(),
            withPwa(
                {
                    // Every page is prerendered as a shell and runs in the browser ([0004]).
                    adapter: adapter(),
                },
                {
                    strategies: 'generateSW',
                    // Not autoUpdate, which reloads open tabs and would lose a note being written: a new version
                    // waits until every tab of the app has closed.
                    registerType: 'prompt',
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
        ssr: {
            // The prerendered pages (/privacy and /terms) render @passel/ui's components at build time. The web app
            // gets Bits UI through @passel/ui, so the Svelte plugin doesn't know to compile its .svelte files for SSR, nor
            // the .svelte.js modules of its dependencies, which use runes as they load (the dialog's scroll lock does).
            noExternal: ['bits-ui', 'svelte-toolbelt', 'runed'],
        },
        server: {
            // The browser calls relative /api paths, so the app and the API share an origin as in production
            // ([0003]). The AppHost sets PASSEL_API_URL to the API's address.
            proxy: {
                '/api': {
                    target: apiProxyTarget(env.PASSEL_API_URL),
                    changeOrigin: true,
                    secure: false,
                },
            },
        },
    };
});
