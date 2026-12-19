import type { HandleClientError } from '@sveltejs/kit/hooks';
import { startErrorReporting } from './lib/error-reporting.ts';

const reporter = startErrorReporting({
    production: import.meta.env.PROD,
    version: __PASSEL_VERSION__,
    origin: window.location.origin,
    target: window,
});

/**
 * Reports the errors SvelteKit catches while loading or rendering a page. Only `unknown` ones, thrown by the app's
 * code: a 404 for a mistyped address, or an expected `error(...)`, isn't a fault in the app.
 */
export const handleError: HandleClientError = ({ kind, error }) => {
    if (kind === 'unknown') void reporter?.report(error);
};
