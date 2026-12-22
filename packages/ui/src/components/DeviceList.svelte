<!--
    The account's devices: every sign-in of the web app, the extension and the Android app, most recently seen first,
    with this one marked. Any of them can be signed out, after a dialog that says what that does. Signing this device
    out is the client's own sign-out (`onsignout`); another device is signed out through the API (`onsignoutdevice`).
    The list doesn't update live: it loads when shown, after each sign-out, and when Refresh is pressed.
-->
<script lang="ts">
    import { ApiError, type Device, type DeviceKind } from '@passel/core';
    import { AlertDialog } from 'bits-ui';
    import { onMount } from 'svelte';
    import Button from './Button.svelte';
    import { deviceTitle, fullTime, kindLabel, lastSeenText } from './device-text.ts';

    interface Props {
        /** Loads the list, such as `ApiClient.listDevices`. Rejects with the `ApiError` that stopped it. */
        load: () => Promise<readonly Device[]>;
        /** Signs another device out, such as `ApiClient.signOutDevice`. */
        onsignoutdevice: (device: Device) => Promise<void>;
        /** Signs this device out, as the client's own Sign out does. Without it this device has no sign-out button. */
        onsignout?: () => void | Promise<void>;
        /** Something else to know before signing this device out, such as what it stops. Shown when the dialog asks. */
        signOutNote?: string | null;
        /** `compact` for the extension's popup, `large` for a page. */
        size?: 'compact' | 'large';
        /** The clock that "last seen" counts from, in ms since the epoch. */
        now?: () => number;
    }

    let { load, onsignoutdevice, onsignout, signOutNote = null, size = 'large', now = Date.now }: Props = $props();

    let status = $state<'loading' | 'ready' | 'failed'>('loading');
    let devices = $state<readonly Device[]>([]);
    let loadError = $state<string | null>(null);
    /** When the list was loaded, for "last seen". */
    let loadedAt = $state(0);
    let confirming = $state<Device | null>(null);
    let signingOut = $state(false);
    let actionError = $state<string | null>(null);
    let message = $state<string | null>(null);
    /** Bumped by each load, so an older answer that arrives late is dropped. */
    let generation = 0;

    onMount(() => {
        void reload();
    });

    async function reload(): Promise<void> {
        const mine = ++generation;
        if (devices.length === 0) status = 'loading';
        loadError = null;
        try {
            const loaded = await load();
            if (mine !== generation) return;
            devices = loaded;
            loadedAt = now();
            status = 'ready';
        } catch (error) {
            if (mine !== generation) return;
            loadError = errorMessage(error, 'Couldn’t load your devices.');
            if (devices.length === 0) status = 'failed';
        }
    }

    async function signOut(device: Device): Promise<void> {
        if (signingOut) return;
        signingOut = true;
        actionError = null;
        message = null;
        try {
            if (device.current) {
                await onsignout?.();
                return;
            }
            await onsignoutdevice(device);
            devices = devices.filter((d) => d.id !== device.id);
            message = `${deviceTitle(device)} is signed out.`;
            void reload();
        } catch (error) {
            actionError = errorMessage(error, `Couldn’t sign ${deviceTitle(device)} out.`);
        } finally {
            signingOut = false;
            confirming = null;
        }
    }

    function errorMessage(error: unknown, what: string): string {
        if (error instanceof ApiError && error.isUnauthorized) return `${what} Passel refused your sign-in. Sign in again.`;
        if (error instanceof ApiError && error.isRateLimited) return `${what} Slow down, then try again.`;
        if (error instanceof ApiError && error.isTransient) return `${what} Check your connection, then try again.`;
        return `${what} Try again.`;
    }

    const large = $derived(size === 'large');

    // One path each, filled with the text colour: a phone, a browser window, a puzzle piece, and a dot.
    const icons: Record<DeviceKind | 'unknown', string> = {
        android: 'M8 2h8a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2Zm0 3v12h8V5Zm3 13.5v1.5h2v-1.5Z',
        web: 'M4 4h16a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2Zm0 5v9h16V9Z',
        extension:
            'M20.5 11H19V7c0-1.1-.9-2-2-2h-4V3.5a2.5 2.5 0 0 0-5 0V5H4c-1.1 0-2 .9-2 2v3.8h1.5a2.7 2.7 0 0 1 0 5.4H2V20c0 1.1.9 2 2 2h3.8v-1.5a2.7 2.7 0 0 1 5.4 0V22H17c1.1 0 2-.9 2-2v-4h1.5a2.5 2.5 0 0 0 0-5Z',
        unknown: 'M12 4a8 8 0 1 0 0 16 8 8 0 0 0 0-16Z',
    };
</script>

<section
    class="bg-surface-container text-on-surface rounded-xl-increased flex flex-col gap-4 {large ? 'p-6' : 'p-4'}"
    aria-labelledby="passel-devices-title"
    aria-busy={status === 'loading'}
