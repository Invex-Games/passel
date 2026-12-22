<!-- A Material 3 linear progress indicator, in its container's text colour. -->
<script lang="ts">
    interface Props {
        /** How far along it is, from 0 to 1. */
        value: number;
        /** What is under way, for screen readers. */
        label: string;
        /** How far in words, such as `12 MB of 100 MB`, which screen readers say in place of the percentage. */
        text?: string;
    }

    let { value, label, text }: Props = $props();

    const percent = $derived(Math.round(Math.min(1, Math.max(0, value)) * 100));
</script>

<div
    class="h-2 w-full overflow-hidden rounded-full bg-current/20"
    role="progressbar"
    aria-label={label}
    aria-valuemin="0"
    aria-valuemax="100"
    aria-valuenow={percent}
    aria-valuetext={text}
>
    <div
        class="h-full rounded-full bg-current transition-[width] duration-200 ease-out motion-reduce:transition-none"
        style:width="{percent}%"
    ></div>
</div>
