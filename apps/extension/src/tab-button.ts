// What the popup's "Send this tab" button says, and whether it can be pressed.

export interface TabButtonState {
    /** The tab can be sent: an http or https page. */
    readonly sendable: boolean;
    readonly sending: boolean;
    readonly sent: boolean;
    /** Seconds left before a send may work again after a rate limit; 0 when sending isn't paused. */
    readonly waitSeconds: number;
}

/** The button's label and whether it is disabled. While a rate limit pauses sending, it counts the seconds down. */
export function tabButton({ sendable, sending, sent, waitSeconds }: TabButtonState): { readonly label: string; readonly disabled: boolean } {
    if (sending) return { label: 'Sending…', disabled: true };
    if (sent) return { label: 'Sent', disabled: true };
    if (waitSeconds > 0) return { label: `Wait ${waitSeconds} s`, disabled: true };
    return { label: 'Send this tab', disabled: !sendable };
}
