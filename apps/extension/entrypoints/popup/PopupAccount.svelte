<!--
    The popup's account screen, reached from the feed: the account's devices, each of which can be signed out, and
    Sign out for this browser. The extension names itself in the list after each sign-in, and again here if a
    sign-in from before it did so is still unnamed.
-->
<script lang="ts">
    import { browserDescription, loadDevices, type ApiClient } from '@passel/core';
    import { AppBar, Button, DeviceList, LegalLinks } from '@passel/ui/components';
    import { websiteOrigin } from '../../src/config.ts';

    interface Props {
        api: ApiClient;
        /** Who is signed in. */
        user: string;
        /** Back to the feed. */
        onback: () => void;
        /** Signs out, when the popup signed in with Google. Under the development scheme there is no device. */
        onsignout?: () => Promise<void>;
        /** `compact` in the popup, `large` in a tab. */
        size?: 'compact' | 'large';
    }

    let { api, user, onback, onsignout, size = 'compact' }: Props = $props();

    // The development scheme has no device to describe.
    // svelte-ignore state_referenced_locally
    const description = onsignout ? browserDescription('extension') : null;
</script>

<div class="bg-surface text-on-surface flex min-h-full flex-col font-sans">
    <AppBar title="Account" subtitle="Signed in as {user}" {size}>
        {#snippet trailing()}
            <Button variant="tonal" onclick={onback}>Back</Button>
        {/snippet}
    </AppBar>

    <main class="mx-auto flex w-full max-w-2xl flex-1 flex-col gap-4 {size === 'large' ? 'p-6' : 'p-4'}">
        <DeviceList
            {size}
            load={() => loadDevices(api, description)}
            onsignoutdevice={(device) => api.signOutDevice(device.id)}
            {onsignout}
        />

        {#if onsignout}
            <section class="bg-surface-container-high rounded-xl-increased flex flex-col gap-2 p-4" aria-labelledby="passel-sign-out-title">
                <h2 id="passel-sign-out-title" class="text-title-large font-semibold">Sign out</h2>
                <p class="text-body-medium text-on-surface-variant">Signs this browser’s extension out. Your other devices stay signed in.</p>
                <div class="mt-1">
                    <Button variant="tonal" onclick={onsignout}>Sign out</Button>
                </div>
            </section>
        {/if}
    </main>

    <footer class="px-4 pb-4"><LegalLinks origin={websiteOrigin} newTab /></footer>
</div>
