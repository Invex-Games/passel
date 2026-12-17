<!-- A large, tonal top app bar: the screen's title, with room for a status or actions at the end. -->
<script lang="ts">
    import type { Snippet } from 'svelte';

    interface Props {
        title: string;
        /** A line under the title. */
        subtitle?: string;
        /** Shown at the end of the bar. */
        trailing?: Snippet;
        /** `compact` suits a popup, `large` a full page. */
        size?: 'compact' | 'large';
    }

    let { title, subtitle, trailing, size = 'large' }: Props = $props();
</script>

<header
    class="bg-primary-container text-on-primary-container flex items-end justify-between gap-4 rounded-b-xl-increased {size ===
    'large'
        ? 'px-6 pt-10 pb-7'
        : 'px-5 pt-5 pb-5'}"
>
    <div class="min-w-0">
        <h1 class="{size === 'large' ? 'text-display-small' : 'text-headline-large'} font-semibold">{title}</h1>
        {#if subtitle}
            <p class="text-title-medium mt-1 opacity-80">{subtitle}</p>
        {/if}
    </div>
    {#if trailing}
        <div class="flex shrink-0 items-center gap-2">{@render trailing()}</div>
    {/if}
</header>
