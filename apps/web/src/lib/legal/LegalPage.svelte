<!--
    The frame of the privacy policy and the terms of use: the title and date in the app bar, the text in a readable
    column, and links between the two pages and back to the app. It uses nothing from SvelteKit, so tests can mount it.
-->
<script lang="ts">
    import { AppBar, LegalLinks, focusRing, stateLayer } from '@passel/ui/components';
    import type { Snippet } from 'svelte';

    interface Props {
        title: string;
        /** When the text last changed, written out, such as `18 December 2026`. */
        updated: string;
        /** A few lines in a card above the text. */
        summary: Snippet;
        children: Snippet;
    }

    let { title, updated, summary, children }: Props = $props();
</script>

<div class="bg-surface text-on-surface flex min-h-full flex-col font-sans">
    <AppBar {title} subtitle="Passel · Last updated {updated}" />

    <main
        class="mx-auto w-full max-w-2xl flex-1 px-6 py-8 [&_a]:text-primary [&_a]:underline [&_a]:underline-offset-2 [&_h2]:text-headline-small [&_h2]:mt-10 [&_h2]:font-semibold [&_li]:mt-2 [&_p]:mt-3 [&_strong]:font-semibold [&_ul]:mt-3 [&_ul]:list-disc [&_ul]:pl-6 text-body-large"
    >
        <section
            aria-labelledby="in-short"
            class="bg-secondary-container text-on-secondary-container rounded-xl p-6 [&_p]:mt-0 [&_ul]:mt-2"
        >
            <h2 id="in-short" class="text-title-large! mt-0! font-semibold">In short</h2>
            {@render summary()}
        </section>

        {@render children()}
    </main>

    <footer class="flex flex-col items-center gap-1 px-6 pb-8">
        <a
            href="/"
            class="{stateLayer} {focusRing} text-label-large bg-primary text-on-primary inline-flex min-h-12 items-center rounded-full px-6 font-medium"
        >
            Open Passel
        </a>
        <LegalLinks />
    </footer>
</div>
