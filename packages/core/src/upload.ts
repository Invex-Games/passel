// How a file's bytes are sent. `fetch` can't say how much of a request's body has gone, so a page uses
// XMLHttpRequest, which can. A service worker has no XMLHttpRequest, and uploads nothing.

import { abortError } from './timing.ts';

export interface UploadInit {
    readonly headers: Readonly<Record<string, string>>;
    readonly body: Blob;
    readonly signal?: AbortSignal;
    /** Called as the body goes, with the bytes sent so far. */
    readonly onProgress?: (sent: number) => void;
}

/**
 * Posts a file once and answers the response, whatever its status. Rejects with an `AbortError` once `signal`
 * aborts, and with any other error when there was no response, as `fetch` does.
 */
export type UploadTransport = (url: string, init: UploadInit) => Promise<Response>;

/** Uploads with `fetch`, which reports no progress until the whole body has gone. */
export function fetchUpload(fetch: typeof globalThis.fetch): UploadTransport {
    return async (url, { headers, body, signal, onProgress }) => {
        const response = await fetch(url, { method: 'POST', headers, body, signal, cache: 'no-store' });
        onProgress?.(body.size);
        return response;
    };
}

/** Uploads with XMLHttpRequest, for its progress events. */
export const xhrUpload: UploadTransport = (url, { headers, body, signal, onProgress }) =>
    new Promise((resolve, reject) => {
        if (signal?.aborted) {
            reject(abortError(signal));
            return;
        }
        const xhr = new XMLHttpRequest();
        const onAbort = () => xhr.abort();
        const settle = (outcome: () => void) => {
            signal?.removeEventListener('abort', onAbort);
            outcome();
        };
        xhr.open('POST', url);
        for (const [name, value] of Object.entries(headers)) xhr.setRequestHeader(name, value);
        if (onProgress) xhr.upload.onprogress = (event) => onProgress(event.loaded);
        xhr.onload = () =>
            settle(() => {
                try {
                    resolve(toResponse(xhr));
                } catch (error) {
                    reject(error);
                }
            });
        xhr.onerror = () => settle(() => reject(new TypeError('The upload got no response')));
        xhr.onabort = () => settle(() => reject(signal ? abortError(signal) : new DOMException('The upload was aborted', 'AbortError')));
        signal?.addEventListener('abort', onAbort, { once: true });
        xhr.send(body);
    });

function toResponse(xhr: XMLHttpRequest): Response {
    const headers = new Headers();
    for (const line of xhr.getAllResponseHeaders().split('\r\n')) {
        const colon = line.indexOf(':');
        if (colon > 0) headers.append(line.slice(0, colon), line.slice(colon + 1).trim());
    }
    // These have no body, and Response refuses one.
    const empty = xhr.status === 204 || xhr.status === 205 || xhr.status === 304;
    return new Response(empty ? null : xhr.responseText, { status: xhr.status, headers });
}
