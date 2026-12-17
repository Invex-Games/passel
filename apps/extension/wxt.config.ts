import { svelte } from '@sveltejs/vite-plugin-svelte';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'wxt';
import { apiOrigin, manifestKey } from './src/config.ts';

// WXT loads the .env files into process.env before it calls these functions.
const origin = (mode: string) => apiOrigin(mode, process.env.WXT_PASSEL_API_URL);

export default defineConfig({
    manifest: ({ mode }) => ({
        name: 'Passel',
        description: 'Send links, notes and files between your own devices',
        key: manifestKey,
        action: { default_title: 'Passel' },
        // The popup calls the API directly. With a host permission for its origin, the API needs no CORS.
        host_permissions: [`${origin(mode)}/*`],
    }),
    vite: ({ mode }) => ({
        plugins: [svelte(), tailwindcss()],
        define: {
            __PASSEL_API_ORIGIN__: JSON.stringify(origin(mode)),
        },
    }),
    // `wxt dev` builds and watches; load .output/chrome-mv3-dev unpacked in Chrome rather than having WXT launch one.
    webExt: { disabled: true },
});
