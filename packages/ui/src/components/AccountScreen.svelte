<!--
    The account screen, reached from the feed: download an export of everything sent, see the account's devices (the
    client's `DeviceList`, in `devices`), sign out, or delete the account.
    Deleting asks first, in a dialog that says what goes and that it can't be undone. The client does the work in
    `onexport` and `ondelete`, which reject with the `ApiError` that stopped them; once `ondelete` resolves, the
    client shows `AccountDeletedScreen` in this screen's place.
-->
<script lang="ts">
    import { ApiError } from '@passel/core';
    import { AlertDialog } from 'bits-ui';
    import type { Snippet } from 'svelte';
    import AppBar from './AppBar.svelte';
    import Button from './Button.svelte';
    import Snackbar from './Snackbar.svelte';

    interface Props {
        /** Who is signed in: the Google account's name, or the development user. */
        user: string;
        /** Back to the feed. */
        onback: () => void;
        /** Downloads the export as a file. */
        onexport: () => Promise<void>;
        /** Deletes the account, then signs this device out. */
        ondelete: () => Promise<void>;
        /** Signs out. Without it there is no sign-out button, as under the development scheme. */
        onsignout?: () => void;
        /** Shown after the export, such as the device list. */
        devices?: Snippet;
        /** Shown at the bottom, such as the links to the privacy policy and the terms. */
        footer?: Snippet;
    }

    let { user, onback, onexport, ondelete, onsignout, devices, footer }: Props = $props();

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
            message = 'Your export is downloading.';
        } catch (error) {
            message =
                error instanceof ApiError && error.isUnauthorized
                    ? 'Passel refused your sign-in. Sign in again to export.'
                    : 'Couldn’t download your export. Try again in a moment.';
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
        <section class="bg-secondary-container text-on-secondary-container rounded-xl-increased flex flex-col gap-3 p-6" aria-labelledby="passel-export-title">
            <h2 id="passel-export-title" class="text-headline-small font-semibold">Export your data</h2>
            <p class="text-body-large">Download everything you’ve sent with Passel as one JSON file.</p>
            <div class="mt-2">
                <Button variant="filled" size="large" disabled={exporting} onclick={download}>
                    {exporting ? 'Preparing…' : 'Download export'}
                </Button>
            </div>
        </section>

        {@render devices?.()}

        {#if onsignout}
            <section class="bg-surface-container-high rounded-xl-increased flex flex-col gap-3 p-6" aria-labelledby="passel-sign-out-title">
                <h2 id="passel-sign-out-title" class="text-headline-small font-semibold">Sign out</h2>
                <p class="text-body-large text-on-surface-variant">Signs this browser out. Your other devices stay signed in.</p>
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
                <span>This deletes your account, every note and link you’ve sent, and every device’s sign-in, at once.</span>
                <span class="text-on-surface font-semibold">It can’t be undone.</span>
                <span>
                    Passel’s backups keep a copy for up to 90 days, then that goes too. Download your export first if you want
                    to keep a copy.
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
