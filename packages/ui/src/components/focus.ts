/**
 * The focus ring every control shares: visible on keyboard focus only, outside the control. `outline-none` sets
 * Tailwind's outline style to none, so the ring sets it back to solid.
 */
export const focusRing =
    'outline-none focus-visible:outline-solid focus-visible:outline-3 focus-visible:outline-offset-2 focus-visible:outline-secondary';

/** Material's state layer: a wash of the content colour on hover and press. */
export const stateLayer =
    'relative isolate overflow-hidden before:absolute before:inset-0 before:-z-10 before:bg-current before:opacity-0 before:transition-opacity before:duration-150 hover:before:opacity-8 active:before:opacity-12 disabled:before:opacity-0';
