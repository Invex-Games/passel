<!--
    Says that the export of the files has ended while the user is at the feed: the account screen, which shows how it
    goes, isn't on screen then. Shown only there, so it says nothing of one that had ended before the user came.
-->
<script lang="ts">
    import type { FileExporter } from '@passel/core';
    import { Snackbar } from '@passel/ui/components';
    import { onMount } from 'svelte';

    interface Props {
        exporter: FileExporter;
        /** Opens the account screen. */
        onopen: () => void;
    }

    let { exporter, onopen }: Props = $props();

    let message = $state<string | null>(null);

    onMount(() => {
        // Kept: signing out stops the export, and by then the prop's expression may no longer be one the page can work out.
        const started = exporter;
        let running = started.busy;
        return started.subscribe(({ phase, message: ended }) => {
            // Why it failed is a longer story, which the account screen tells.
            if (running && !started.busy) message = phase === 'failed' ? 'Your files weren’t exported.' : ended;
            running = started.busy;
        });
    });
</script>

<Snackbar {message} timeout={10_000} onclose={() => (message = null)} actionLabel="Account" onaction={onopen} />
