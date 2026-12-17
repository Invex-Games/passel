<!--
    One item in the feed: a note keeps its line breaks; a link shows its title (or its address) and opens in a new
    tab. A card that arrives live springs in, unless the system asks for reduced motion.
-->
<script lang="ts">
    import type { Item } from '@passel/core';
    import { onMount } from 'svelte';
    import { prefersReducedMotion, Spring } from 'svelte/motion';
    import { svelteSpring } from '../motion.ts';
    import { springs } from '../tokens/motion.ts';
    import { focusRing } from './focus.ts';

    interface Props {
        item: Item;
        /** Spring in when shown: for items that arrive while the feed is open, not for the first page. */
        arriving?: boolean;
    }

    let { item, arriving = false }: Props = $props();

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
</script>

<article
    class="rounded-xl p-5 {item.kind === 'link'
        ? 'bg-tertiary-container text-on-tertiary-container'
        : 'bg-surface-container-high text-on-surface'}"
    style:opacity={Math.min(1, Math.max(0, appear.current))}
    style:transform="translateY({(1 - appear.current) * -24}px) scale({0.94 + 0.06 * appear.current})"
>
    {#if item.kind === 'note'}
        <p class="text-body-large break-words whitespace-pre-wrap">{item.text}</p>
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
    <p class="text-label-medium mt-3 opacity-70">
        <span class="sr-only">{item.kind === 'link' ? 'Link' : 'Note'}, sent </span><time datetime={item.createdAt}>{time}</time>
    </p>
</article>
