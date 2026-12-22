<!--
    The account screen, reached from the feed: export everything sent, as the items and as the files, see the account's
    devices (the client's `DeviceList`, in `devices`), sign out, or delete the account.
    Deleting asks first, in a dialog that says what goes and that it can't be undone. The client does the work in
    `onexport` and `ondelete`, which reject with the `ApiError` that stopped them; once `ondelete` resolves, the
    client shows `AccountDeletedScreen` in this screen's place.
    The `exporter` is the client's, so an export of the files goes on when the user leaves this screen. Signing out and
    deleting the account stop it, which the screen says while one is running.
-->
<script lang="ts">
    import { ApiError, type FileExporter } from '@passel/core';
    import { AlertDialog } from 'bits-ui';
    import type { Snippet } from 'svelte';
    import { fromStore } from 'svelte/store';
    import AppBar from './AppBar.svelte';
    import Button from './Button.svelte';
    import FileExport from './FileExport.svelte';
    import Snackbar from './Snackbar.svelte';

    interface Props {
        /** Who is signed in: the Google account's name, or the development user. */
        user: string;
        /** Back to the feed. */
        onback: () => void;
        /** Downloads the export of the items as a file. */
        onexport: () => Promise<void>;
        /** Exports the files. */
        exporter: FileExporter;
        /** Deletes the account, then signs this device out. */
        ondelete: () => Promise<void>;
        /** Signs out. Without it there is no sign-out button, as under the development scheme. */
        onsignout?: () => void;
        /**
         * Shown after the export, such as the device list. It is given what to add where it asks about signing this device
         * out, or `null` for nothing.
         */
        devices?: Snippet<[signOutNote: string | null]>;
        /** Shown at the bottom, such as the links to the privacy policy and the terms. */
        footer?: Snippet;
    }

    let { user, onback, onexport, exporter, ondelete, onsignout, devices, footer }: Props = $props();

    // svelte-ignore state_referenced_locally
    const files = fromStore(exporter);
    /** Whether an export of the files is running that signing out or deleting the account would stop. */
    const exportingFiles = $derived(files.current.phase === 'starting' || files.current.phase === 'receiving');

    let exporting = $state(false);
    let deleting = $state(false);
    let confirming = $state(false);
    let message = $state<string | null>(null);
    let deleteError = $state<string | null>(null);

    async function download(): Promise<void> {
        if (exporting) return;
        exporting = true;
        message = null;
        try {
            await onexport();
            message = 'Your items are downloading.';
        } catch (error) {
            message =
                error instanceof ApiError && error.isUnauthorized
                    ? 'Passel refused your sign-in. Sign in again to export.'
                    : 'Couldn’t download your items. Try again in a moment.';
        } finally {
            exporting = false;
        }
    }

    async function remove(): Promise<void> {
        if (deleting) return;
        deleting = true;
        deleteError = null;
        try {
            await ondelete();
        } catch (error) {
            deleteError = deleteErrorMessage(error);
        } finally {
            deleting = false;
            confirming = false;
        }
    }

    function deleteErrorMessage(error: unknown): string {
        if (!(error instanceof ApiError)) return 'Couldn’t delete your account. Try again.';
        if (error.status === 400)
            return 'Passel didn’t delete anything, because this page is signed in to another account now. Reload the page and try again.';
        if (error.isUnauthorized) return 'Passel refused your sign-in, so nothing was deleted. Sign in again, then try again.';
        if (error.outcomeUnknown) return 'Couldn’t reach Passel, so your account may not be deleted yet. Try again.';
        return `Couldn’t delete your account: ${error.message}`;
    }
</script>

<div class="bg-surface text-on-surface flex min-h-full flex-col font-sans">
    <AppBar title="Account" subtitle="Signed in as {user}">
        {#snippet trailing()}
            <Button variant="tonal" onclick={onback}>Back to feed</Button>
        {/snippet}
    </AppBar>

    <main class="mx-auto flex w-full max-w-2xl flex-1 flex-col gap-4 p-6">
        <section class="bg-secondary-container text-on-secondary-container rounded-xl-increased flex flex-col gap-6 p-6" aria-labelledby="passel-export-title">
            <div class="flex flex-col gap-3">
                <h2 id="passel-export-title" class="text-headline-small font-semibold">Export your data</h2>
                <p class="text-body-large">Download everything you’ve sent with Passel, in two parts.</p>
            </div>
            <div class="flex flex-col gap-3">
                <div>
                    <h3 class="text-title-large font-semibold">Your items</h3>
                    <p class="text-body-large">Every link and note, and a list of your files, as one JSON file.</p>
                </div>
                <div>
                    <Button variant="filled" size="large" disabled={exporting} onclick={download}>
                        {exporting ? 'Preparing…' : 'Download items'}
                    </Button>
                </div>
            </div>
            <FileExport {exporter} />
        </section>

        {@render devices?.(exportingFiles ? 'It also stops the export of your files.' : null)}

        {#if onsignout}
            <section class="bg-surface-container-high rounded-xl-increased flex flex-col gap-3 p-6" aria-labelledby="passel-sign-out-title">
                <h2 id="passel-sign-out-title" class="text-headline-small font-semibold">Sign out</h2>
                <p class="text-body-large text-on-surface-variant">Signs this browser out. Your other devices stay signed in.</p>
                {#if exportingFiles}
                    <p class="text-body-large font-semibold">Signing out stops the export of your files.</p>
                {/if}
                <div class="mt-2">
                    <Button variant="tonal" onclick={onsignout}>Sign out</Button>
                </div>
            </section>
        {/if}

        <section class="bg-error-container text-on-error-container rounded-xl-increased flex flex-col gap-3 p-6" aria-labelledby="passel-delete-title">
            <h2 id="passel-delete-title" class="text-headline-small font-semibold">Delete your account</h2>
            <p class="text-body-large">
                Deletes your account and everything you’ve sent, at once, and signs out every device. It can’t be undone.
            </p>
            {#if deleteError}
                <p class="text-title-medium font-semibold" role="alert">{deleteError}</p>
            {/if}
            <div class="mt-2">
                <Button variant="danger" size="large" onclick={() => (confirming = true)}>Delete account…</Button>
            </div>
        </section>
    </main>

    {#if footer}
        <footer class="px-6 pb-6">{@render footer()}</footer>
    {/if}

    <Snackbar {message} onclose={() => (message = null)} />
</div>

<AlertDialog.Root bind:open={() => confirming, (open) => (confirming = open || deleting)}>
    <AlertDialog.Portal>
        <AlertDialog.Overlay
            class="bg-scrim/40 fixed inset-0 z-20 transition-opacity duration-200 motion-reduce:transition-none starting:opacity-0"
        />
        <AlertDialog.Content
            class="bg-surface-container-high text-on-surface rounded-xl-increased fixed top-1/2 left-1/2 z-30 flex max-h-[calc(100dvh-2rem)] w-[min(34rem,calc(100%-2rem))] overflow-y-auto overscroll-contain -translate-x-1/2 -translate-y-1/2 flex-col gap-4 p-7 font-sans shadow-xl transition-[opacity,scale] duration-200 motion-reduce:transition-none starting:scale-95 starting:opacity-0"
        >
            <AlertDialog.Title class="text-headline-medium font-semibold">Delete your account?</AlertDialog.Title>
            <AlertDialog.Description class="text-body-large text-on-surface-variant flex flex-col gap-2">
                <span>This deletes your account, every link, note and file you’ve sent, and every device’s sign-in, at once.</span>
                <span class="text-on-surface font-semibold">It can’t be undone.</span>
                {#if exportingFiles}
                    <span class="text-on-surface font-semibold">
                        Your files are still being exported. Deleting your account stops that, and you can’t start it again.
                    </span>
                {/if}
                <span>
                    Passel’s backups keep a copy for up to 90 days, then that goes too. Download your items and your files
                    first if you want to keep a copy.
                </span>
            </AlertDialog.Description>
            <div class="mt-2 flex flex-wrap justify-end gap-2">
                <AlertDialog.Cancel disabled={deleting}>
                    {#snippet child({ props })}
                        <Button {...props} variant="text">Cancel</Button>
                    {/snippet}
                </AlertDialog.Cancel>
                <AlertDialog.Action disabled={deleting} onclick={remove}>
                    {#snippet child({ props })}
                        <Button {...props} variant="danger">{deleting ? 'Deleting…' : 'Delete for good'}</Button>
                    {/snippet}
                </AlertDialog.Action>
            </div>
        </AlertDialog.Content>
    </AlertDialog.Portal>
</AlertDialog.Root>
