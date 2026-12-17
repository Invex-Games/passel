<!-- Whether the feed is live: a small pill with a dot, announced politely when it changes. -->
<script lang="ts">
    import type { ConnectionState } from '@passel/core';

    interface Props {
        connection: ConnectionState;
    }

    let { connection }: Props = $props();

    const labels: Record<ConnectionState, string> = {
        open: 'Live',
        connecting: 'Connecting',
        waiting: 'Reconnecting',
        'signed-out': 'Signed out',
        stopped: 'Offline',
    };
</script>

<span
    class="bg-surface-container-lowest/70 text-on-surface text-label-large inline-flex min-h-8 items-center gap-2 rounded-full px-3"
    role="status"
>
    <span
        class="size-2.5 rounded-full {connection === 'open'
            ? 'bg-primary'
            : connection === 'signed-out'
              ? 'bg-error'
              : 'bg-outline animate-pulse motion-reduce:animate-none'}"
        aria-hidden="true"
    ></span>
    {labels[connection]}
</span>
