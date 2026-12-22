<!--
    The files' half of the export, on the account screen's export card: one zip of every file, with its progress and
    Cancel, or what became of it. It shows the client's `FileExporter`, which goes on when this isn't on screen.
-->
<script lang="ts">
    import { formatSize, type FileExporter } from '@passel/core';
    import { tick } from 'svelte';
    import { fromStore } from 'svelte/store';
    import Button from './Button.svelte';
    import { secondsUntil } from './countdown.svelte.ts';
    import ProgressBar from './ProgressBar.svelte';

    interface Props {
        exporter: FileExporter;
    }

    let { exporter }: Props = $props();

    // svelte-ignore state_referenced_locally
    const store = fromStore(exporter);
    const current = $derived(store.current);
    const wait = secondsUntil(() => current.retryAt);

    const cancellable = $derived(current.phase === 'starting' || current.phase === 'receiving');
    const running = $derived(cancellable || current.phase === 'finishing' || current.phase === 'stopping');

    const progress = $derived.by(() => {
        if (current.phase === 'stopping') return 'Stopping…';
        if (current.phase === 'finishing') return 'Finishing…';
        if (current.size === null) return 'Preparing…';
        return `${formatSize(current.received)} of ${formatSize(current.size)}`;
    });

    const label = $derived.by(() => {
        if (running) return 'Downloading…';
        if (wait.current > 0) return `Wait ${wait.current} s`;
        return current.phase === 'failed' ? 'Start again' : 'Download files';
    });
    const inert = $derived(running || wait.current > 0);

    /** What a screen reader hears. A failure is an alert of its own. */
    const status = $derived.by(() => {
        if (current.phase === 'receiving') return 'Downloading your files.';
        return running || current.phase === 'failed' ? '' : (current.message ?? '');
    });

    let startButton = $state<HTMLElement>();
    let cancelButton = $state<HTMLElement>();

    function start(event: MouseEvent): void {
        // The second click of a double click would export a small zip twice.
        if (!inert && event.detail < 2) void exporter.start();
    }

    // Cancel goes when the export ends or is stopped, so the keyboard focus goes to the button that starts one.
    $effect.pre(() => {
        if (!cancellable && cancelButton?.contains(document.activeElement))
            void tick().then(() => startButton?.querySelector('button')?.focus({ preventScroll: true }));
    });
</script>

<div class="flex flex-col gap-3">
    <div>
        <h3 class="text-title-large font-semibold">Your files</h3>
        <p class="text-body-large">
            Every file, as one zip file. It can be over 1 GB, so it may take a while. Keep Passel open until it’s done.
        </p>
    </div>

    {#if running}
        <div class="bg-primary-container text-on-primary-container flex items-center gap-3 rounded-xl p-4">
            <div class="min-w-0 flex-1">
                <p class="text-body-medium mb-2 tabular-nums" aria-hidden="true">{progress}</p>
                <ProgressBar
                    value={current.size === null ? 0 : current.received / current.size}
                    label="Downloading your files"
                    text={progress}
                />
            </div>
            {#if cancellable}
                <div bind:this={cancelButton}>
                    <Button variant="plain" aria-label="Cancel downloading your files" onclick={() => exporter.stop()}>Cancel</Button>
                </div>
            {/if}
        </div>
    {:else if current.phase === 'failed'}
        <p class="bg-error-container text-on-error-container text-body-large rounded-xl px-5 py-4" role="alert">{current.message}</p>
    {/if}
    <!-- Always present, so that screen readers announce the words when they appear in it. -->
    <p class={running ? 'sr-only' : 'text-title-medium font-semibold wrap-anywhere empty:hidden'} role="status">{status}</p>

    <!-- The button stays while the export runs, so it keeps the keyboard focus, and does nothing. -->
    <div bind:this={startButton}>
        <Button variant="filled" size="large" aria-disabled={inert} class={inert ? 'opacity-60' : ''} onclick={start}>{label}</Button>
    </div>
</div>
