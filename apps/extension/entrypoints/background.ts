// The background service worker. It holds no event stream (an open page does: docs/api/README.md#reading-the-stream)
// and for now only reports its own unhandled errors.

import { browser } from 'wxt/browser';
import { defineBackground } from 'wxt/utils/define-background';
import { startErrorReporting } from '../src/error-reporting.ts';

export default defineBackground(() => {
    // Chrome only delivers a service worker's events to listeners added in its first run, so this is synchronous.
    startErrorReporting({
        production: import.meta.env.PROD,
        version: browser.runtime.getManifest().version,
        apiOrigin: __PASSEL_API_ORIGIN__,
        origin: self.location.origin,
        target: self,
    });
});
