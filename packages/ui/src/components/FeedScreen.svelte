<!--
    The feed and the send field, on one screen: what both the web app and the extension show. Text that is a single
    URL is sent as a link, anything else as a note (`toSendRequest` in @passel/core). It starts the store's event
    stream when it mounts and stops it when it unmounts, so in the extension the open popup holds the stream.

    With a `files` sender it also sends files: chosen with the button, dropped anywhere on the page, or pasted. Leaving
    the page stops an upload, so the browser asks first. With a `saver`, the feed's files have a Save button, and with
    `thumbnails` its images show their pictures.

    Every item has a Delete button, which asks first. The keyboard focus stays by the card that was deleted.
-->
<script lang="ts">
    import {
        formatSize,
        maxFileSize,
        sendLimitMessage,
        toSendRequest,
        type FeedStore,
        type FileItem,
        type FileSaver,
        type FileSaverState,
        type FileSender,
        type Item,
        type Thumbnails,
    } from '@passel/core';
    import { onMount, type Snippet } from 'svelte';
    import { fromStore, readable } from 'svelte/store';
    import AppBar from './AppBar.svelte';
    import Button from './Button.svelte';
    import ComposeField from './ComposeField.svelte';
    import DeleteItemDialog from './DeleteItemDialog.svelte';
    import FeedItemCard from './FeedItemCard.svelte';
    import { carriesFiles, droppedFiles, pastedFiles } from './file-input.ts';
    import FileSendList from './FileSendList.svelte';
    import { focusRing } from './focus.ts';
    import { keepListFocus } from './list-focus.svelte.ts';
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
        /** Sends files into the feed. Without it the screen takes none, unless `onsendfile` leads to one that does. */
        files?: FileSender;
        /** What the file button does in place of choosing a file, where the screen can't send one itself. */
        onsendfile?: () => void;
        /** Saves files from the feed. Without it a file in the feed has no Save button. */
        saver?: FileSaver;
        /** What a file's Save button does, when it isn't always `saver.save`. */
        onsave?: (item: FileItem) => void;
        /** The pictures of the images in the feed. Without it an image shows only its icon. */
        thumbnails?: Thumbnails;
        /** Whether the screen is the one being shown, and so takes files that are dropped or pasted. */
        active?: boolean;
        /** `compact` for the extension's popup, `large` for a page. */
        size?: 'compact' | 'large';
        /**
         * Shown first in the screen's content, under the app bar and above the send field, such as the extension's
         * card that sends the current tab. Without it the screen starts with the send field. It is given what a
         * Delete button on a card of its own calls: the item to ask about, and the button.
         */
        top?: Snippet<[ondelete: (item: Item, button: HTMLElement) => void]>;
        /** Shown under the feed, such as the links to the privacy policy and the terms. */
        footer?: Snippet;
    }

    let {
        store,
        user,
        onsignout,
        onaccount,
        signedOutMessage,
        files,
        onsendfile,
        saver,
        onsave,
        thumbnails,
        active = true,
        size = 'large',
        top,
        footer,
    }: Props = $props();

    // svelte-ignore state_referenced_locally
    const feed = fromStore(store);
    const current = $derived(feed.current);
    // svelte-ignore state_referenced_locally
    const saves = fromStore<FileSaverState>(saver ?? readable(new Map()));

    let message = $state<string | null>(null);

    // Which items were already shown, so that only new arrivals at the top spring in. Not reactive on purpose: it
    // is read as each card is created.
    const seen = new Set<string>();
    const flags = { primed: false };
    $effect(() => {
        for (const item of current.items) seen.add(item.id);
        if (current.status === 'ready') flags.primed = true;
    });

    let list = $state<HTMLElement>();
    let heading = $state<HTMLElement>();
    const focusCard = keepListFocus({
        list: () => list,
        entries: () => current.items,
        onlost: () => heading?.focus({ preventScroll: true }),
        also: (focused) => focused.closest('article') !== null,
    });

    /** The item that the dialog asks about, or asked about last, with the button that opened it and its place in the feed. */
    let asked = $state.raw<{ readonly item: Item; readonly button: HTMLElement; readonly index: number } | null>(null);
    let asking = $state(false);
    /** The items asked about whose deletion isn't settled, and the last one, for the screen reader. */
    let watched = $state.raw<readonly Item[]>([]);

    function askToDelete(item: Item, button: HTMLElement): void {
        asked = { item, button, index: current.items.findIndex(({ id }) => id === item.id) };
        asking = true;
        watched = [...watched.filter(({ id }) => id !== item.id && current.deletions.has(id)), item];
    }

    function deleteAsked(): void {
        asking = false;
        if (asked) void store.delete(asked.item.id);
    }

    function returnFocus(): void {
        if (asked?.button.isConnected) asked.button.focus({ preventScroll: true });
        // The item went while the dialog was open, or before it had closed.
        else if (asked) focusCard(asked.index);
    }

    function deletionStatus({ id, kind }: Item): string {
        if (current.deleted.has(id)) return `The ${kind} is deleted.`;
        return current.deletions.get(id)?.phase === 'deleting' ? `Deleting the ${kind}.` : '';
    }

    /** A file that was deleted while it was being saved. Its card is gone, so the message about it shows here. */
    const lostSave = $derived([...saves.current].find(([id, save]) => save.phase === 'deleted' && current.deleted.has(id)));
    /** Whether the snackbar says that, which stays until it is dismissed. Anything else it has to say goes first. */
    const tellsLostSave = $derived(message === null && lostSave !== undefined);

    function dismissLostSave(): void {
        if (lostSave) saver?.dismiss(lostSave[0]);
        heading?.focus({ preventScroll: true });
    }

    onMount(() => {
        // The store it started, kept: by the time the screen goes, as after a sign-out, the prop's expression may no
        // longer be one the page can work out.
        const [started, sender, saving, pictures] = [store, files, saver, thumbnails];
        started.start();
        return () => {
            sender?.stop();
            saving?.stop();
            pictures?.stop();
            started.stop();
        };
    });

    let picker = $state<HTMLInputElement>();
    let fileButton = $state<HTMLElement>();
    const canSendFiles = $derived(files !== undefined && active && current.status !== 'signed-out');

    function chooseFiles(): void {
        if (files) picker?.click();
        else onsendfile?.();
    }

    function chosen(input: HTMLInputElement): void {
        files?.add(input.files ?? []);
        // So that choosing the same file again counts as a change.
        input.value = '';
    }

    // A drag has no event for leaving the window that every browser sends, but it repeats `dragover` while it is over
    // the page, so it has left once those stop.
    let dragging = $state(false);
    let dragTimer: ReturnType<typeof setTimeout> | undefined;
    function dragged(over: boolean): void {
        clearTimeout(dragTimer);
        dragging = over;
        if (over) dragTimer = setTimeout(() => (dragging = false), 700);
    }

    function ondragover(event: DragEvent): void {
        if (!files || !carriesFiles(event.dataTransfer)) return;
        // Taken even when it can't be sent: the browser would otherwise leave the page to open the dropped file.
        event.preventDefault();
        event.dataTransfer!.dropEffect = canSendFiles ? 'copy' : 'none';
        dragged(canSendFiles);
    }

    function ondrop(event: DragEvent): void {
        if (!files || !carriesFiles(event.dataTransfer)) return;
        event.preventDefault();
        dragged(false);
        if (!canSendFiles) return;
        const dropped = droppedFiles(event.dataTransfer);
        if (dropped.folders > 0) message = 'Passel can’t send a folder. Zip it, then send the zip file.';
        files.add(dropped.files);
    }

    function onpaste(event: ClipboardEvent): void {
        if (!files || !canSendFiles || event.defaultPrevented) return;
        const pasted = pastedFiles(event.clipboardData);
        if (pasted.length === 0) return;
        event.preventDefault();
        files.add(pasted);
    }

    /** Leaving the page would stop a file part-way, so the browser asks first. */
    function onbeforeunload(event: BeforeUnloadEvent): void {
        if (files && (files.busy || saver?.busy)) event.preventDefault();
    }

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

