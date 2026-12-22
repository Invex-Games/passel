// Serves the fake API over HTTP, so the web app and the extension can run before the real API does:
//
//   npm run stub --workspace @passel/core
//
// PORT sets the port (5080 by default). It listens on the loopback address only, since anyone can sign in as
// `Dev dev`; HOST sets another address, such as 0.0.0.0 to reach it from a phone. PASSEL_STUB_CORS=1 adds CORS
// headers, for opening a client's page outside its own origin. It pings every 20 s like the real API, and starts
// with a few sample items for the user `dev`, and three sample devices: as on the real API, the development sign-in
// is none of them, so it can sign them out but no device is marked as this one. As on the API, `Dev <user> <device>`
// signs in as that device, made on its first request. It prints each client error report it takes, and takes at most 10 a
// minute, answering 429 after that as the real API does.
//
// It has the API's rate limits: 60 sends a minute per user, 10 Google sign-ins and 30 refreshes a minute. To see a
// client hit one without sending 60 notes, lower it: PASSEL_STUB_SENDS_PER_MINUTE, PASSEL_STUB_SIGN_INS_PER_MINUTE and
// PASSEL_STUB_REFRESHES_PER_MINUTE (0 turns that limit off). Uploads have their own 60: PASSEL_STUB_UPLOADS_PER_MINUTE.
//
// It keeps files in memory, under the API's limits. To see a client's upload refused, lower them: PASSEL_STUB_FILE_MB
// (100, the largest file), PASSEL_STUB_STORAGE_MB (1024, all of a user's files), or set PASSEL_STUB_DISK_FULL=1 for the
// server's own disk being full. Unlike the API, it reads the whole upload before it refuses it. The thumbnail of an image
// is the image itself, not a smaller copy.

import { createServer } from 'node:http';
import { Readable } from 'node:stream';
import { FakePassel } from './fake-server.ts';

const port = Number(process.env.PORT ?? 5080);
const host = process.env.HOST ?? '127.0.0.1';
const fake = new FakePassel({
    retryMs: 3000,
    pingMs: 20_000,
    cors: process.env.PASSEL_STUB_CORS === '1',
    clientErrorsPerMinute: 10,
    sendsPerMinute: limit('PASSEL_STUB_SENDS_PER_MINUTE', 60),
    signInsPerMinute: limit('PASSEL_STUB_SIGN_INS_PER_MINUTE', 10),
    refreshesPerMinute: limit('PASSEL_STUB_REFRESHES_PER_MINUTE', 30),
    uploadsPerMinute: limit('PASSEL_STUB_UPLOADS_PER_MINUTE', 60),
    maxFileBytes: limit('PASSEL_STUB_FILE_MB', 100) * 1024 * 1024,
    maxUserBytes: limit('PASSEL_STUB_STORAGE_MB', 1024) * 1024 * 1024,
});
fake.diskFull = process.env.PASSEL_STUB_DISK_FULL === '1';

function limit(name: string, fallback: number): number {
    const value = Number(process.env[name] ?? fallback);
    return Number.isInteger(value) && value >= 0 ? value : fallback;
}
fake.onClientError = (report) => console.error('Client error report:', report);

fake.store('dev', { kind: 'link', url: 'https://github.com/Invex-Games/passel', title: 'Passel on GitHub' });
fake.store('dev', { kind: 'note', text: 'Sent from the stub API.\nNotes keep their line breaks.' });
fake.store('dev', { kind: 'link', url: 'https://example.com/article?id=42', title: null });
fake.storeFile('dev', 'Shopping list.txt', 'Milk\nBread\nCoffee\n');

const ago = (minutes: number) => new Date(Date.now() - minutes * 60_000).toISOString();
fake.addDevice('dev', { name: 'Pixel 8', kind: 'android', push: true, signedInAt: ago(60 * 24 * 9), lastSeenAt: ago(4) });
fake.addDevice('dev', { name: 'Chrome on Windows', kind: 'extension', signedInAt: ago(60 * 24 * 30), lastSeenAt: ago(60 * 26) });
fake.addDevice('dev', { signedInAt: ago(60 * 24 * 40), lastSeenAt: ago(60 * 24 * 12) });

const server = createServer(async (req, res) => {
    const controller = new AbortController();
    res.on('close', () => controller.abort());

    try {
        // Reading the body is inside the try: a client that goes away mid-upload must not stop the stub.
        const chunks: Buffer[] = [];
        for await (const chunk of req) chunks.push(chunk as Buffer);
        const headers = new Headers();
        for (const [name, value] of Object.entries(req.headers)) {
            if (typeof value === 'string') headers.set(name, value);
        }

        const response = await fake.fetch(`http://localhost:${port}${req.url}`, {
            method: req.method,
            headers,
            body: chunks.length > 0 ? Buffer.concat(chunks) : undefined,
            signal: controller.signal,
        });
        res.writeHead(response.status, Object.fromEntries(response.headers));
        res.flushHeaders();
        if (!response.body) {
            res.end();
            return;
        }
        const body = Readable.fromWeb(response.body as never);
        body.on('error', () => res.destroy());
        body.pipe(res);
    } catch {
        if (!res.headersSent) res.writeHead(500);
        res.end();
    }
});

server.listen(port, host, () => {
    console.log(`Passel stub API on http://localhost:${port}/api (user "dev" has sample items and devices)`);
});
