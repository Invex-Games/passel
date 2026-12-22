// Keeps the keyboard focus in a list whose cards, and the buttons on them, come and go.

interface ListFocusOptions {
    /** The list. Each child is a card that can take the focus (`tabindex="-1"`), with its id in `data-card`. */
    readonly list: () => HTMLElement | undefined;
    /** What the cards show. It is a new array, or comes from a new object, whenever a card changes. */
    readonly entries: () => readonly unknown[];
    /** Takes the focus when there is no card to take it. */
    readonly onlost: () => void;
    /** Whether an element outside the list counts too, such as one on a card shown apart from it. */
    readonly also?: (focused: Element) => boolean;
}

/**
 * When whatever has the keyboard focus goes, moves the focus to its card, or to the card that took the place of one
 * that is gone, rather than back to the start of the page. Call it while a component initialises. Answers a function
 * that moves the focus to the card at an index, for a caller that knows the place itself; -1 for none.
 */
export function keepListFocus({ list, entries, onlost, also }: ListFocusOptions): (index: number) => void {
    let focused: { readonly id: string | undefined; readonly index: number } | null = null;

    const children = () => [...(list()?.children ?? [])] as HTMLElement[];
    // The list itself goes with its last card.
    const cards = () => (entries().length > 0 ? children() : []);

    function focusAt(index: number): void {
        const all = cards();
        const card = index < 0 ? undefined : all[Math.min(index, all.length - 1)];
        if (card) card.focus();
        else onlost();
    }

    // Before the page changes: where the focus is.
    $effect.pre(() => {
        entries();
        const active = document.activeElement;
        const before = children();
        const index = before.findIndex((card) => card.contains(active));
        focused = index >= 0 || (active && also?.(active)) ? { id: before[index]?.dataset.card, index } : null;
    });

    // After it: whether that has gone.
    $effect(() => {
        entries();
        if (!focused || (document.activeElement && document.activeElement !== document.body)) return;
        const { id, index } = focused;
        focused = null;
        const same = id === undefined ? undefined : cards().find((card) => card.dataset.card === id);
        if (same) same.focus();
        else focusAt(index);
    });

    return focusAt;
}
