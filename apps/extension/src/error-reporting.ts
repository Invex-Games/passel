// Reports the extension's unhandled errors to the API (docs/api/README.md#client-errors), from the popup and from the
// background service worker, in production builds only. No browser APIs here, so that its tests run in Node.

import { ClientErrorReporter, installErrorReporting, type ErrorEventTarget } from '@passel/core';

export interface ExtensionErrorReportingOptions {
    /** Whether this is a production build. Nothing is reported otherwise. */
    readonly production: boolean;
    /** The extension's version, from its manifest. */
    readonly version: string;
    /** The API's origin, which the extension's host permission covers, so the report needs no CORS. */
    readonly apiOrigin: string;
    /** The extension's own origin, `chrome-extension://<id>`: the only one whose URLs a report keeps. */
    readonly origin: string;
    /** Where the unhandled errors and rejections come from: the popup's window, or the service worker's `self`. */
    readonly target: ErrorEventTarget;
    readonly fetch?: typeof globalThis.fetch;
}

/**
 * Starts reporting a page's or the service worker's unhandled errors and rejections, and answers the reporter. In a
 * development build it does nothing and answers `null`: errors show in the console there.
 */
export function startErrorReporting(options: ExtensionErrorReportingOptions): ClientErrorReporter | null {
    if (!options.production) return null;
    try {
        const reporter = new ClientErrorReporter({
            client: 'extension',
            appVersion: options.version,
            baseUrl: options.apiOrigin,
            allowedOrigins: [options.origin],
            fetch: options.fetch,
        });
        installErrorReporting(options.target, reporter);
        return reporter;
    } catch {
        return null;
    }
}
