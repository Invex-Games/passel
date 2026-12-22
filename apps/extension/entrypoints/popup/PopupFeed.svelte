<!--
    The signed-in popup: the feed and the send field, with a card at the top that sends the tab it opened on. While it is open
    it holds the event stream; it starts again from `resync` each time it opens, because Chrome stops a Manifest V3
    service worker that only holds a stream. Chrome closes the popup as soon as something else takes the focus, so
    it sends no files and saves only small ones: for the rest it opens the page in a tab.
-->
<script lang="ts">
    import type { FeedStore, FileItem, FileSaver, Thumbnails } from '@passel/core';
    import { Button, FeedScreen, LegalLinks, secondsUntil, Snackbar } from '@passel/ui/components';
    import { onMount } from 'svelte';
    import { fromStore } from 'svelte/store';
    import { browser } from 'wxt/browser';
    import { failureMessage } from '../../src/background-send.ts';
    import { websiteOrigin } from '../../src/config.ts';
    import { openFilesPage, popupSaveLimit } from '../../src/files-page.ts';
    import { tabTarget, type SendTarget, type TabInfo } from '../../src/send-targets.ts';
    import { tabButton } from '../../src/tab-button.ts';

    interface Props {
        store: FeedStore;
        saver: FileSaver;
        thumbnails: Thumbnails;
        /** Who is signed in. */
        user: string;
        /** Opens the account screen, with the devices and Sign out. */
        onaccount: () => void;
        /** What the feed says when the API refuses the credentials: that the sign-in ended, under Google sign-in. */
        signedOutMessage?: string;
    }

    let { store, saver, thumbnails, user, onaccount, signedOutMessage }: Props = $props();

    // Opening the popup grants activeTab, so the active tab's URL and title are filled in.
    let tab = $state<TabInfo | null>(null);
    let target = $state<SendTarget | null>(null);
    let sending = $state(false);
    let sent = $state(false);
    let message = $state<string | null>(null);

    // svelte-ignore state_referenced_locally
    const feed = fromStore(store);
    // A send refused for coming too often pauses the store's sends, the send field's and this button's alike.
    const wait = secondsUntil(() => feed.current.sendsPausedUntil);

    onMount(() => {
        browser.tabs
            .query({ active: true, currentWindow: true })
            .then(([active]) => {
                tab = active ?? {};
                target = tabTarget(active);
            })
            .catch(() => {
                tab = {};
                target = tabTarget(undefined);
            });
    });

    async function sendTab(): Promise<void> {
        if (!target?.ok || sending) return;
        sending = true;
        // Through the store, so the link joins the feed below at once.
        const result = await store.send(target.request);
        sending = false;
        if (result.ok) sent = true;
        else message = failureMessage(result.error);
    }

    function openInTab(saveId?: string): void {
        openFilesPage(browser, saveId).catch(() => (message = 'Couldn’t open Passel in a tab. Try again.'));
    }

    function save(item: FileItem): void {
        if (item.size <= popupSaveLimit) void saver.save(item);
        else openInTab(item.id);
    }

    const button = $derived(tabButton({ sendable: target?.ok ?? false, sending, sent, waitSeconds: wait.current }));
    const shown = $derived(target?.ok && target.request.kind === 'link' ? (target.request.title ?? target.request.url) : null);
</script>

<FeedScreen
    {store}
    {user}
    {onaccount}
    {signedOutMessage}
    onsendfile={() => openInTab()}
    {saver}
    onsave={save}
    {thumbnails}
    size="compact"
>
    <!-- The tab card is the popup's quickest action, so it comes first in the content, under the app bar. -->
    {#snippet top()}
        <section class="bg-tertiary-container text-on-tertiary-container flex items-center gap-3 rounded-xl p-4" aria-label="This tab">
            <div class="min-w-0 flex-1">
                <p class="text-label-large font-medium opacity-80">This tab</p>
                {#if target && !target.ok}
                    <!-- The reason wraps, so it is read in full, and the tooltip says the same. -->
                    <p class="text-title-medium font-semibold" title={target.reason}>{target.reason}</p>
                {:else}
                    <!-- A tab's title or address can be long, so it is cut to one line, and the tooltip has the address. -->
                    <p class="text-title-medium truncate font-semibold" title={tab?.url}>{shown ?? '…'}</p>
                {/if}
            </div>
            <Button variant="filled" disabled={button.disabled} onclick={sendTab}>
                {button.label}
            </Button>
        </section>
    {/snippet}
    {#snippet footer()}
        <LegalLinks origin={websiteOrigin} newTab />
    {/snippet}
</FeedScreen>

<Snackbar {message} onclose={() => (message = null)} />
