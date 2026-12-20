// Google Identity Services, which gives the web app a Google ID token from Google's own "Sign in with Google" button.
// Its ID token carries the `openid`, `profile` and `email` claims the API asks for, and the nonce passed here.

import { newNonce } from '@passel/core';

/** The part of Google Identity Services the web app uses. */
export interface GoogleIdentity {
    initialize(config: {
        client_id: string;
        callback: (response: { credential?: string }) => void;
        nonce: string;
        auto_select?: boolean;
        ux_mode?: 'popup' | 'redirect';
        use_fedcm_for_button?: boolean;
        context?: 'signin' | 'signup' | 'use';
    }): void;
    renderButton(parent: HTMLElement, options: Record<string, string | number>): void;
    disableAutoSelect(): void;
}

declare global {
    interface Window {
        google?: { accounts?: { id?: GoogleIdentity } };
    }
}

export const googleScriptUrl = 'https://accounts.google.com/gsi/client';

let loading: Promise<GoogleIdentity> | null = null;

/** Loads Google's script once, and answers its `google.accounts.id`. */
export function loadGoogleIdentity(doc: Document = document): Promise<GoogleIdentity> {
    const win = doc.defaultView;
    const ready = win?.google?.accounts?.id;
    if (ready) return Promise.resolve(ready);
    loading ??= new Promise<GoogleIdentity>((resolve, reject) => {
        const script = doc.createElement('script');
        script.src = googleScriptUrl;
        script.async = true;
        script.onload = () => {
            const id = win?.google?.accounts?.id;
            if (id) resolve(id);
            else reject(new Error('Google’s sign-in did not load'));
        };
        script.onerror = () => reject(new Error('Google’s sign-in did not load'));
        doc.head.appendChild(script);
    }).catch((error: unknown) => {
        loading = null;
        throw error;
    });
    return loading;
}

/**
 * Shows Google's button in `parent`, with a new nonce. When the user signs in, `oncredential` gets the ID token
 * and that nonce, to send to `POST /api/auth/google`. Call it again for every new attempt, so each has its own nonce.
 */
export function renderGoogleButton(
    google: GoogleIdentity,
    parent: HTMLElement,
    options: { clientId: string; oncredential: (idToken: string, nonce: string) => void; width?: number },
): void {
    const nonce = newNonce();
    google.initialize({
        client_id: options.clientId,
        nonce,
        auto_select: false,
        ux_mode: 'popup',
        use_fedcm_for_button: true,
        context: 'signin',
        callback: (response) => {
            if (response.credential) options.oncredential(response.credential, nonce);
        },
    });
    parent.replaceChildren();
    google.renderButton(parent, {
        type: 'standard',
        theme: 'filled_blue',
        size: 'large',
        shape: 'pill',
        text: 'signin_with',
        logo_alignment: 'left',
        ...(options.width !== undefined && { width: options.width }),
    });
}
