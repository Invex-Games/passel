import { afterEach, describe, expect, it, vi } from 'vitest';
import fileFixture from '../../../docs/api/fixtures/items/file.json' with { type: 'json' };
import fileTooLarge from '../../../docs/api/fixtures/problems/file-too-large.json' with { type: 'json' };
import serverStorageFull from '../../../docs/api/fixtures/problems/server-storage-full.json' with { type: 'json' };
import storageFull from '../../../docs/api/fixtures/problems/storage-full.json' with { type: 'json' };
import tooManyItems from '../../../docs/api/fixtures/problems/too-many-items.json' with { type: 'json' };
import sendFixture from '../../../docs/api/fixtures/send/file.json' with { type: 'json' };
import uploadFixture from '../../../docs/api/fixtures/uploads/upload.json' with { type: 'json' };
import {
    ApiClient,
    ApiError,
    fileTooLargeProblemType,
    serverStorageFullProblemType,
    storageFullProblemType,
    tooManyItemsProblemType,
} from '../src/api.ts';
import { formatSize, maxFileSize, saveFile, uploadName, type Downloader } from '../src/files.ts';
import { parseItem, parseUpload } from '../src/types.ts';
import { xhrUpload } from '../src/upload.ts';
import { fakeXhr } from '../testing/fake-server.ts';
import { origin, setup } from './helpers.ts';

afterEach(() => {
    vi.unstubAllGlobals();
});

describe('the file fixtures', () => {
    it('reads a file item and an upload', () => {
        expect(parseItem(fileFixture)).toEqual(fileFixture);
        expect(parseUpload(uploadFixture)).toEqual(uploadFixture);
    });

    it('skips a file it cannot read', () => {
        for (const broken of [{ size: '12' }, { size: -1 }, { name: null }, { mediaType: undefined }])
            expect(parseItem({ ...fileFixture, ...broken })).toBeUndefined();
        expect(parseItem({ ...fileFixture, size: 0 })).toMatchObject({ size: 0 });
    });

    it('knows the four refusals by the types the API gives them', () => {
        expect(fileTooLarge).toMatchObject({ type: fileTooLargeProblemType, status: 413 });
        expect(storageFull).toMatchObject({ type: storageFullProblemType, status: 409 });
        expect(serverStorageFull).toMatchObject({ type: serverStorageFullProblemType, status: 507 });
        expect(tooManyItems).toMatchObject({ type: tooManyItemsProblemType, status: 409 });
    });
});

