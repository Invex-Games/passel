<!--
    Where a note is written and sent. The Send button is disabled while the text is blank or a send is in flight;
    Ctrl+Enter (⌘+Enter on a Mac) sends too. The text is kept until the send succeeds.
-->
<script lang="ts">
    import { isBlank } from '@passel/core';
    import Button from './Button.svelte';
    import { focusRing } from './focus.ts';

    interface Props {
        /** Sends the text, and answers whether it was sent. */
        onsend: (text: string) => Promise<boolean>;
        value?: string;
        disabled?: boolean;
        label?: string;
        placeholder?: string;
    }

    let {
        onsend,
        value = $bindable(''),
        disabled = false,
        label = 'Note',
        placeholder = 'Write a note to send to your devices',
    }: Props = $props();

    let sending = $state(false);
    const canSend = $derived(!disabled && !sending && !isBlank(value));
    const id = $props.id();

    async function send(): Promise<void> {
        if (!canSend) return;
        sending = true;
        try {
            const text = value;
            if (await onsend(text)) {
                // Keep anything typed while the send was in flight.
                if (value === text) value = '';
            }
        } finally {
            sending = false;
        }
    }

    function onkeydown(event: KeyboardEvent): void {
        if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) {
            event.preventDefault();
            void send();
        }
    }
</script>

<form
    class="bg-surface-container-highest text-on-surface flex flex-col gap-3 rounded-xl-increased p-3"
    onsubmit={(event) => {
        event.preventDefault();
        void send();
    }}
>
    <label for="{id}-text" class="text-label-large text-on-surface-variant px-3 pt-2">{label}</label>
    <textarea
        id="{id}-text"
        bind:value
        {onkeydown}
        {placeholder}
        rows="3"
        disabled={disabled}
        class="{focusRing} text-body-large placeholder:text-on-surface-variant/80 min-h-24 w-full resize-y rounded-lg bg-transparent px-3 py-2 focus-visible:outline-offset-0"
    ></textarea>
    <div class="flex items-center justify-end gap-3">
        <Button type="submit" size="large" disabled={!canSend} aria-busy={sending}>
            <svg viewBox="0 0 24 24" class="size-5 fill-current" aria-hidden="true"><path d="M3 20V4l19 8Zm2-3 11.85-5L5 7v3.5l6 1.5-6 1.5Z" /></svg>
            {sending ? 'Sending' : 'Send'}
        </Button>
    </div>
</form>
