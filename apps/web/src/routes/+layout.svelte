<script lang="ts">
    import '../app.css';
    import { onMount, type Snippet } from 'svelte';
    import { pwaInfo } from 'virtual:pwa-info';

    let { children }: { children: Snippet } = $props();

    onMount(async () => {
        if (!pwaInfo) return;
        const { registerSW } = await import('virtual:pwa-register');
        registerSW({ immediate: true });
    });
</script>

<svelte:head>
    <title>Passel</title>
    {#if pwaInfo}
        <link rel="manifest" href={pwaInfo.webManifest.href} />
    {/if}
</svelte:head>

{@render children()}
