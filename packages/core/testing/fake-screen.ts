// What a page's pictures need and jsdom has none of: what is on the screen (IntersectionObserver), and object URLs. A test
// puts both in place with `vi.stubGlobal`.

type Observed = { readonly callback: IntersectionObserverCallback; readonly elements: Set<Element> };

export class FakeScreen {
    readonly #observers = new Set<Observed>();
    #isShown: (element: Element) => boolean;
    #made = 0;

    /** The object URLs that were made and not revoked since, with what each is for. */
    readonly urls = new Map<string, Blob>();

    /** `isShown` says which elements are on the screen; by default all of them. */
    constructor(isShown: (element: Element) => boolean = () => true) {
        this.#isShown = isShown;
    }

    /** Changes what is on the screen, and tells every observer about each of its elements. */
    show(isShown: (element: Element) => boolean): void {
        this.#isShown = isShown;
        for (const observer of this.#observers) this.#tell(observer, [...observer.elements]);
    }

    #tell({ callback }: Observed, elements: readonly Element[]): void {
        if (elements.length === 0) return;
        const entries = elements.map((target) => ({ target, isIntersecting: this.#isShown(target) }));
        callback(entries as unknown as IntersectionObserverEntry[], undefined as unknown as IntersectionObserver);
    }

    get IntersectionObserver(): typeof IntersectionObserver {
        const observers = this.#observers;
        const tell = (observer: Observed, element: Element) => this.#tell(observer, [element]);
        return class {
            readonly #observed: Observed;

            constructor(callback: IntersectionObserverCallback) {
                this.#observed = { callback, elements: new Set() };
                observers.add(this.#observed);
            }

            /** Says whether the element is on the screen a moment later, as a browser does with the next frame. */
            observe(element: Element): void {
                this.#observed.elements.add(element);
                queueMicrotask(() => {
                    if (this.#observed.elements.has(element)) tell(this.#observed, element);
                });
            }

            disconnect(): void {
                this.#observed.elements.clear();
                observers.delete(this.#observed);
            }
        } as unknown as typeof IntersectionObserver;
    }

    get URL(): typeof URL {
        const make = (blob: Blob): string => {
            const url = `blob:${++this.#made}`;
            this.urls.set(url, blob);
            return url;
        };
        const revoke = (url: string): void => void this.urls.delete(url);
        return class extends URL {
            static override createObjectURL = make as typeof URL.createObjectURL;
            static override revokeObjectURL = revoke;
        };
    }
}

/** A few bytes that `sniff` takes for a PNG image, and with them the fake API. No browser could show it. */
export const pngBytes = (size = 8): Uint8Array<ArrayBuffer> => {
    const bytes = new Uint8Array(size);
    bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a].slice(0, size));
    return bytes;
};

/** The start of a HEIC image, which the API has no thumbnail of. */
export const heicBytes = (): Uint8Array<ArrayBuffer> => new TextEncoder().encode('\0\0\0\u0018ftypheic\0\0\0\0mif1heic');
