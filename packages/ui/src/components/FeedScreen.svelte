<!--
    The feed and the send field, on one screen: what both the web app and the extension show. Text that is a single
    URL is sent as a link, anything else as a note (`toSendRequest` in @passel/core). It starts the store's event
    stream when it mounts and stops it when it unmounts, so in the extension the open popup holds the stream.
-->
<script lang="ts">
    import { sendLimitMessage, toSendRequest, type FeedStore } from '@passel/core';
    import { onMount, type Snippet } from 'svelte';
    import { fromStore } from 'svelte/store';
    import AppBar from './AppBar.svelte';
    import Button from './Button.svelte';
    import ComposeField from './ComposeField.svelte';
    import FeedItemCard from './FeedItemCard.svelte';
    import Snackbar from './Snackbar.svelte';
    import StatusChip from './StatusChip.svelte';

    interface Props {
        store: FeedStore;
        /** Who is signed in, shown under the title: the Google account's name, or the development user. */
        user: string;
        /** Signs out. Without it there is no sign-out button, as under the development scheme. */
        onsignout?: () => void;
        /** Opens the account screen, to export or delete the account. Without it there is no account button. */
        onaccount?: () => void;
        /** What the feed says when the API refuses the credentials. */
        signedOutMessage?: string;
        /** `compact` for the extension's popup, `large` for a page. */
        size?: 'compact' | 'large';
        /**
         * Shown first in the screen's content, under the app bar and above the send field, such as the extension's
         * card that sends the current tab. Without it the screen starts with the send field.
         */
        top?: Snippet;
        /** Shown under the feed, such as the links to the privacy policy and the terms. */
        footer?: Snippet;
    }

    let { store, user, onsignout, onaccount, signedOutMessage, size = 'large', top, footer }: Props = $props();

    // svelte-ignore state_referenced_locally
    const feed = fromStore(store);
    const current = $derived(feed.current);

    let message = $state<string | null>(null);

    // Which items were already shown, so that only new arrivals at the top spring in. Not reactive on purpose: it
    // is read as each card is created.
    const seen = new Set<string>();
    const flags = { primed: false };
    $effect(() => {
        for (const item of current.items) seen.add(item.id);
        if (current.status === 'ready') flags.primed = true;
    });

    onMount(() => {
        // The store it started, kept: by the time the screen goes, as after a sign-out, the prop's expression may no
        // longer be one the page can work out.
        const started = store;
        started.start();
        return () => started.stop();
    });

    async function loadOlder(): Promise<void> {
        await store.loadOlder();
        if (store.state.error) message = "Couldn't load older items. Try again in a moment.";
    }

    async function send(text: string): Promise<boolean> {
        const result = await store.send(toSendRequest(text));
        if (result.ok) return true;
        const { error } = result;
        message =
            error.retryAfterMs !== null
                ? sendLimitMessage(error.retryAfterMs)
                : error.outcomeUnknown
                  ? "Couldn't send. It may have arrived anyway, so check the feed before sending again."
                  : error.isUnauthorized
                    ? 'Passel refused your sign-in.'
                    : `Couldn't send: ${error.message}`;
        return false;
    }
</script>

<div class="bg-surface text-on-surface flex min-h-full flex-col font-sans">
    <AppBar title="Passel" subtitle="Signed in as {user}" {size}>
        {#snippet trailing()}
            <StatusChip connection={current.connection} />
            {#if onaccount}
                <Button variant="tonal" onclick={onaccount}>Account</Button>
            {/if}
            {#if onsignout}
                <Button variant="tonal" onclick={onsignout}>Sign out</Button>
            {/if}
        {/snippet}
    </AppBar>

    <main class="mx-auto flex w-full max-w-2xl flex-1 flex-col gap-4 {size === 'large' ? 'p-6' : 'p-4'}">
        {@render top?.()}
        <ComposeField
            onsend={send}
            disabled={current.status === 'signed-out'}
            pausedUntil={current.sendsPausedUntil}
            label="Note or link"
            placeholder="Write a note, or paste a link, to send to your devices"
        />

        <h2 class="text-title-large mt-2 px-1 font-semibold">Your feed</h2>

        {#if current.status === 'signed-out'}
            <div class="bg-error-container text-on-error-container rounded-xl p-5" role="alert">
                <p class="text-title-medium font-semibold">Signed out</p>
                <p class="text-body-large mt-1">{signedOutMessage ?? `Passel refused the development user “${user}”.`}</p>
            </div>
        {:else if current.status === 'loading'}
            <p class="text-body-large text-on-surface-variant px-1" role="status">
                {current.error ? "Can't reach Passel. Trying again…" : 'Loading your feed…'}
            </p>
        {:else if current.items.length === 0 && !current.nextCursor}
            <div class="bg-secondary-container text-on-secondary-container rounded-xl p-6">
                <p class="text-headline-small font-semibold">Nothing here yet</p>
                <p class="text-body-large mt-2">Send a note or a link, and it shows up on all your devices.</p>
            </div>
        {:else}
            <ol class="flex flex-col gap-3" aria-label="Your feed, newest first">
                {#each current.items as item, index (item.id)}
                    <li><FeedItemCard {item} arriving={flags.primed && index === 0 && !seen.has(item.id)} /></li>
                {/each}
            </ol>
            {#if current.nextCursor}
                <div class="flex justify-center py-2">
                    <Button variant="tonal" disabled={current.loadingOlder} onclick={loadOlder}>
                        {current.loadingOlder ? 'Loading…' : 'Load older'}
                    </Button>
                </div>
            {/if}
        {/if}
    </main>

    {#if footer}
        <footer class="{size === 'large' ? 'px-6 pb-6' : 'px-4 pb-4'}">{@render footer()}</footer>
    {/if}

    <Snackbar {message} onclose={() => (message = null)} />
</div>
