<script lang="ts">
    import {
        ApiClient,
        AuthSession,
        defaultDevUser,
        FeedStore,
        signInOutcome,
        webLock,
        webStorageTokens,
        type SessionState,
    } from '@passel/core';
    import { FeedScreen, LegalLinks, SignInScreen } from '@passel/ui/components';
    import { onMount } from 'svelte';
    import { fromStore } from 'svelte/store';
    import { authScheme, googleWebClientId } from '../lib/dev-config.ts';
    import { loadGoogleIdentity, renderGoogleButton } from '../lib/google.ts';

    // The web app shares the API's origin, so it calls relative /api paths. A production build signs in with Google
    // and Passel's tokens; a development build signs in as a development user unless VITE_PASSEL_AUTH is `google`
    // ([docs/api](../../../../docs/api/README.md#authentication)).
    const scheme = authScheme(import.meta.env.PROD, import.meta.env.VITE_PASSEL_AUTH);
    const devUser = import.meta.env.VITE_PASSEL_DEV_USER || defaultDevUser;

    // The tabs share one refresh token in localStorage, so they refresh in turn under one Web Lock.
    const session =
        scheme === 'google'
            ? new AuthSession({ storage: webStorageTokens(localStorage, 'passel.session', window), lock: webLock('passel-auth') })
            : null;
    const devState: SessionState = { status: 'signed-in', user: { id: devUser, name: devUser } };
    const auth = session ? fromStore(session) : null;
    const current = $derived(auth?.current ?? devState);

    let full = $state(false);
    let error = $state<string | null>(null);

    onMount(() => {
        void session?.start();
        return () => session?.stop();
    });

    // One feed per signed-in user: signing in as someone else starts from an empty list.
    let feed: { readonly id: string; readonly store: FeedStore } | null = null;
    function feedFor(id: string): FeedStore {
        // A store the API signed out never starts again, so signing in again needs a new one.
        if (feed?.id !== id || feed.store.state.status === 'signed-out')
            feed = { id, store: new FeedStore({ api: new ApiClient(session ? { credentials: session } : { user: devUser }) }) };
        return feed.store;
    }

    /** Shows Google's button in the node, with a new nonce each time it is shown or a sign-in fails. */
    function googleButton(node: HTMLElement) {
        let gone = false;
        const show = () => {
            loadGoogleIdentity()
                .then((google) => {
                    if (gone) return;
                    renderGoogleButton(google, node, { clientId: googleWebClientId, oncredential: signIn });
                })
                .catch(() => {
                    if (!gone) error = 'Couldn’t load Google’s sign-in. Check your connection, then reload the page.';
                });
        };
        const signIn = async (idToken: string, nonce: string) => {
            error = null;
            const outcome = await signInOutcome(session!, idToken, nonce);
            if (outcome.kind === 'signed-in') return;
            if (outcome.kind === 'full') full = true;
            else error = outcome.message;
            // A new attempt needs a new nonce.
            if (!gone) show();
        };
        show();
        return {
            destroy() {
                gone = true;
            },
        };
    }

    async function signOut(): Promise<void> {
        await session?.signOut();
    }
</script>

{#snippet legal()}
    <LegalLinks />
{/snippet}

{#if current.status === 'signed-in'}
    {#key current.user.id}
        <FeedScreen
            store={feedFor(current.user.id)}
            user={current.user.name ?? 'your Google account'}
            onsignout={session ? signOut : undefined}
            signedOutMessage={session ? 'Your sign-in has ended. Sign in again to see your feed.' : undefined}
            footer={legal}
        />
    {/key}
{:else if current.status === 'signed-out'}
    <SignInScreen {full} {error} onback={() => ((full = false), (error = null))} footer={legal}>
        {#snippet button()}
            <div use:googleButton class="min-h-11"></div>
        {/snippet}
    </SignInScreen>
{/if}
