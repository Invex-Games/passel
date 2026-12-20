import { svelte } from '@sveltejs/vite-plugin-svelte';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'wxt';
import { apiOrigin, authScheme, manifestKey } from './src/config.ts';
import { sendTabCommand } from './src/send-targets.ts';

// WXT loads the .env files into process.env before it calls these functions.
const origin = (mode: string) => apiOrigin(mode, process.env.WXT_PASSEL_API_URL);
const auth = (mode: string) => authScheme(mode, process.env.WXT_PASSEL_AUTH);

export default defineConfig({
    manifest: ({ mode }) => ({
        name: 'Passel',
        description: 'Send links, notes and files between your own devices',
        key: manifestKey,
        action: { default_title: 'Passel' },
        // The popup and the background service worker call the API directly. With a host permission for its origin,
        // the API needs no CORS.
        host_permissions: [`${origin(mode)}/*`],
        // contextMenus: the right-click items that send a page, a link or a selection. activeTab: the URL and title
        // of the tab the popup opened on or the command was pressed on, and of no other tab. identity: Google's
        // sign-in window (launchWebAuthFlow). storage: the sign-in's tokens, shared by the popup and the worker.
        permissions: ['contextMenus', 'activeTab', 'identity', 'storage'],
        commands: {
            // Chrome lets the user change the keys at chrome://extensions/shortcuts.
            [sendTabCommand]: {
                suggested_key: { default: 'Alt+Shift+S' },
                description: 'Send this tab to Passel',
            },
        },
    }),
    vite: ({ mode }) => ({
        plugins: [svelte(), tailwindcss()],
        define: {
            __PASSEL_API_ORIGIN__: JSON.stringify(origin(mode)),
            __PASSEL_AUTH__: JSON.stringify(auth(mode)),
        },
    }),
    // `wxt dev` builds and watches; load .output/chrome-mv3-dev unpacked in Chrome rather than having WXT launch one.
    webExt: { disabled: true },
});
