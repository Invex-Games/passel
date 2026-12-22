<!--
    A Material 3 button: a full pill, at least 48 px tall. `filled` is the main action, `tonal` a secondary one,
    `text` the quietest, `plain` a text button in the text colour of the card it is on, `inverse` a text button on an
    inverse surface, and `danger` an action that can't be undone, or the main action on a card about an error. The
    `icon` size is a circle for an icon alone, which needs an `aria-label`.
-->
<script lang="ts">
    import { Button } from 'bits-ui';
    import type { Snippet } from 'svelte';
    import type { HTMLButtonAttributes } from 'svelte/elements';
    import { focusRing, stateLayer } from './focus.ts';

    interface Props extends Omit<HTMLButtonAttributes, 'children'> {
        variant?: 'filled' | 'tonal' | 'text' | 'plain' | 'inverse' | 'danger';
        /** `large` for the screen's main action, `icon` for an icon with no text. */
        size?: 'medium' | 'large' | 'icon';
        children: Snippet;
    }

    let { variant = 'filled', size = 'medium', class: className = '', children, ...rest }: Props = $props();

    const variants = {
        filled: 'bg-primary text-on-primary disabled:bg-on-surface/12 disabled:text-on-surface/38',
        tonal: 'bg-secondary-container text-on-secondary-container disabled:bg-on-surface/12 disabled:text-on-surface/38',
        text: 'bg-transparent text-primary disabled:text-on-surface/38',
        /** A text button on a coloured card, where the primary colour could be too faint. */
        plain: 'bg-transparent text-current disabled:opacity-38',
        /** A text button on an inverse surface, such as a snackbar's action. */
        inverse: 'bg-transparent text-inverse-primary',
        /** An action that can't be undone, such as deleting the account, or the main action on a card about an error. */
        danger: 'bg-error text-on-error disabled:bg-on-surface/12 disabled:text-on-surface/38',
    };
    const sizes = {
        medium: 'min-h-12 px-6 text-label-large',
        large: 'min-h-14 px-7 text-title-medium',
        icon: 'size-12 shrink-0',
    };
</script>

<Button.Root
    {...rest}
    class="{stateLayer} {focusRing} {variants[variant]} {sizes[size]} inline-flex cursor-pointer items-center justify-center gap-2 rounded-full font-medium transition-[background-color,color,scale] duration-150 select-none active:scale-96 disabled:cursor-default disabled:active:scale-100 motion-reduce:transition-none motion-reduce:active:scale-100 {className}"
>
    {@render children()}
</Button.Root>
