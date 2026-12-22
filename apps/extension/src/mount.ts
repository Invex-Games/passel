// Starts one of the extension's pages: the popup, or the page in a tab.

import { mount } from 'svelte';
import { browser } from 'wxt/browser';
import Popup from '../entrypoints/popup/Popup.svelte';
import { startErrorReporting } from './error-reporting.ts';

/** Mounts the app in the page's `#app`. `inTab` says the page is in a tab, which stays open, rather than the popup. */
export function mountPassel({ inTab }: { readonly inTab: boolean }): void {
    // Before the app mounts, so an error while it starts is reported too.
    startErrorReporting({
        production: import.meta.env.PROD,
        version: browser.runtime.getManifest().version,
        apiOrigin: __PASSEL_API_ORIGIN__,
        origin: window.location.origin,
        target: window,
    });
    mount(Popup, { target: document.getElementById('app')!, props: { inTab } });
}
