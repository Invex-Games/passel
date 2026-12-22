<!--
    Asks before an item is deleted, with the keyboard focus on Cancel. It closes on Delete, and the item's card shows
    how the deletion goes.
-->
<script lang="ts">
    import type { Item } from '@passel/core';
    import { AlertDialog } from 'bits-ui';
    import Button from './Button.svelte';

    interface Props {
        open: boolean;
        kind: Item['kind'];
        /** `compact` for the extension's popup, `large` for a page. */
        size?: 'compact' | 'large';
        onclose: () => void;
        /** The user pressed Delete. */
        onconfirm: () => void;
        /** Moves the keyboard focus once the dialog has gone, instead of back to where it was. */
        onreturnfocus: () => void;
    }

    let { open, kind, size = 'large', onclose, onconfirm, onreturnfocus }: Props = $props();

    const large = $derived(size === 'large');
    let content = $state<HTMLElement | null>(null);
</script>

<AlertDialog.Root bind:open={() => open, (value) => { if (!value) onclose(); }}>
    <AlertDialog.Portal>
        <AlertDialog.Overlay
            class="bg-scrim/40 fixed inset-0 z-20 transition-opacity duration-200 motion-reduce:transition-none starting:opacity-0"
        />
        <AlertDialog.Content
            bind:ref={content}
            onOpenAutoFocus={(event) => {
                // Bits UI would focus the dialog itself.
                event.preventDefault();
                content?.querySelector('button')?.focus({ preventScroll: true });
            }}
            onCloseAutoFocus={(event) => {
                event.preventDefault();
                onreturnfocus();
            }}
            class="bg-surface-container-high text-on-surface rounded-xl-increased fixed top-1/2 left-1/2 z-30 flex max-h-[calc(100dvh-2rem)] w-[min(28rem,calc(100%-2rem))] -translate-x-1/2 -translate-y-1/2 flex-col gap-4 overflow-y-auto overscroll-contain font-sans shadow-xl transition-[opacity,scale] duration-200 motion-reduce:transition-none starting:scale-95 starting:opacity-0 {large
                ? 'p-7'
                : 'p-5'}"
        >
            <AlertDialog.Title class="{large ? 'text-headline-medium' : 'text-headline-small'} font-semibold">
                Delete this {kind}?
            </AlertDialog.Title>
            <AlertDialog.Description class="text-body-large text-on-surface-variant">
                It goes from all your devices, and can’t be brought back.
            </AlertDialog.Description>
            <div class="mt-2 flex flex-wrap justify-end gap-2">
                <AlertDialog.Cancel>
                    {#snippet child({ props })}
                        <Button {...props} variant="text">Cancel</Button>
                    {/snippet}
                </AlertDialog.Cancel>
                <AlertDialog.Action onclick={onconfirm}>
                    {#snippet child({ props })}
                        <Button {...props} variant="danger">Delete</Button>
                    {/snippet}
                </AlertDialog.Action>
            </div>
        </AlertDialog.Content>
    </AlertDialog.Portal>
</AlertDialog.Root>
