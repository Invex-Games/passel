<!--
    The files on their way: each with its progress and Cancel, or with what went wrong and Try again. A file leaves
    the list once it is sent, when it shows up in the feed. While a rate limit pauses uploads or sends, Try again
    counts down the seconds instead.
-->
<script lang="ts">
    import { formatSize, type FileSend, type FileSender } from '@passel/core';
    import { fromStore } from 'svelte/store';
    import Button from './Button.svelte';
    import { secondsUntil } from './countdown.svelte.ts';
    import { fileType } from './file-type.ts';
    import FileIcon from './FileIcon.svelte';
    import { focusRing } from './focus.ts';
    import ProgressBar from './ProgressBar.svelte';

    interface Props {
        sender: FileSender;
        /** While the API refuses sends for coming too often, when they may work again, in ms since the epoch. */
        sendsPausedUntil?: number | null;
        /** Called when the card that had the keyboard focus has gone and no other is left to take it. */
        onfocuslost?: () => void;
    }

    let { sender, sendsPausedUntil = null, onfocuslost }: Props = $props();

    // svelte-ignore state_referenced_locally
    const files = fromStore(sender);
    const sends = $derived(files.current.sends);
    const uploadWait = secondsUntil(() => files.current.uploadsPausedUntil);
    const sendWait = secondsUntil(() => sendsPausedUntil);

    const announcement = $derived.by(() => {
        const { lastSent } = files.current;
        const active = sends.find((send) => send.phase === 'uploading' || send.phase === 'sending');
        return [lastSent && `Sent ${lastSent.name}.`, active && `Sending ${active.name}.`].filter(Boolean).join(' ');
    });

    function waitFor(send: FileSend): number {
        return send.retry === 'send' ? sendWait.current : uploadWait.current;
    }

    function progressText(send: FileSend): string {
        if (send.phase === 'waiting') {
            const wait = Math.max(uploadWait.current, sendWait.current);
            return wait > 0 ? `Waiting ${wait} s` : 'Waiting';
        }
        if (send.phase === 'sending' || send.uploaded >= send.size) return 'Finishing…';
        return `${formatSize(send.uploaded)} of ${formatSize(send.size)}`;
    }

    // A card's buttons come and go: Cancel goes when the file is sent, Try again when it is pressed. When the one
    // with the keyboard focus goes, the focus moves to its card, or to the card that took its place, not back to the
    // start of the page.
    let list = $state<HTMLElement>();
    let focused: { id: string; index: number } | null = null;
    $effect.pre(() => {
        void sends;
        const cards = [...(list?.children ?? [])];
        const index = cards.findIndex((card) => card.contains(document.activeElement));
        focused = index < 0 ? null : { id: (cards[index] as HTMLElement).dataset.send!, index };
    });
    $effect(() => {
        void sends;
        if (!focused || (document.activeElement && document.activeElement !== document.body)) return;
        // The list itself goes with its last card.
        const cards = sends.length > 0 ? ([...(list?.children ?? [])] as HTMLElement[]) : [];
        const next = cards.find((card) => card.dataset.send === focused!.id) ?? cards[Math.min(focused.index, cards.length - 1)];
        focused = null;
        if (next) next.focus();
        else onfocuslost?.();
    });
</script>

<p class="sr-only" role="status">{announcement}</p>

{#if sends.length > 0}
    <ul class="flex flex-col gap-3" aria-label="Files being sent" bind:this={list}>
        {#each sends as send (send.id)}
            {@const failed = send.phase === 'failed'}
            <li
                data-send={send.id}
                tabindex="-1"
                class="{focusRing} flex flex-col gap-3 rounded-xl p-4 {failed
                    ? 'bg-error-container text-on-error-container'
                    : 'bg-primary-container text-on-primary-container'}"
            >
                <div class="flex items-center gap-4">
                    <FileIcon type={fileType(send)} class={failed ? 'bg-error text-on-error' : 'bg-primary text-on-primary'} />
                    <div class="min-w-0 flex-1">
                        <p class="text-title-medium font-semibold wrap-anywhere"><bdi>{send.name}</bdi></p>
                        <p class="text-body-medium tabular-nums opacity-80">{failed ? formatSize(send.size) : progressText(send)}</p>
                    </div>
                    {#if send.phase === 'waiting' || send.phase === 'uploading'}
                        <Button variant="plain" aria-label="Cancel sending {send.name}" onclick={() => sender.cancel(send.id)}>
                            Cancel
                        </Button>
                    {/if}
                </div>
                {#if failed}
                    <p class="text-body-large" role="alert">{send.message}</p>
                    <div class="flex flex-wrap justify-end gap-2">
                        <Button variant="plain" aria-label="Remove {send.name}" onclick={() => sender.cancel(send.id)}>
                            Remove
                        </Button>
                        {#if send.retry}
                            {@const wait = waitFor(send)}
                            <Button
                                variant="danger"
                                disabled={wait > 0}
                                aria-label={wait > 0 ? undefined : `Try again: ${send.name}`}
                                onclick={() => sender.retry(send.id)}
                            >
                                {wait > 0 ? `Wait ${wait} s` : 'Try again'}
                            </Button>
                        {/if}
                    </div>
                {:else}
                    <ProgressBar
                        value={send.size === 0 ? 0 : send.uploaded / send.size}
                        label="Sending {send.name}"
                        text={progressText(send)}
                    />
                {/if}
            </li>
        {/each}
    </ul>
{/if}
