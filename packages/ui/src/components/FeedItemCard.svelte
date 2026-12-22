<!--
    One item in the feed: a note keeps its line breaks; a link shows its title (or its address) and opens in a new
    tab; a file shows its name, type and size, and is saved, never opened. A card that arrives live springs in, unless
    the system asks for reduced motion.
-->
<script lang="ts">
    import { formatSize, type FileSave, type Item } from '@passel/core';
    import { onMount, tick } from 'svelte';
    import { prefersReducedMotion, Spring } from 'svelte/motion';
    import { svelteSpring } from '../motion.ts';
    import { springs } from '../tokens/motion.ts';
    import Button from './Button.svelte';
    import { fileType, fileTypeLabel } from './file-type.ts';
    import FileIcon from './FileIcon.svelte';
    import { focusRing } from './focus.ts';
    import ProgressBar from './ProgressBar.svelte';

    interface Props {
        item: Item;
        /** Spring in when shown: for items that arrive while the feed is open, not for the first page. */
        arriving?: boolean;
        /** How saving this file is going, once it has been asked for. */
        save?: FileSave;
        /** Saves this file. Without it a file has no Save button. */
        onsave?: () => void;
        /** Stops saving this file. */
        oncancelsave?: () => void;
    }

    let { item, arriving = false, save, onsave, oncancelsave }: Props = $props();

    // Read once: a card that is already in place never springs in again.
    // svelte-ignore state_referenced_locally
    const appear = new Spring(arriving && !prefersReducedMotion.current ? 0 : 1, svelteSpring(springs.defaultSpatial));
    onMount(() => {
        appear.target = 1;
    });

    const time = $derived(
        new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(item.createdAt)),
    );

    /** Only http and https addresses become links, whatever the API sent. */
    function safeUrl(url: string): URL | null {
        try {
            const parsed = new URL(url);
            return parsed.protocol === 'http:' || parsed.protocol === 'https:' ? parsed : null;
        } catch {
            return null;
        }
    }

    const link = $derived(item.kind === 'link' ? safeUrl(item.url) : null);

    const colours = {
        note: 'bg-surface-container-high text-on-surface',
        link: 'bg-tertiary-container text-on-tertiary-container',
        file: 'bg-secondary-container text-on-secondary-container',
    };
    const kinds = { note: 'Note', link: 'Link', file: 'File' };

    const saving = $derived(save?.phase === 'saving');
    let saveButton = $state<HTMLElement>();

    function startSave(event: MouseEvent): void {
        // The second click of a double click would save a small file twice.
        if (!saving && event.detail < 2) onsave?.();
    }

    async function cancelSave(): Promise<void> {
        oncancelsave?.();
        // Cancel goes away with the progress, so the keyboard focus goes back to Save.
        await tick();
        saveButton?.querySelector('button')?.focus();
    }
</script>

<article
    class="rounded-xl p-5 {colours[item.kind]}"
    style:opacity={Math.min(1, Math.max(0, appear.current))}
    style:transform="translateY({(1 - appear.current) * -24}px) scale({0.94 + 0.06 * appear.current})"
>
    {#if item.kind === 'note'}
        <p class="text-body-large break-words whitespace-pre-wrap">{item.text}</p>
    {:else if item.kind === 'file'}
        {@const type = fileType(item)}
        <div class="flex items-center gap-4">
            <FileIcon {type} />
            <div class="min-w-0 flex-1">
                <p class="text-title-medium font-semibold wrap-anywhere"><bdi>{item.name}</bdi></p>
                <p class="text-body-medium opacity-80">{[fileTypeLabel(type), formatSize(item.size)].filter(Boolean).join(' · ')}</p>
            </div>
        </div>
        {#if save?.phase === 'saving'}
            {@const progress = `${formatSize(save.received)} of ${formatSize(item.size)}`}
            <div class="mt-3 flex items-center gap-3">
                <div class="min-w-0 flex-1">
                    <p class="text-body-medium mb-1 tabular-nums" aria-hidden="true">{progress}</p>
                    <ProgressBar value={item.size === 0 ? 1 : save.received / item.size} label="Saving {item.name}" text={progress} />
                </div>
                <Button variant="plain" aria-label="Cancel saving {item.name}" onclick={cancelSave}>Cancel</Button>
            </div>
        {:else if save?.phase === 'failed'}
            <p class="bg-error-container text-on-error-container text-body-large mt-3 rounded-lg px-4 py-3" role="alert">{save.message}</p>
        {/if}
    {:else if link}
        <a
            href={link.href}
            target="_blank"
            rel="noopener noreferrer"
            class="{focusRing} -m-2 flex min-h-12 flex-col justify-center rounded-lg p-2 hover:underline"
        >
            <span class="text-title-large font-semibold break-words">{item.title ?? link.hostname}</span>
            <span class="text-body-medium mt-1 break-all opacity-80">{item.url}</span>
        </a>
    {:else}
        <p class="text-body-large break-all">{item.url}</p>
    {/if}
    <div class="mt-3 flex items-end justify-between gap-3">
        <p class="text-label-medium opacity-70">
            <span class="sr-only">{kinds[item.kind]}, sent </span><time datetime={item.createdAt}>{time}</time>
        </p>
        {#if item.kind === 'file' && onsave}
            <div class="flex items-center gap-4">
                <!-- Always present, so that screen readers announce the word when it appears in it. -->
                <p class="text-label-large font-medium" role="status">{save?.phase === 'saved' ? 'Saved' : ''}</p>
                <!-- While it saves, the button stays where it is, so it keeps the keyboard focus, and does nothing. -->
                <div bind:this={saveButton}>
                    <Button
                        aria-label="{saving ? 'Saving' : 'Save'} {item.name}"
                        aria-disabled={saving}
                        class={saving ? 'opacity-60' : ''}
                        onclick={startSave}
                    >
                        {saving ? 'Saving' : 'Save'}
                    </Button>
                </div>
            </div>
        {/if}
    </div>
</article>