>
    <div class="flex items-start justify-between gap-3">
        <div class="flex flex-col gap-1">
            <h2 id="passel-devices-title" class="{large ? 'text-headline-small' : 'text-title-large'} font-semibold">Your devices</h2>
            <p class="{large ? 'text-body-large' : 'text-body-medium'} text-on-surface-variant">
                Everywhere you’re signed in to Passel. Signing a device out stops it getting your feed at once.
            </p>
        </div>
        {#if status !== 'loading'}
            <Button variant="text" onclick={reload}>Refresh</Button>
        {/if}
    </div>

    {#if loadError}
        <p class="bg-error-container text-on-error-container text-title-small rounded-lg p-3 font-semibold" role="alert">
            {loadError}
        </p>
    {/if}
    {#if actionError}
        <p class="bg-error-container text-on-error-container text-title-small rounded-lg p-3 font-semibold" role="alert">
            {actionError}
        </p>
    {/if}
    <p class="text-title-small text-on-surface-variant font-medium empty:hidden" role="status">{message ?? ''}</p>

    {#if status === 'loading'}
        <p class="text-body-large text-on-surface-variant">Loading your devices…</p>
    {:else if status === 'failed'}
        <div><Button variant="tonal" onclick={reload}>Try again</Button></div>
    {:else if devices.length === 0}
        <p class="bg-surface-container-highest text-on-surface-variant text-body-large rounded-xl p-4">
            No devices are signed in. A device shows here once it signs in with Google.
        </p>
    {:else}
        <ul class="flex flex-col gap-2" aria-label="Devices">
            {#each devices as device (device.id)}
                <li
                    class="flex flex-wrap items-center rounded-xl {large ? 'gap-4 p-4' : 'gap-3 p-3'} {device.current
                        ? 'bg-primary-container text-on-primary-container'
                        : 'bg-surface-container-highest text-on-surface'}"
                >
                    <span
                        class="grid shrink-0 place-items-center rounded-full {large ? 'size-12' : 'size-10'} {device.current
                            ? 'bg-primary text-on-primary'
                            : 'bg-tertiary-container text-on-tertiary-container'}"
                        aria-hidden="true"
                    >
                        <svg viewBox="0 0 24 24" class={large ? 'size-6' : 'size-5'} fill="currentColor">
                            <path fill-rule="evenodd" d={icons[device.kind ?? 'unknown']} />
                        </svg>
                    </span>
                    <!-- On a narrow screen the button wraps under the text rather than squeezing it. -->
                    <div class="flex min-w-0 flex-1 basis-40 flex-col gap-0.5">
                        <p class="{large ? 'text-title-large' : 'text-title-medium'} truncate font-semibold" title={deviceTitle(device)}>
                            {deviceTitle(device)}
                        </p>
                        <p class="text-label-large flex flex-wrap items-center gap-x-2 gap-y-1">
                            <span>{kindLabel(device.kind)}</span>
                            {#if device.current}
                                <span class="bg-primary text-on-primary text-label-medium rounded-full px-2.5 py-0.5 font-semibold">
                                    This device
                                </span>
                            {/if}
                            {#if device.push}
                                <span class="opacity-80">Notifications on</span>
                            {/if}
                        </p>
                        <p class="text-body-medium opacity-80" title={fullTime(device.lastSeenAt)}>
                            {lastSeenText(device.lastSeenAt, loadedAt)}
                        </p>
                    </div>
                    {#if !device.current || onsignout}
                        <Button
                            variant={device.current ? 'filled' : 'tonal'}
                            class="ml-auto shrink-0"
                            aria-label="Sign out {deviceTitle(device)}"
                            onclick={() => ((actionError = null), (confirming = device))}
                        >
                            Sign out
                        </Button>
                    {/if}
                </li>
            {/each}
        </ul>
    {/if}
</section>

<AlertDialog.Root bind:open={() => confirming !== null, (open) => (confirming = open || signingOut ? confirming : null)}>
    <AlertDialog.Portal>
        <AlertDialog.Overlay
            class="bg-scrim/40 fixed inset-0 z-20 transition-opacity duration-200 motion-reduce:transition-none starting:opacity-0"
        />
        <AlertDialog.Content
            class="bg-surface-container-high text-on-surface rounded-xl-increased fixed top-1/2 left-1/2 z-30 flex max-h-[calc(100dvh-2rem)] w-[min(34rem,calc(100%-2rem))] -translate-x-1/2 -translate-y-1/2 flex-col gap-4 overflow-y-auto overscroll-contain font-sans shadow-xl transition-[opacity,scale] duration-200 motion-reduce:transition-none starting:scale-95 starting:opacity-0 {large
                ? 'p-7'
                : 'p-5'}"
        >
            {#if confirming}
                {@const device = confirming}
                <AlertDialog.Title class="{large ? 'text-headline-medium' : 'text-headline-small'} font-semibold">
                    {device.current ? 'Sign out this device?' : `Sign out ${deviceTitle(device)}?`}
                </AlertDialog.Title>
                <AlertDialog.Description class="text-body-large text-on-surface-variant flex flex-col gap-2">
                    {#if device.current}
                        <span>This device signs out, as Sign out does. Your other devices stay signed in.</span>
                        {#if signOutNote}
                            <span class="text-on-surface font-semibold">{signOutNote}</span>
                        {/if}
                    {:else}
                        <span>It stops getting your feed at once, and has to sign in again to use Passel.</span>
                        <span>Nothing you’ve sent is deleted.</span>
                    {/if}
                </AlertDialog.Description>
                <div class="mt-2 flex flex-wrap justify-end gap-2">
                    <AlertDialog.Cancel disabled={signingOut}>
                        {#snippet child({ props })}
                            <Button {...props} variant="text">Cancel</Button>
                        {/snippet}
                    </AlertDialog.Cancel>
                    <AlertDialog.Action disabled={signingOut} onclick={() => signOut(device)}>
                        {#snippet child({ props })}
                            <Button {...props} variant="filled">{signingOut ? 'Signing out…' : 'Sign out'}</Button>
                        {/snippet}
                    </AlertDialog.Action>
                </div>
            {/if}
        </AlertDialog.Content>
    </AlertDialog.Portal>
</AlertDialog.Root>