describe('uploading, sending and downloading', () => {
    it('uploads the bytes, sends them with a name, and downloads them again', async () => {
        const { fake, api } = setup();
        let contentType: string | null = null;
        let url = '';
        fake.intercept = (request) => {
            if (new URL(request.url).pathname === '/api/uploads') {
                contentType = request.headers.get('Content-Type');
                url = request.url;
            }
            return undefined;
        };
        const upload = await api.uploadFile(new File(['%PDF-1.7 menu'], 'Café menu.pdf', { type: 'application/pdf' }));
        expect(upload).toMatchObject({ size: 13, mediaType: 'application/pdf' });
        // The name goes only in the send's JSON.
        expect(url).toBe(`${origin}/api/uploads`);
        expect(contentType).toBe('application/octet-stream');
        expect(fake.items('dev')).toEqual([]);

        const item = await api.sendItem({ ...sendFixture, kind: 'file', uploadId: upload.id });
        expect(item).toMatchObject({ kind: 'file', name: 'Café menu.pdf', size: 13, mediaType: 'application/pdf' });

        const progress: number[] = [];
        const saved = await api.downloadFile(item!.id, { onProgress: (bytes) => progress.push(bytes) });
        expect(await saved.text()).toBe('%PDF-1.7 menu');
        expect(progress.at(-1)).toBe(13);
    });

    it('never gives a download a type a browser would show as a page', async () => {
        const { fake, api } = setup();
        const item = fake.storeFile('dev', 'page.html', '<script>alert(1)</script>');
        fake.intercept = async (_request, next) => {
            const response = await next();
            return new Response(response.body, { headers: { 'Content-Type': 'text/html' } });
        };
        expect((await api.downloadFile(item.id)).type).toBe('application/octet-stream');
    });

    it('takes an empty file', async () => {
        const { api } = setup();
        const upload = await api.uploadFile(new File([], 'empty.txt'));
        const item = await api.sendItem({ kind: 'file', uploadId: upload.id, name: 'empty.txt' });
        expect(item).toMatchObject({ size: 0 });
        expect((await api.downloadFile(item!.id)).size).toBe(0);
    });

    it('sends an upload only once', async () => {
        const { api } = setup();
        const { id } = await api.uploadFile(new File(['x'], 'x.txt'));
        await api.sendItem({ kind: 'file', uploadId: id, name: 'x.txt' });
        const error = await api.sendItem({ kind: 'file', uploadId: id, name: 'x.txt' }).catch((e: unknown) => e);
        expect(error).toMatchObject({ status: 400 });
        expect((error as ApiError).problem?.errors?.uploadId).toHaveLength(1);
    });

    it('never retries an upload', async () => {
        const { fake, api } = setup();
        fake.intercept = () => new Response(null, { status: 503 });
        await expect(api.uploadFile(new File(['x'], 'x.txt'))).rejects.toMatchObject({ status: 503 });
        expect(fake.requests).toEqual(['POST /api/uploads']);
    });

    it('answers the refusals with their problems', async () => {
        const { fake, api } = setup({ maxFileBytes: 10, maxUserBytes: 15 });
        const upload = (size: number) => api.uploadFile(new Blob(['x'.repeat(size)])).catch((e: unknown) => e as ApiError);
        expect(await upload(11)).toMatchObject({ status: 413, problem: { type: fileTooLargeProblemType } });
        await upload(10);
        expect(await upload(6)).toMatchObject({ status: 409, problem: { type: storageFullProblemType } });
        fake.diskFull = true;
        expect(await upload(5)).toMatchObject({ status: 507, problem: { type: serverStorageFullProblemType } });
    });

    it('has the refusal of the contract from the fake API at the item limit, for an upload and for a send of any kind', async () => {
        const { traceId: _, ...expected } = tooManyItems;
        const { fake, api } = setup();
        const { id } = await api.uploadFile(new File(['x'], 'x.txt'));
        for (let i = 0; i < 10_000; i++) fake.store('dev', { kind: 'note', text: 'x' });
        const refused = { status: 409, problem: expect.objectContaining(expected), outcomeUnknown: false };
        await expect(api.uploadFile(new File(['x'], 'x.txt'))).rejects.toMatchObject(refused);
        await expect(api.sendItem({ kind: 'note', text: 'x' })).rejects.toMatchObject(refused);
        await expect(api.sendItem({ kind: 'link', url: 'https://example.com/' })).rejects.toMatchObject(refused);
        await expect(api.sendItem({ kind: 'file', uploadId: id, name: 'x.txt' })).rejects.toMatchObject(refused);

        // The upload still waits, and is sent once there is room.
        fake.remove('dev', fake.items('dev')[0]!.id);
        await expect(api.sendItem({ kind: 'file', uploadId: id, name: 'x.txt' })).resolves.toMatchObject({ name: 'x.txt' });
        const again = await api.sendItem({ kind: 'file', uploadId: id, name: 'x.txt' }).catch((e: unknown) => e as ApiError);
        expect(again).toMatchObject({ status: 400, problem: { errors: { uploadId: [expect.any(String)] } } });
    });

    it('says that a download broke off, or that it was cancelled', async () => {
        const { fake, api } = setup();
        const item = fake.storeFile('dev', 'a.txt', 'half');
        const broken = () =>
            new Response(
                new ReadableStream({
                    start(controller) {
                        controller.enqueue(new Uint8Array(2));
                    },
                    pull(controller) {
                        controller.error(new TypeError('network error'));
                    },
                }),
            );
        fake.intercept = broken;
        await expect(api.downloadFile(item.id)).rejects.toMatchObject({ name: 'ApiError', status: 0 });

        const controller = new AbortController();
        const cancelled = api.downloadFile(item.id, { signal: controller.signal, onProgress: () => controller.abort() });
        await expect(cancelled).rejects.toMatchObject({ name: 'AbortError' });
    });
});

