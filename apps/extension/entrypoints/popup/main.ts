import './popup.css';
import { mount } from 'svelte';
import { browser } from 'wxt/browser';
import { startErrorReporting } from '../../src/error-reporting.ts';
import Popup from './Popup.svelte';

// Before the popup mounts, so an error while it starts is reported too.
startErrorReporting({
    production: import.meta.env.PROD,
    version: browser.runtime.getManifest().version,
    apiOrigin: __PASSEL_API_ORIGIN__,
    origin: window.location.origin,
    target: window,
});

mount(Popup, { target: document.getElementById('app')! });
