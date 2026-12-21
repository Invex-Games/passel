<!--
    What the client shows once the account is deleted and this device is signed out: that it's done, and what that
    means. `ondone` leaves it, for the sign-in page, or under the development scheme a new, empty feed.
-->
<script lang="ts">
    import type { Snippet } from 'svelte';
    import Button from './Button.svelte';

    interface Props {
        /** Leaves this page. */
        ondone: () => void;
        /** Shown at the bottom, such as the links to the privacy policy and the terms. */
        footer?: Snippet;
    }

    let { ondone, footer }: Props = $props();
</script>

<div class="bg-surface text-on-surface flex min-h-full flex-col font-sans">
    <main class="mx-auto flex w-full max-w-2xl flex-1 flex-col gap-6 p-6 pt-10">
        <section
            class="bg-tertiary-container text-on-tertiary-container rounded-xl-increased flex flex-col gap-4 p-8"
            aria-labelledby="passel-deleted-title"
            role="status"
        >
            <h1 id="passel-deleted-title" class="text-display-medium font-semibold">Your account is deleted</h1>
            <p class="text-body-large">
                Your account and everything you sent with Passel are gone, and every device is signed out.
            </p>
            <p class="text-body-large">
                Passel’s backups keep a copy for up to 90 days, then that goes too. You can sign in again at any time,
                which starts a new, empty account if Passel has room for one.
            </p>
            <div class="mt-2">
                <Button variant="filled" size="large" onclick={ondone}>Done</Button>
            </div>
        </section>
    </main>

    {#if footer}
        <footer class="px-6 pb-6">{@render footer()}</footer>
    {/if}
</div>
