// Reports the web app's unhandled errors to the API (docs/api/README.md#client-errors), in production builds only.
// SvelteKit's `$app` modules stay out of this file, so that its tests need no SvelteKit.

import { ClientErrorReporter, installErrorReporting, type ErrorEventTarget } from '@passel/core';

export interface WebErrorReportingOptions {
    /** Whether this is a production build. Nothing is reported otherwise. */
    readonly production: boolean;
    /** The app's version, which the build sets from PASSEL_VERSION. */
    readonly version: string;
    /** The page's origin: the only one whose URLs a report keeps. */
    readonly origin: string;
    /** Where the unhandled errors and rejections come from: the window. */
    readonly target: ErrorEventTarget;
    readonly fetch?: typeof globalThis.fetch;
}

/**
 * Starts reporting the page's unhandled errors and rejections, and answers the reporter, for SvelteKit's
 * `handleError`. In a development build it does nothing and answers `null`: errors show in the console there.
 */
export function startErrorReporting(options: WebErrorReportingOptions): ClientErrorReporter | null {
    if (!options.production) return null;
    try {
        // The web app shares the API's origin, so the report goes to the relative /api path.
        const reporter = new ClientErrorReporter({
            client: 'web',
            appVersion: options.version,
            allowedOrigins: [options.origin],
            fetch: options.fetch,
        });
        installErrorReporting(options.target, reporter);
        return reporter;
    } catch {
        return null;
    }
}
