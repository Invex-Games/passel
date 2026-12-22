<!--
    The popup, and the same app in a tab (`files.html`, with `inTab`), which stays open while files go. With Google sign-in it shows the sign-in page until there is a sign-in, then the feed, and from it the
    account screen with the devices and Sign out. Google's sign-in
    runs in the background service worker, because the popup closes as soon as Google's window takes the focus: the
    worker stores the tokens, and the popup sees them the next time it opens (or at once, if it is still open). An
    outcome the popup didn't see, such as "Passel is full", waits for it in storage.session.
-->
<script lang="ts">
    import { FeedStore, FileSaver, FileSender, Thumbnails, type ApiClient, type SessionState } from '@passel/core';
    import { Button, LegalLinks, SignInScreen } from '@passel/ui/components';
    import { onMount } from 'svelte';
    import { fromStore } from 'svelte/store';
    import { browser } from 'wxt/browser';
    import { createApiClient, createSession, devUser } from '../../src/api.ts';
    import { websiteOrigin } from '../../src/config.ts';
    import { outcomeKey, signInMessage, type ExtensionSignInOutcome } from '../../src/google-sign-in.ts';
    import FilesFeed from '../files/FilesFeed.svelte';
    import PopupAccount from './PopupAccount.svelte';
    import PopupFeed from './PopupFeed.svelte';

    interface Props {
        /** Whether this is the page in a tab, which can send files, rather than the popup. */
        inTab?: boolean;
    }

    let { inTab = false }: Props = $props();
    const size = $derived(inTab ? 'large' : 'compact');

    const session = createSession();
    const devState: SessionState = { status: 'signed-in', user: { id: devUser, name: devUser } };
    const auth = session ? fromStore(session) : null;
    const current = $derived(auth?.current ?? devState);

    let signingIn = $state(false);
    /** Which screen a signed-in user sees: the feed, or the account screen with the devices. */
    let view = $state<'feed' | 'account'>('feed');
    let full = $state(false);
    let error = $state<string | null>(null);

    function show(outcome: ExtensionSignInOutcome | undefined): void {
        full = outcome?.kind === 'full';
        error = outcome?.kind === 'failed' ? outcome.message : null;
    }

    onMount(() => {
        if (!session) return;
        void session.start();
        void browser.storage.session
            .get(outcomeKey)
            .then((stored) => show(stored[outcomeKey] as ExtensionSignInOutcome | undefined))
            .catch(() => {});
        // A popup opened while a sign-in started by an earlier one is still running hears its outcome here.
        const onChanged = (changes: Record<string, { newValue?: unknown }>, area: string) => {
            if (area === 'session' && outcomeKey in changes)
                show(changes[outcomeKey]!.newValue as ExtensionSignInOutcome | undefined);
        };
        browser.storage.onChanged.addListener(onChanged);
        return () => {
            browser.storage.onChanged.removeListener(onChanged);
            session.stop();
        };
    });

    async function signIn(): Promise<void> {
        if (signingIn) return;
        signingIn = true;
        error = null;
        try {
            show((await browser.runtime.sendMessage(signInMessage)) as ExtensionSignInOutcome | undefined);
        } catch {
            error = 'Couldn’t start Google’s sign-in. Try again.';
        } finally {
            signingIn = false;
        }
    }

    function back(): void {
        show(undefined);
        void browser.storage.session.remove(outcomeKey).catch(() => {});
    }

    interface UserFeed {
        readonly id: string;
        readonly api: ApiClient;
        readonly store: FeedStore;
        readonly files: FileSender;
        readonly saver: FileSaver;
        readonly thumbnails: Thumbnails;
    }

    // One feed per signed-in user.
    let feed: UserFeed | null = null;
    function feedFor(id: string): UserFeed {
        // A store the API signed out never starts again, so signing in again needs a new one.
        if (feed?.id !== id || feed.store.state.status === 'signed-out') {
            const api = createApiClient(session);
            const store = new FeedStore({ api });
            feed = {
                id,
                api,
                store,
                files: new FileSender({ api, feed: store }),
                saver: new FileSaver({ api, feed: store }),
                thumbnails: new Thumbnails({ api, feed: store }),
            };
        }
        return feed;
    }

    const signedOutMessage = session ? 'Your sign-in has ended. Sign in again to see your feed.' : undefined;

    async function signOut(): Promise<void> {
        view = 'feed';
        await session?.signOut();
    }
</script>

{#snippet legal()}
    <LegalLinks origin={websiteOrigin} newTab />
{/snippet}

{#if current.status === 'signed-in'}
    {#key current.user.id}
        <!-- The feed stays mounted under the account screen, so a note being written is still there on the way back. -->
        <div class={view === 'account' ? 'hidden' : 'contents'}>
            {#if inTab}
                <FilesFeed
                    api={feedFor(current.user.id).api}
                    store={feedFor(current.user.id).store}
                    files={feedFor(current.user.id).files}
                    saver={feedFor(current.user.id).saver}
                    thumbnails={feedFor(current.user.id).thumbnails}
                    user={current.user.name ?? 'your Google account'}
                    onaccount={() => (view = 'account')}
                    {signedOutMessage}
                    active={view === 'feed'}
                />
            {:else}
                <PopupFeed
                    store={feedFor(current.user.id).store}
                    saver={feedFor(current.user.id).saver}
                    thumbnails={feedFor(current.user.id).thumbnails}
                    user={current.user.name ?? 'your Google account'}
                    onaccount={() => (view = 'account')}
                    {signedOutMessage}
                />
            {/if}
        </div>
        {#if view === 'account'}
            <PopupAccount
                api={feedFor(current.user.id).api}
                user={current.user.name ?? 'your Google account'}
                onback={() => (view = 'feed')}
                onsignout={session ? signOut : undefined}
                {size}
            />
        {/if}
    {/key}
{:else if current.status === 'signed-out'}
    <SignInScreen {size} {full} {error} onback={back} footer={legal}>
        {#snippet button()}
            <Button variant="filled" size="large" disabled={signingIn} onclick={signIn}>
                <span class="bg-surface-container-lowest grid size-7 place-items-center rounded-full" aria-hidden="true">
                    <!-- Google's "G", in Google's own colours, as its sign-in branding asks. -->
                    <svg viewBox="0 0 48 48" class="size-5">
                        <path fill="#EA4335" d="M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z" />
                        <path fill="#4285F4" d="M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z" />
                        <path fill="#FBBC05" d="M10.53 28.59c-.48-1.45-.76-2.99-.76-4.59s.27-3.14.76-4.59l-7.98-6.19C.92 16.46 0 20.12 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z" />
                        <path fill="#34A853" d="M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z" />
                    </svg>
                </span>
                {signingIn ? 'Signing in…' : 'Sign in with Google'}
            </Button>
        {/snippet}
    </SignInScreen>
{/if}
