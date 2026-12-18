<!--
    Links to the privacy policy and the terms of use, which the web app serves at /privacy and /terms. The web app
    links to them on its own origin; the extension, which has no such pages, links to passel.link in a new tab.
-->
<script lang="ts">
    import { focusRing, stateLayer } from './focus.ts';

    interface Props {
        /** The origin the pages are on, such as `https://passel.link`. Empty for the current origin. */
        origin?: string;
        /** Open the pages in a new tab, as the extension's popup must. */
        newTab?: boolean;
    }

    let { origin = '', newTab = false }: Props = $props();

    const links = [
        { path: '/privacy', label: 'Privacy policy' },
        { path: '/terms', label: 'Terms of use' },
    ];
</script>

<nav aria-label="Privacy and terms" class="flex flex-wrap items-center justify-center gap-1">
    {#each links as link (link.path)}
        <a
            href="{origin}{link.path}"
            target={newTab ? '_blank' : undefined}
            rel={newTab ? 'noopener noreferrer' : undefined}
            class="{stateLayer} {focusRing} text-label-large text-on-surface-variant inline-flex min-h-12 items-center rounded-full px-4 font-medium hover:underline"
        >
            {link.label}
        </a>
    {/each}
</nav>
