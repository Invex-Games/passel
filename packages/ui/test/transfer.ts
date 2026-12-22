// jsdom has no DataTransfer, so the tests of drag and drop and of the clipboard make their own.

export interface TransferContent {
    readonly files?: readonly File[];
    /** The names among `files` that are folders. */
    readonly folders?: readonly string[];
    readonly text?: string;
}

/** What a drag or a paste carries, with the parts of `DataTransfer` that Passel reads. */
export function transfer({ files = [], folders = [], text = '' }: TransferContent): DataTransfer {
    const items = files.map((file) => ({
        kind: 'file',
        getAsFile: () => file,
        webkitGetAsEntry: () => ({ isDirectory: folders.includes(file.name) }),
    }));
    return {
        dropEffect: 'none',
        files,
        items: text ? [...items, { kind: 'string', getAsFile: () => null, webkitGetAsEntry: () => null }] : items,
        types: [...(text ? ['text/plain'] : []), ...(files.length > 0 ? ['Files'] : [])],
        getData: (type: string) => (type === 'text/plain' ? text : ''),
    } as unknown as DataTransfer;
}

/** An event that carries it, as the browser would fire it. */
export function transferEvent(type: 'dragover' | 'drop' | 'paste', content: TransferContent): Event {
    const event = new Event(type, { bubbles: true, cancelable: true });
    Object.defineProperty(event, type === 'paste' ? 'clipboardData' : 'dataTransfer', { value: transfer(content) });
    return event;
}
