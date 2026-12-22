<!--
    The picture of an image file, on its card: 4:3 across the card, but never taller than half of the window, and
    cropped from the centre. Until it arrives, and for good when there is none, the image icon stands in its place, so
    the card's size never changes. The surface behind the icon shows through a transparent picture too.

    It asks for the picture only while it is on the screen, in a tab that is being looked at.
-->
<script lang="ts">
    import type { Thumbnails } from '@passel/core';
    import { fromStore } from 'svelte/store';
    import { imageIcon } from './FileIcon.svelte';

    interface Props {
        /** The file item's id. */
        id: string;
        thumbnails: Thumbnails;
        size?: 'compact' | 'large';
    }

    let { id, thumbnails, size = 'large' }: Props = $props();

    // svelte-ignore state_referenced_locally
    const pictures = fromStore(thumbnails);
    // Derived, so that a new item object with the same id, as after a `resync`, doesn't count as a new card.
    const item = $derived(id);
    const url = $derived(pictures.current.get(item));

    /** The URL whose picture the browser has decoded. One it can't decode leaves the icon. */
    let loaded = $state<string>();
    const ready = $derived(url !== undefined && loaded === url);

    function asksWhileShown(node: HTMLElement) {
        const asked = item;
        let inView = false;
        let hide: (() => void) | null = null;

        function update(): void {
            const shown = inView && !document.hidden;
            if (shown) hide ??= thumbnails.show(asked);
            else {
                hide?.();
                hide = null;
            }
        }

        const observer = new IntersectionObserver((entries) => {
            inView = entries.at(-1)!.isIntersecting;
            update();
        });
        observer.observe(node);
        document.addEventListener('visibilitychange', update);
        return () => {
            observer.disconnect();
            document.removeEventListener('visibilitychange', update);
            hide?.();
        };
    }

    const limits = {
        // Half of the popup's least height, in place of half of its window: Chrome sizes the popup to its content, so a
        // height taken from the window could change the window in turn.
        compact: 'max-h-70',
        // Of the window at its smallest, so that a phone's address bar doesn't change it. Nor does its keyboard.
        large: 'max-h-[50svh]',
    };

    const fade = 'transition-opacity duration-300 ease-standard motion-reduce:transition-none';
</script>

<div class="relative grid aspect-4/3 w-full place-items-center overflow-hidden rounded-lg bg-current/12 {limits[size]}" {@attach asksWhileShown}>
    <svg viewBox="0 0 24 24" class="size-16 fill-current {fade} {ready ? 'opacity-0' : ''}" aria-hidden="true"><path d={imageIcon} /></svg>
    {#if url}
        <!--
            The name below says what it is. Chrome makes a file of an image that is dragged, which the page would send.
            A picture often loads before the browser first draws it, and fades in then only from a starting style.
        -->
        <img
            src={url}
            alt=""
            draggable="false"
            decoding="async"
            class="absolute inset-0 size-full object-cover starting:opacity-0 {fade} {ready ? '' : 'opacity-0'}"
            onload={() => (loaded = url)}
        />
    {/if}
</div>
