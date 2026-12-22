<script lang="ts">
    import {
        ApiClient,
        AuthSession,
        browserDescription,
        defaultDevUser,
        describeThisDevice,
        FeedStore,
        FileExporter,
        FileSaver,
        FileSender,
        loadDevices,
        signInOutcome,
        Thumbnails,
        webLock,
        webStorageTokens,
        type SessionState,
    } from '@passel/core';
    import { AccountDeletedScreen, AccountScreen, DeviceList, FeedScreen, LegalLinks, SignInScreen } from '@passel/ui/components';
    import { onMount } from 'svelte';
    import { fromStore } from 'svelte/store';
    import { deleteAccount, downloadExport } from '../lib/account.ts';
    import { authScheme, googleWebClientId } from '../lib/dev-config.ts';
    import ExportNotice from '../lib/ExportNotice.svelte';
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
    /** Which screen a signed-in user sees: the feed, or the account screen it opens. */
    let view = $state<'feed' | 'account'>('feed');
    /** The account was just deleted: show that until the user leaves it. */
    let deleted = $state(false);
    let error = $state<string | null>(null);

    onMount(() => {
        void session?.start();
        return () => session?.stop();
    });

    interface UserFeed {
        readonly id: string;
        readonly api: ApiClient;
        readonly store: FeedStore;
        readonly files: FileSender;
        readonly saver: FileSaver;
        readonly thumbnails: Thumbnails;
        readonly exporter: FileExporter;
    }

    // One feed per signed-in user: signing in as someone else starts from an empty list.
    let feed: UserFeed | null = null;
    function feedFor(id: string): UserFeed {
        // A store the API signed out never starts again, so signing in again needs a new one.
        if (feed?.id !== id || feed.store.state.status === 'signed-out') {
            const api = new ApiClient(session ? { credentials: session } : { user: devUser });
            const store = new FeedStore({ api });
            feed = {
                id,
                api,
                store,
                files: new FileSender({ api, feed: store }),
                saver: new FileSaver({ api, feed: store }),
                thumbnails: new Thumbnails({ api, feed: store }),
                exporter: new FileExporter({ api }),
            };
        }
        return feed;
    }

    // What this browser calls itself in the device list. The development scheme has no device to describe.
    const description = session ? browserDescription('web') : null;

    async function removeAccount(id: string): Promise<void> {
        const { api, store, files, saver, thumbnails, exporter } = feedFor(id);
        // The feed, hidden under the account screen, pauses first: once the account is gone its stream would
        // reconnect, get a 401, refresh and sign out before the deletion's answer arrives.
        store.stop();
        // So do the files and the pictures on their way, for the same reason.
        files.stop();
        saver.stop();
        thumbnails.stop();
        // The dialog has said that deleting stops the export: the API would break it off part-way.
        exporter.stop();
        // Under the development scheme the page knows only the name, so the API is asked for the id.
        try {
            await deleteAccount({
                api,
                userId: session ? id : undefined,
                ondeleted: () => {
                    // Another tab signed in to another account while the deletion was under way: that one stays.
                    if (session && session.state.status === 'signed-in' && session.state.user.id !== id) return;
                    // A deleted development user's feed starts again empty, as a new user's.
                    feed = null;
                    view = 'feed';
                    deleted = true;
                },
                signOut: session ? () => session.forgetDeleted(id) : undefined,
            });
        } catch (error) {
            // Nothing was deleted, or it isn't known yet: the feed carries on, if it is still the one on screen. When
            // another tab switched accounts meanwhile, its screen is gone, and starting it would leave a stream open.
            if (!deleted && feed?.store === store && current.status === 'signed-in' && current.user.id === id) store.start();
            throw error;
        }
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
            if (outcome.kind === 'signed-in') {
                // Each sign-in is a new device, which names itself for the device list, best effort.
                void describeThisDevice(new ApiClient({ credentials: session! }), description!);
                return;
            }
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

    /**
     * Stops the export of the files once the signed-in user's screens go, by any way of signing out. It outlives the
     * account screen, which the user can leave while it runs.
     */
    function endsExport(_: HTMLElement, exporter: FileExporter) {
        return { destroy: () => exporter.stop() };
    }

    /** Leaving the page would stop the export, so the browser asks first. */
    function onbeforeunload(event: BeforeUnloadEvent): void {
        if (feed?.exporter.busy) event.preventDefault();
    }

    async function signOut(): Promise<void> {
        view = 'feed';
        await session?.signOut();
    }
</script>

{#snippet legal()}
    <LegalLinks />
{/snippet}

<svelte:window {onbeforeunload} />

{#if deleted}
    <AccountDeletedScreen ondone={() => (deleted = false)} footer={legal} />
{:else if current.status === 'signed-in'}
    {#key current.user.id}
        <!-- The feed stays mounted under the account screen, so a note being written is still there on the way back. -->
        <div class={view === 'account' ? 'hidden' : 'contents'} use:endsExport={feedFor(current.user.id).exporter}>
            <FeedScreen
                store={feedFor(current.user.id).store}
                files={feedFor(current.user.id).files}
                saver={feedFor(current.user.id).saver}
                thumbnails={feedFor(current.user.id).thumbnails}
                active={view === 'feed'}
                user={current.user.name ?? 'your Google account'}
                onaccount={() => (view = 'account')}
                signedOutMessage={session ? 'Your sign-in has ended. Sign in again to see your feed.' : undefined}
                footer={legal}
            />
        </div>
        {#if view === 'account'}
            <AccountScreen
                user={current.user.name ?? 'your Google account'}
                onback={() => (view = 'feed')}
                onexport={() => downloadExport(feedFor(current.user.id).api)}
                exporter={feedFor(current.user.id).exporter}
                ondelete={() => removeAccount(current.user.id)}
                onsignout={session ? signOut : undefined}
                footer={legal}
            >
                {#snippet devices(signOutNote)}
                    {@const api = feedFor(current.user.id).api}
                    <DeviceList
                        load={() => loadDevices(api, description)}
                        onsignoutdevice={(device) => api.signOutDevice(device.id)}
                        onsignout={session ? signOut : undefined}
                        {signOutNote}
                    />
                {/snippet}
            </AccountScreen>
        {:else}
            <ExportNotice exporter={feedFor(current.user.id).exporter} onopen={() => (view = 'account')} />
        {/if}
    {/key}
{:else if current.status === 'signed-out'}
    <SignInScreen {full} {error} onback={() => ((full = false), (error = null))} footer={legal}>
        {#snippet button()}
            <div use:googleButton class="min-h-11"></div>
        {/snippet}
    </SignInScreen>
{/if}
