<!--
    The signed-in page in a tab: the feed and the send field as in the popup, and what the popup can't do, because
    Chrome closes it as soon as something else takes the focus: send files, and save large ones. Opened to save a
    file (`#save=<id>`), it shows that file first and starts saving it, until the file is deleted.
-->
<script lang="ts">
    import {
        ApiError,
        type ApiClient,
        type FeedStore,
        type FileItem,
        type FileSaver,
        type FileSender,
        type Item,
        type Thumbnails,
    } from '@passel/core';
    import { FeedItemCard, FeedScreen, LegalLinks, Snackbar } from '@passel/ui/components';
    import { onMount } from 'svelte';
    import { fromStore } from 'svelte/store';
    import { websiteOrigin } from '../../src/config.ts';
    import { fileToSave } from '../../src/files-page.ts';

    interface Props {
        api: ApiClient;
        store: FeedStore;
        files: FileSender;
        saver: FileSaver;
        thumbnails: Thumbnails;
        /** Who is signed in. */
        user: string;
        /** Opens the account screen, with the devices and Sign out. */
        onaccount: () => void;
        /** What the feed says when the API refuses the credentials: that the sign-in ended, under Google sign-in. */
        signedOutMessage?: string;
        /** Whether the feed is what the page shows, rather than the account screen. */
        active: boolean;
    }

    let { api, store, files, saver, thumbnails, user, onaccount, signedOutMessage, active }: Props = $props();

    /** The file the page was opened to save. */
    let wanted = $state<FileItem | null>(null);
    let message = $state<string | null>(null);
    // svelte-ignore state_referenced_locally
    const saves = fromStore(saver);
    // svelte-ignore state_referenced_locally
    const feed = fromStore(store);
    const shown = $derived(wanted && !feed.current.deleted.has(wanted.id) ? wanted : null);

    onMount(() => {
        const id = fileToSave(location.hash);
        if (id === null) return;
        // Forgotten at once, so that reloading the page doesn't save the file again.
        history.replaceState(null, '', location.pathname);
        void open(id);
    });

    async function open(id: string): Promise<void> {
        try {
            const item = await api.getItem(id);
            if (item?.kind !== 'file') return;
            wanted = item;
            void saver.save(item);
        } catch (error) {
            message =
                error instanceof ApiError && error.status === 404
                    ? 'That file was deleted before it was saved.'
                    : 'Couldn’t start saving the file. Save it from your feed instead.';
        }
    }
</script>

<FeedScreen {store} {files} {saver} {thumbnails} {user} {onaccount} {signedOutMessage} {active} top={shown ? wantedFile : undefined}>
    {#snippet footer()}
        <LegalLinks origin={websiteOrigin} newTab />
    {/snippet}
</FeedScreen>

{#snippet wantedFile(askToDelete: (item: Item, button: HTMLElement) => void)}
    {#if shown}
        {@const item = shown}
        <section aria-label="The file you’re saving">
            <FeedItemCard
                {item}
                save={saves.current.get(item.id)}
                onsave={() => void saver.save(item)}
                oncancelsave={() => saver.cancel(item.id)}
                deletion={feed.current.deletions.get(item.id)}
                ondelete={(button) => askToDelete(item, button)}
                onretrydelete={() => void store.delete(item.id)}
                {thumbnails}
            />
        </section>
    {/if}
{/snippet}

<Snackbar {message} onclose={() => (message = null)} />
