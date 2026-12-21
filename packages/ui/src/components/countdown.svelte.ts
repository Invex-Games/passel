// The whole seconds left until a time, ticking while a component shows it: for the wait a rate limit sets.

/**
 * Seconds until `until()` (ms since the epoch), rounded up, or 0 once it has passed or when it is `null`. Call it
 * while a component initialises: it ticks only while there is time left.
 */
export function secondsUntil(until: () => number | null, now: () => number = Date.now): { readonly current: number } {
    let tick = $state(now());
    $effect(() => {
        const end = until();
        tick = now();
        if (end === null || tick >= end) return;
        const handle = setInterval(() => {
            tick = now();
            if (tick >= end) clearInterval(handle);
        }, 250);
        return () => clearInterval(handle);
    });
    return {
        get current() {
            const end = until();
            return end === null ? 0 : Math.max(0, Math.ceil((end - tick) / 1000));
        },
    };
}
