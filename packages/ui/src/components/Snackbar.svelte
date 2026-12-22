<!--
    A short message at the bottom of the screen, announced to screen readers, with an optional action. It springs up
    from the bottom edge, or fades when the system asks for reduced motion, and closes itself after `timeout` ms, or
    stays until its action when that is `null`.
-->
<script lang="ts">
    import { prefersReducedMotion, Spring } from 'svelte/motion';
    import { svelteSpring } from '../motion.ts';
    import { springs } from '../tokens/motion.ts';
    import Button from './Button.svelte';

    interface Props {
        /** The message, or `null` for none. */
        message: string | null;
        onclose: () => void;
        actionLabel?: string;
        onaction?: () => void;
        timeout?: number | null;
    }

    let { message, onclose, actionLabel, onaction, timeout = 6000 }: Props = $props();

    const offset = new Spring(1, svelteSpring(springs.fastSpatial));

    $effect(() => {
        offset.set(message ? 0 : 1, { instant: prefersReducedMotion.current });
        if (!message || timeout === null) return;
        const handle = setTimeout(onclose, timeout);
        return () => clearTimeout(handle);
    });
</script>

<!-- The live region is always present, so screen readers announce the message when it appears in it. -->
<div class="pointer-events-none fixed inset-x-0 bottom-0 z-10 flex justify-center p-4" role="status">
    {#if message}
        <div
            class="bg-inverse-surface text-inverse-on-surface text-body-large pointer-events-auto flex min-h-14 w-full max-w-xl items-center gap-2 rounded-lg py-2 pr-2 pl-5 shadow-lg"
            style:transform="translateY({offset.current * 120}%)"
        >
            <p class="flex-1">{message}</p>
            {#if actionLabel && onaction}
                <Button variant="inverse" onclick={onaction}>{actionLabel}</Button>
            {/if}
        </div>
    {/if}
</div>