<svelte:window {ondragover} {ondrop} {onpaste} {onbeforeunload} />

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
        {@render top?.(askToDelete)}
        <ComposeField
            onsend={send}
            disabled={current.status === 'signed-out'}
            pausedUntil={current.sendsPausedUntil}
            label="Note or link"
            placeholder={files
                ? 'Write a note, or paste a link or a file, to send to your devices'
                : 'Write a note, or paste a link, to send to your devices'}
            actions={files || onsendfile ? fileActions : undefined}
        />

        {#if files}
            <FileSendList
                sender={files}
                sendsPausedUntil={current.sendsPausedUntil}
                onfocuslost={() => fileButton?.querySelector('button')?.focus()}
            />
        {/if}

        <h2 class="{focusRing} text-title-large mt-2 rounded-sm px-1 font-semibold" tabindex="-1" bind:this={heading}>Your feed</h2>
        <!-- Not atomic, so that only the item whose status changed is read out. -->
        <div class="sr-only" role="status" aria-atomic="false">
            {#each watched as item (item.id)}
                <p>{deletionStatus(item)}</p>
            {/each}
        </div>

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
                <p class="text-body-large mt-2">
                    {files || onsendfile ? 'Send a note, a link or a file' : 'Send a note or a link'}, and it shows up on all your devices.
                </p>
            </div>
        {:else}
            <ol class="flex flex-col gap-3" aria-label="Your feed, newest first" bind:this={list}>
                {#each current.items as item, index (item.id)}
                    <li data-card={item.id} tabindex="-1" class="{focusRing} rounded-xl">
                        <FeedItemCard
                            {item}
                            arriving={flags.primed && index === 0 && !seen.has(item.id)}
                            save={saves.current.get(item.id)}
                            onsave={saver && item.kind === 'file' ? () => (onsave ? onsave(item) : void saver.save(item)) : undefined}
                            oncancelsave={() => saver?.cancel(item.id)}
                            deletion={current.deletions.get(item.id)}
                            ondelete={(button) => askToDelete(item, button)}
                            onretrydelete={() => void store.delete(item.id)}
                            {thumbnails}
                            {size}
                        />
                    </li>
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

    {#if dragging}
        <div class="bg-surface/80 pointer-events-none fixed inset-0 z-20 grid place-items-center p-6" aria-hidden="true">
            <div class="bg-primary text-on-primary rounded-xl-increased px-10 py-12 text-center shadow-lg">
                <p class="text-headline-large font-semibold">Drop to send</p>
                <p class="text-title-medium mt-2 opacity-90">Up to {formatSize(maxFileSize)} for each file</p>
            </div>
        </div>
    {/if}

    <Snackbar
        message={message ?? lostSave?.[1].message ?? null}
        timeout={tellsLostSave ? null : undefined}
        actionLabel={tellsLostSave ? 'Dismiss' : undefined}
        onaction={dismissLostSave}
        onclose={() => (message = null)}
    />
</div>

<DeleteItemDialog
    open={asking && asked !== null && !current.deleted.has(asked.item.id)}
    kind={asked?.item.kind ?? 'note'}
    {size}
    onclose={() => (asking = false)}
    onconfirm={deleteAsked}
    onreturnfocus={returnFocus}
/>

{#snippet fileActions()}
    <div class="shrink-0" bind:this={fileButton}>
        <Button variant="tonal" size="large" class="whitespace-nowrap" disabled={current.status === 'signed-out'} onclick={chooseFiles}>
            <svg viewBox="0 0 24 24" class="size-5 fill-current" aria-hidden="true">
                <path d="M16.5 6v11.5c0 2.21-1.79 4-4 4s-4-1.79-4-4V5c0-1.38 1.12-2.5 2.5-2.5s2.5 1.12 2.5 2.5v10.5c0 .55-.45 1-1 1s-1-.45-1-1V6H10v9.5c0 1.38 1.12 2.5 2.5 2.5s2.5-1.12 2.5-2.5V5c0-2.21-1.79-4-4-4S7 2.79 7 5v12.5c0 3.04 2.46 5.5 5.5 5.5s5.5-2.46 5.5-5.5V6h-1.5z" />
            </svg>
            Send a file
        </Button>
    </div>
    {#if files}
        <input bind:this={picker} type="file" multiple hidden aria-label="Files to send" onchange={(event) => chosen(event.currentTarget)} />
        {#if size === 'large'}
            <p class="text-body-small text-on-surface-variant hidden sm:block">Or drop or paste files here, up to {formatSize(maxFileSize)} each.</p>
        {/if}
    {/if}
{/snippet}