describe('xhrUpload', () => {
    function xhrApi() {
        const { fake } = setup();
        vi.stubGlobal('XMLHttpRequest', fakeXhr((url, init) => fake.fetch(url, init)));
        vi.stubGlobal('fetch', fake.fetch);
        // Given no `fetch`, the client uploads with XMLHttpRequest, as in a page.
        return { fake, api: new ApiClient({ baseUrl: origin }) };
    }

    it('reports how much has gone', async () => {
        const { api } = xhrApi();
        const progress: number[] = [];
        const upload = await api.uploadFile(new Blob(['twelve bytes']), { onProgress: (bytes) => progress.push(bytes) });
        expect(upload.size).toBe(12);
        expect(progress).toEqual([6, 12]);
    });

    it('answers a refusal with its headers and its problem', async () => {
        const { fake, api } = xhrApi();
        fake.limitNext('/api/uploads', 42);
        const error = (await api.uploadFile(new Blob(['x'])).catch((e: unknown) => e)) as ApiError;
        expect(error).toMatchObject({ status: 429, retryAfterMs: 42_000 });
        expect(error.problem?.title).toBe('Too Many Requests');
    });

    it('reports no response as status 0, and a cancelled upload as an abort', async () => {
        const { fake, api } = xhrApi();
        fake.intercept = () => {
            throw new TypeError('Failed to fetch');
        };
        await expect(api.uploadFile(new Blob(['x']))).rejects.toMatchObject({ status: 0 });

        const controller = new AbortController();
        const upload = api.uploadFile(new Blob(['x']), { signal: controller.signal });
        controller.abort();
        await expect(upload).rejects.toMatchObject({ name: 'AbortError' });
        await expect(xhrUpload(origin, { headers: {}, body: new Blob(), signal: controller.signal })).rejects.toMatchObject({
            name: 'AbortError',
        });
    });
});

describe('uploadName', () => {
    it('keeps a name the API takes exactly', () => {
        for (const name of ['Café menu.pdf', '.gitignore', 'a:b?.txt', ' spaces .txt', '日本語.md', 'x'.repeat(255)])
            expect(uploadName(name)).toBe(name);
    });

    it('replaces what the API refuses, so that a file is not uploaded in vain', () => {
        expect(uploadName('a/b\\c\n\u0085d.txt')).toBe('a_b_c__d.txt');
        for (const name of ['', '  ', '.', '..']) expect(uploadName(name)).toBe('file');
    });

    it('cuts a long name before its extension, and never through a surrogate pair', () => {
        const cut = uploadName(`${'x'.repeat(300)}.tar`);
        expect(cut).toHaveLength(255);
        expect(cut.endsWith('x.tar')).toBe(true);
        const emoji = uploadName(`${'x'.repeat(250)}😀.txt`);
        expect(emoji).toBe(`${'x'.repeat(250)}.txt`);
        expect(uploadName(`${'x'.repeat(200)}.${'y'.repeat(200)}`)).toHaveLength(255);
    });
});

describe('formatSize', () => {
    it('reads in binary units, as the limits are', () => {
        expect(formatSize(0)).toBe('0 bytes');
        expect(formatSize(1)).toBe('1 byte');
        expect(formatSize(1023)).toBe('1023 bytes');
        expect(formatSize(1024)).toBe('1 KB');
        expect(formatSize(182_044)).toBe('178 KB');
        expect(formatSize(1_572_864)).toBe('1.5 MB');
        expect(formatSize(1024 * 1024 - 1)).toBe('1 MB');
        expect(formatSize(maxFileSize)).toBe('100 MB');
        expect(formatSize(1024 ** 3)).toBe('1 GB');
    });
});

describe('saveFile', () => {
    it('clicks a hidden link that downloads, and opens nothing', () => {
        vi.useFakeTimers();
        try {
            const clicked: unknown[] = [];
            const link = { click: () => clicked.push({ ...link }), remove: vi.fn(), href: '', download: '', rel: '', hidden: false };
            const downloader = {
                document: { createElement: vi.fn(() => link), body: { append: vi.fn() } },
                createObjectURL: vi.fn(() => 'blob:passel'),
                revokeObjectURL: vi.fn(),
            };
            saveFile({ body: new Blob(['x']), fileName: 'page.html' }, downloader as unknown as Downloader);
            expect(downloader.document.createElement).toHaveBeenCalledWith('a');
            expect(clicked).toEqual([expect.objectContaining({ href: 'blob:passel', download: 'page.html', hidden: true })]);
            // No target: without one, and with `download`, the browser never opens the bytes.
            expect(clicked[0]).not.toHaveProperty('target');
            expect(link.remove).toHaveBeenCalled();
            expect(downloader.revokeObjectURL).not.toHaveBeenCalled();
            vi.advanceTimersByTime(60_000);
            expect(downloader.revokeObjectURL).toHaveBeenCalledWith('blob:passel');
        } finally {
            vi.useRealTimers();
        }
    });
});
