// Google sign-in through `chrome.identity.launchWebAuthFlow`: Google's OAuth page in a window of its own, which
// answers an ID token (`response_type=id_token`) on the extension's `chromiumapp.org` redirect. It runs in the
// background service worker: the popup closes as soon as Google's window takes the focus. The browser calls are
// passed in, so its tests run in Node.

import { newNonce, signInOutcome, type AuthSession, type SignInOutcome } from '@passel/core';

export const googleAuthEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth';

/** The scopes the API asks every client for: the verified email is how the owner's allow list matches. */
export const googleScopes = 'openid profile email';

/** The address of Google's sign-in page for one attempt, with its nonce and state. */
export function googleAuthUrl(options: { clientId: string; redirectUri: string; nonce: string; state: string }): string {
    const params = new URLSearchParams({
        client_id: options.clientId,
        response_type: 'id_token',
        redirect_uri: options.redirectUri,
        scope: googleScopes,
        nonce: options.nonce,
        state: options.state,
        prompt: 'select_account',
    });
    return `${googleAuthEndpoint}?${params}`;
}

/** Why Google's page gave no ID token. */
export class GoogleSignInError extends Error {
    /** The user closed the window or said no, which needs no message. */
    readonly cancelled: boolean;

    constructor(message: string, cancelled = false) {
        super(message);
        this.name = 'GoogleSignInError';
        this.cancelled = cancelled;
    }
}

/** Reads the ID token from the redirect Google answered with, checking that it belongs to this attempt. */
export function idTokenFrom(responseUrl: string, state: string): string {
    const url = new URL(responseUrl);
    const params = new URLSearchParams(url.hash.replace(/^#/, ''));
    const error = params.get('error') ?? url.searchParams.get('error');
    if (error) throw new GoogleSignInError(`Google answered ${error}`, error === 'access_denied');
    if (params.get('state') !== state) throw new GoogleSignInError('Google’s answer was for another sign-in');
    const token = params.get('id_token');
    if (!token) throw new GoogleSignInError('Google sent no ID token');
    return token;
}

/** The part of `chrome.identity` the sign-in uses. */
export interface Identity {
    getRedirectURL(): string;
    launchWebAuthFlow(details: { url: string; interactive: boolean }): Promise<string | undefined>;
}

/** How a sign-in from the extension went: as in the core, or cancelled by the user, which shows nothing. */
export type ExtensionSignInOutcome = SignInOutcome | { readonly kind: 'cancelled' };

/** Signs in with Google in its own window, then exchanges the ID token for Passel's tokens. It never throws. */
export async function signInWithGoogle(options: {
    identity: Identity;
    session: AuthSession;
    clientId: string;
}): Promise<ExtensionSignInOutcome> {
    const nonce = newNonce();
    const state = newNonce();
    let idToken: string;
    try {
        const url = googleAuthUrl({ clientId: options.clientId, redirectUri: options.identity.getRedirectURL(), nonce, state });
        const response = await options.identity.launchWebAuthFlow({ url, interactive: true });
        if (!response) return { kind: 'cancelled' };
        idToken = idTokenFrom(response, state);
    } catch (error) {
        // Chrome rejects the flow when the user closes the window, as "The user did not approve access."
        const cancelled =
            error instanceof GoogleSignInError ? error.cancelled : /did not approve/i.test(error instanceof Error ? error.message : '');
        if (cancelled) return { kind: 'cancelled' };
        return { kind: 'failed', message: 'Google’s sign-in didn’t finish. Try again.' };
    }
    return signInOutcome(options.session, idToken, nonce);
}

/** The message the popup sends the worker to start a sign-in. */
export const signInMessage = 'passel:sign-in';

/** Where the worker leaves a sign-in's outcome, in `storage.session`, for the popup to show when it opens again. */
export const outcomeKey = 'passel.signInOutcome';
