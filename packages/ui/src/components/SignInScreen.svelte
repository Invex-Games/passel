<!--
    The sign-in page, for the web app and the extension: a large tonal hero that says what Passel is, the client's own
    Google sign-in button, and why the last attempt failed. When the API answered that Passel is full, it shows that
    instead, with a way back to try another account.
-->
<script lang="ts">
    import type { Snippet } from 'svelte';
    import Button from './Button.svelte';

    interface Props {
        /** The client's Google button: Google's own on the web, the extension's for `chrome.identity`. */
        button: Snippet;
        /** Why the last sign-in failed, or `null`. */
        error?: string | null;
        /** The API refused to create an account because Passel is full: show the "Passel is full" page. */
        full?: boolean;
        /** Leaves the "Passel is full" page, to sign in with another account. */
        onback?: () => void;
        /** `compact` for the extension's popup, `large` for a page. */
        size?: 'compact' | 'large';
        /** Shown at the bottom, such as the links to the privacy policy and the terms. */
        footer?: Snippet;
    }

    let { button, error = null, full = false, onback, size = 'large', footer }: Props = $props();

    const large = $derived(size === 'large');
</script>

<div class="bg-surface text-on-surface flex min-h-full flex-col font-sans">
    <main class="mx-auto flex w-full max-w-2xl flex-1 flex-col gap-6 {large ? 'p-6 pt-10' : 'p-4'}">
        {#if full}
            <section
                class="bg-tertiary-container text-on-tertiary-container rounded-xl-increased flex flex-col gap-4 {large ? 'p-8' : 'p-6'}"
                aria-labelledby="passel-full-title"
            >
                <h1 id="passel-full-title" class="{large ? 'text-display-medium' : 'text-headline-large'} font-semibold">
                    Passel is full
                </h1>
                <p class="text-body-large">
                    Passel has room for a fixed number of accounts, and every place is taken, so it couldn’t make one for
                    this Google account.
                </p>
                <p class="text-body-large">There’s no waiting list, and nothing about you was kept.</p>
                {#if onback}
                    <div class="mt-2">
                        <Button variant="filled" size="large" onclick={onback}>Use another account</Button>
                    </div>
                {/if}
            </section>
        {:else}
            <section
                class="bg-primary-container text-on-primary-container rounded-xl-increased flex flex-col gap-4 {large ? 'p-8' : 'p-6'}"
                aria-labelledby="passel-sign-in-title"
            >
                <h1 id="passel-sign-in-title" class="{large ? 'text-display-large' : 'text-display-small'} font-semibold">
                    Passel
                </h1>
                <p class="{large ? 'text-headline-small' : 'text-title-large'}">
                    Send links, notes and files between your own devices.
                </p>
                <div class="mt-2 flex min-h-12 items-center">{@render button()}</div>
            </section>
            {#if error}
                <div class="bg-error-container text-on-error-container rounded-xl p-5" role="alert">
                    <p class="text-title-medium font-semibold">Couldn’t sign in</p>
                    <p class="text-body-large mt-1">{error}</p>
                </div>
            {/if}
        {/if}
    </main>

    {#if footer}
        <footer class="{large ? 'px-6 pb-6' : 'px-4 pb-4'}">{@render footer()}</footer>
    {/if}
</div>
