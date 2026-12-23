# The Passel API contract

[`openapi.yaml`](openapi.yaml) is the HTTP contract that the API, the web app, the extension and the Android app are built against. This page covers what OpenAPI expresses badly: authentication, the conventions every endpoint shares, ordering and paging, and the live event stream. Where the two disagree, fix whichever is wrong in the same pull request.

**Scope:** milestone 2's thin slice (read the current user, send a note or a link, read the feed, delete an item, and see changes live), milestone 3's anonymous [error reports](#client-error-reports), [Google sign-in](#google-sign-in) with Passel's own tokens, [deleting and exporting the account](#deleting-and-exporting-the-account), [devices and push](#devices-and-push), and [files](#files) with their [thumbnails](#thumbnails). The development sign-in stays, in Development only. Everything else is listed under [Later](#later) with a line each, and gets its full contract when it is built.

## Endpoints

| Endpoint | What it does |
|-|-|
| `GET /api/health` | Whether the API can reach its database, and its version. Needs no credentials |
| `POST /api/auth/google` | Exchanges a Google ID token for Passel's tokens. Needs no credentials |
| `POST /api/auth/refresh` | Swaps a refresh token for new tokens. Needs no credentials |
| `POST /api/auth/sign-out` | Signs the installation out. Needs no credentials |
| `GET /api/me` | The signed-in user |
| `DELETE /api/me` | Deletes the signed-in user's account, at once |
| `GET /api/me/export` | The signed-in user's items, as one JSON file |
| `GET /api/me/export/files` | The signed-in user's files, as one zip |
| `GET /api/items` | The feed: one page of items, newest first |
| `POST /api/items` | Sends a note, a link or an uploaded file |
| `GET /api/items/{id}` | One item |
| `DELETE /api/items/{id}` | Deletes an item, and a file's bytes with it |
| `POST /api/uploads` | Uploads a file's bytes, for a send to name |
| `GET /api/items/{id}/file` | Downloads a file's bytes, whole or in part |
| `GET /api/items/{id}/thumbnail` | A small picture of an image file |
| `GET /api/events` | The live event stream |
| `GET /api/devices` | The signed-in user's devices |
| `PUT /api/devices/current` | Names the caller's own device |
| `PUT /api/devices/current/push` | Sets the caller's own device's FCM token |
| `DELETE /api/devices/current/push` | Clears it |
| `DELETE /api/devices/{id}` | Signs a device out |
| `POST /api/client-errors` | Reports a client's unhandled error. Needs no credentials |

## Where the API lives

The API serves every route under `/api` itself, so the paths are the same everywhere ([0003](../decisions/0003-one-origin.md)).

- **Production:** `https://passel.link/api/...`, on the web app's origin, with Caddy routing `/api` to the API.
- **Under Aspire:** the API's `http` endpoint is on a fixed port, `http://localhost:5080`, which is every client's development default. The AppHost also hands that address to the web app and the extension:
  - **The web app:** its Vite dev server proxies `/api` to the API, so the browser sees one origin as it does in production, and the web app always calls relative `/api/...` paths.
  - **The extension:** WXT's environment carries the API's origin. The unpacked development build has a host permission for it, so the service worker's requests need no CORS.
  - **The Android app:** a `--dart-define` carries the API's origin, through `10.0.2.2` on the emulator; the default is `http://10.0.2.2:5080`. The app reaches the API's `http` endpoint, since the emulator doesn't trust the development certificate, so the debug build allows cleartext traffic to `10.0.2.2` and `localhost` only.

The API sends no CORS headers in milestone 2.

## Authentication

Every endpoint but `GET /api/health`, `POST /api/client-errors` and the three under `/api/auth` needs an `Authorization` header, of one of two schemes:

| Scheme | Header | Where |
|-|-|-|
| Passel's access token | `Authorization: Bearer <access token>` | Everywhere |
| The development scheme | `Authorization: Dev <user>` | Development only, so local runs and tests need no Google |

- **401:** a missing header, a scheme the environment doesn't take, or credentials the API refuses get **401**. Its body may be empty, so clients must not require a problem body on a 401. Outside Development its `WWW-Authenticate` names `Bearer`.
- **The event stream needs the header too.** A browser's `EventSource` can't send one, so the web app and the extension read the stream with `fetch` ([Live events](#live-events)).

### Google sign-in

Google is the only sign-in ([0005](../decisions/0005-sign-in-providers.md)). As the proof of concept learned ([notes](../poc-notes.md)), a client exchanges a Google ID token once for Passel's own tokens, and from then on talks to Passel only. The numbers are [0017](../decisions/0017-tokens-and-limits.md)'s.

1. **The client asks Google for an ID token,** passing a nonce it generates: a new random value, such as 16 random bytes in hex, for every sign-in. Each client uses its own OAuth client: the web app and the extension their own, and the Android app the web client id as its server client id, which Google's Android sign-in asks for. Clients ask for the `openid`, `profile` and `email` scopes: the token's verified email is how the owner can let someone past the [signup cap](#the-signup-cap) by address. The API never stores it.
2. **It sends the token and the nonce** to `POST /api/auth/google`:

   ```json
   { "idToken": "EXAMPLE.google-id-token.NOT-REAL", "nonce": "example-nonce-0123456789" }
   ```

   The API checks the token's signature against Google's published keys, its issuer, that its audience is one of Passel's three client ids, its expiry, and that its `nonce` equals the one sent. It finds the user by the token's issuer and subject, never by email, and creates the account on its first sign-in. The user's `name` is the Google profile's name, kept up to date at each sign-in.
3. **It answers 200 with Passel's tokens:**

   ```json
   { "accessToken": "EXAMPLE.passel-access-token.NOT-REAL", "expiresIn": 900, "refreshToken": "00000000000000000000000000000000.EXAMPLE-refresh-token-NOT-REAL-000000000000", "user": { "id": "Rb4nT8kWq2Lm9Zx3VcP7sYd", "name": "Sam Example" } }
   ```

   A token Google's checks refuse gets **401**; a missing or empty `idToken` or `nonce` gets **400**. A sign-in that would create an account past the [signup cap](#the-signup-cap) gets **403** "Passel is full", and one past the [rate limit](#rate-limits) **429**.

#### The signup cap

Passel has room for a fixed number of accounts, 100 unless the owner sets another, and the owner's counts ([0006](../decisions/0006-signup-cap.md)).

- **Only a new account is refused.** A sign-in for an account that exists always succeeds, on any device, even when the owner has lowered the cap below the accounts there are.
- **The refusal** is **403**, with this problem, and creates nothing: no account, no installation. Clients recognise it by its `type` and show the "Passel is full" page. There is no waitlist, and nothing about the person is kept:

  ```json
  { "type": "https://passel.link/problems/full", "title": "Passel is full", "status": 403, "detail": "Passel has room for no more accounts, so it can't create one for this Google account.", "traceId": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00" }
  ```

  The `type` is an identifier: nothing is served at that address.
- **Past the cap,** only the owner's allow list gets in, by Google subject or by a verified email. There are no invites from users and no admin UI; the owner sets both in the server's configuration ([Deploying](../deploying.md#the-signup-cap)).
- **A deleted account frees its place:** the cap counts the accounts that exist.
- **Concurrent sign-ins** queue for the last place, so two at once can't both take it.

**The tokens:**

- **The access token** is sent as `Authorization: Bearer <accessToken>` on every other request. It lasts 15 minutes; `expiresIn` says how many seconds it has from the response, so clients don't depend on their own clock. It is opaque to clients.
- **The refresh token** belongs to one installation: each sign-in is a new one. It lasts until 90 days pass without it being used. Clients keep it in the platform's secure storage and never log it.
- **Responses that carry tokens** have `Cache-Control: no-store`.

**Refreshing.** `POST /api/auth/refresh` with `{ "refreshToken": "..." }` answers like the sign-in, with a new access token and a **new refresh token**. The one sent stops working.

- **Refresh before the access token expires,** or when a request gets 401, then retry that request once with the new token.
- **One refresh at a time.** Sending a refresh token that was already rotated is taken as a stolen copy in use: the API signs that installation out, and every token it holds stops working. So a client never runs two refreshes at once, and always stores the new refresh token before it uses the new access token. The web app's tabs share one refresh token, so they must take turns, for example with a Web Lock.
- **A refresh whose response is lost** leaves the client holding a refresh token the server has already rotated. Sending it again signs the installation out, so the user signs in again. That is the price of reuse detection.
- **A 401 from refresh** means the installation is signed out (expired, reused, signed out, or its account gone). The client clears its tokens and shows the sign-in page.

**Signing out.** `POST /api/auth/sign-out` with `{ "refreshToken": "..." }` revokes the installation, and its access tokens are refused from the next request on. Its open event streams end at once, on every instance of the API. Another device of the account can sign it out too, to the same effect ([Signing a device out](#signing-a-device-out)), and so does a reused refresh token. It answers **204** for any refresh token, known, rotated or not, so a client can sign out without checking anything first; only a body that isn't JSON gets a 400 or 415.

**Event streams** end when the access token that opened them expires: the server closes the stream, and the client reconnects with a fresh token as after any other close. They end sooner, at once, when their installation is signed out: by its own sign-out, by a reused refresh token, or from another device. A stream opened with the development scheme has no token and doesn't end on its own, though one of a development device ends when that device is signed out.

### The development scheme

```
Authorization: Dev dev
```

- **The user name** after `Dev ` is 1 to 64 characters from `A-Z`, `a-z`, `0-9`, `.`, `_` and `-`. Names are case-sensitive.
- **Users are created on first use:** the first request with a new name creates that user, and every later request with the same name is the same user. Each name is its own user with its own items. A development user is never the same user as a Google one.
- **Development only:** the API accepts the scheme only when its environment is Development. In any other environment, the request gets 401.
- **Only development builds send it.** The web app's and the extension's production builds always sign in with Google.
- **Every client takes the name from its development configuration, and defaults to `dev`.** With nothing configured, all three clients are the same user, so a note sent from one appears on the others.
- **A name that breaks the rules** gets 401.
- **A device, optionally:** `Authorization: Dev <user> <device>`, with one space and a device name under the same rules, signs in as that device ([Under the development scheme](#under-the-development-scheme)), for example `Dev dev android` for a debug Android build that tests push.

## Conventions

### JSON

- **Bodies are JSON** in UTF-8 (`application/json`), with camelCase property names. The exceptions are files' bytes: an [upload](#uploading)'s request, a [download](#downloading)'s response, a [thumbnail](#thumbnails), and the zip of an [export](#exporting-the-files).
- **Responses always include nullable properties,** as `null` when they have no value. In requests, an optional property may be left out or sent as `null`, to the same effect.
- **Unknown properties are ignored,** by the API in requests and by the clients in responses. New properties can arrive without a new API version.
- **Requests are at most 1 MB.** That holds the longest note even when every character is written as a `\uXXXX` escape. A larger body gets **413**, and a body that isn't `application/json` gets **415**. An [upload](#uploading) has its own limit and takes any type.

### Items

An item is a note, a link or a file. The `kind` property says which, and the other properties depend on it:

| `kind` | Properties |
|-|-|
| `note` | `id`, `createdAt`, `text` |
| `link` | `id`, `createdAt`, `url`, `title` (nullable) |
| `file` | `id`, `createdAt`, `name`, `size`, `mediaType` |

```json
{ "kind": "note", "id": "x7Kp2mQ9vR4tL8wN3bZ6cHf", "createdAt": "2026-12-17T10:15:30.123Z", "text": "Pick up milk" }
{ "kind": "link", "id": "Gm3xV9pQ2wK7rT4nB8cZ5hL", "createdAt": "2026-12-17T10:14:02.481Z", "url": "https://example.com/article?id=42", "title": null }
{ "kind": "file", "id": "Vc5hB2nK8sJ4dF7gR3tY9wQe", "createdAt": "2026-12-22T08:05:44.017Z", "name": "Café menu.pdf", "size": 182044, "mediaType": "application/pdf" }
```

- **`kind` may come anywhere among the properties** of a request, not only first. (In System.Text.Json this means `AllowOutOfOrderMetadataProperties`.)
- **Clients skip an item whose `kind` they don't know,** in the list and in events. App versions from before files skip a `file` this way, and later kinds rely on it too.
- **Text is stored exactly as sent.** Nothing is trimmed or normalised. Lengths are counted in UTF-16 code units, which is what .NET, Dart and JavaScript all count as a string's length.
- **Clients choose the kind from what was typed.** When the text, trimmed, is a single absolute URL that starts with `http://` or `https://`, has a host whose ASCII characters are only letters, digits, `-`, `.` and `_` (or a bracketed IPv6 address) and which has no empty label (one trailing dot is fine), is at most 2,048 code units and has no whitespace or control characters inside, the client sends it, trimmed, as a link: with no title when it was typed, and with the page's title when it is a page shared from the Android share sheet or a tab sent from the extension. Anything else is sent as a note, exactly as typed. The test is stricter than the API's, so text it calls a link is never refused ([`compose.ts`](../../packages/core/src/compose.ts) in the web clients).
- **"Whitespace only" is the API's test,** .NET's `string.IsNullOrWhiteSpace`. Dart's and JavaScript's `trim` treat a few characters differently (U+FEFF, for example). Clients may check first, to disable the Send button, but the API's answer decides.

| Field | Rule |
|-|-|
| `text` | 1 to 65,536 code units, and not whitespace only |
| `url` | An absolute `http` or `https` URL, at most 2,048 code units |
| `title` | `null`, or 1 to 256 code units and not whitespace only. Optional when sending |
| `name` | A file's name: 1 to 255 code units, not whitespace only, with no `/`, `\` or control characters, and not `.` or `..` |
| `size` | A file's size in bytes, at most 104,857,600 (100 MB). It may be 0 |
| `mediaType` | A file's type, [told from its first bytes](#sending-a-file) |

### The item limit

A user keeps at most **10,000 items**: links, notes and files count together ([0020](../decisions/0020-item-limit.md)). At the limit, a send of any kind gets **409** with the `type` `https://passel.link/problems/too-many-items` ([fixture](fixtures/problems/too-many-items.json)) until the user deletes something. Nothing is ever deleted to make room.

- **What counts** is what the user has now, so deleting one item makes room for one. An upload that waits to be sent isn't an item yet.
- **A refused send wasn't stored.** It can be sent again once something is deleted, and that makes no copy. A refused file's upload still waits, so only the send is repeated.
- **An upload is refused early.** `POST /api/uploads` gets the same 409 when the user is at the limit already, before the API reads the body. The send still decides, because other items can arrive while a file uploads.
- **A file's upload is checked before the limit.** Sending an upload that was sent already gets the [400 with `uploadId`](#sending-a-file) at the limit too. So a client whose answer was lost still learns that the file arrived, even when that file took the last place.
- **Sends at once** are counted one after the other, so exactly as many are stored as there is room for.
- **What clients show** is the problem's `detail`, as it is, on its own or after words such as "Couldn't send: ". It gives the limit, and says to delete something.
- **A user who has more than the limit,** as after it was lowered, keeps everything. Sends work again once the user has fewer items than the limit.

### Ids

- **Ids are opaque strings** of 1 to 32 characters from `0-9`, `A-Z` and `a-z`. Clients compare them for equality only, and never parse them or sort by them.
- **On the server,** an id is a version 7 `Guid` encoded with Sqids, using an alphabet from the server's secrets ([poc-notes](../poc-notes.md)). Version 7 `Guid`s sort in creation order, but their Sqids encodings don't sort as strings.
- **Item ids, upload ids and user ids** are separate spaces. A file's item doesn't have its upload's id.
- **A malformed id** in a path answers **404**, the same as a missing item or another user's, so ids can't be probed.

### Timestamps

`createdAt` is UTC with millisecond precision and a `Z`, such as `2026-12-17T10:15:30.123Z`, which is what JavaScript's `toISOString` writes. The API always writes this exact form. It is for display only: clients order items as the API orders them, not by `createdAt`.

### Errors

Errors are [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457) problem details, as `application/problem+json`, in the shape ASP.NET Core writes:

```json
{
  "type": "https://tools.ietf.org/html/rfc9110#section-15.5.1",
  "title": "One or more validation errors occurred.",
  "status": 400,
  "errors": { "url": ["The URL must be an absolute http or https URL."] },
  "traceId": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00"
}
```

- **Clients branch on the HTTP status,** not on `type`, except for Passel's own `type` URIs, under `https://passel.link/problems/`. They show `detail`, or `title` when there is no `detail`. Passel's own mark the errors a client must recognise for certain. The URIs are identifiers, and nothing is served at them:

  | `type` | Status | What it means |
  |-|-|-|
  | `https://passel.link/problems/full` | 403 | The [signup cap](#the-signup-cap): Passel has room for no more accounts |
  | `https://passel.link/problems/file-too-large` | 413 | The file is over [100 MB](#the-limits) |
  | `https://passel.link/problems/storage-full` | 409 | The user's files would add up to more than [1 GB](#the-limits). Deleting a file makes room |
  | `https://passel.link/problems/too-many-items` | 409 | The user has [10,000 items](#the-item-limit) already. Deleting one makes room. For a send and for an upload |
  | `https://passel.link/problems/server-storage-full` | 507 | [The server's disk](#the-limits) is short of space. Nothing the user does helps |

- **A validation problem** (400) has `errors`, keyed by the field's JSON name, or by the query parameter's name for `cursor` and `limit`. The messages are for people. A body that can't be read at all (malformed JSON, a missing or unknown `kind`) gets a 400 that may have no `errors`.

| Status | When |
|-|-|
| 200, 201, 204 | Success. A send answers **201** with the whole item and a `Location` of `/api/items/{id}`; a delete answers **204** with no body, and so does an [export of files](#exporting-the-files) for a user who has none |
| 206, 304 | A [download](#downloading): the part asked for, or nothing new since the caller's copy |
| 400 | A request that breaks a rule, an invalid `cursor` or `limit`, a deletion that doesn't name the caller's account, a send that names no upload waiting to be sent, or an upload that ended early |
| 401 | No credentials, or credentials the API doesn't accept: refresh once, then sign in again. The body may be empty |
| 403 | A sign-in that would create an account past the [signup cap](#the-signup-cap): show the "Passel is full" page |
| 404 | A malformed id, a missing item, or another user's item. For a download, also an item that isn't a file. For a [thumbnail](#thumbnails), also a file that has none |
| 408 | An upload that stopped arriving |
| 409 | A send or an upload of a user who is at the [item limit](#the-item-limit), or an upload that doesn't fit in the user's 1 GB: show the problem, and let the user delete something |
| 413 | A request body over 1 MB, or over 16 KB for an error report, an `/api/auth` request or a deletion. For an upload, over 100 MB |
| 415 | A request body that isn't `application/json`. Never for an upload |
| 416 | A download's range that starts past the end of the file |
| 429 | Over a [rate limit](#rate-limits): wait the seconds in `Retry-After`, then try again |
| 507 | An upload that the server's disk has no room for. Clients don't retry it on their own |
| Other 5xx | A server fault. Clients retry `GET` and `DELETE` with backoff, but not a send (see below) |

**Retrying a send.** `POST /api/items` isn't idempotent yet ([Later](#later)): a send that fails with a 5xx, or with no response at all, may still have been stored. Clients don't retry it on their own. They show the send as failed and let the user send it again. If it was stored after all, it arrives as `item-created`, or with the next `resync`, and the user can delete the copy. A file is the exception: [its upload is sent only once](#sending-a-file), so sending it again never makes a copy. A `DELETE` is safe to retry, because a 404 counts as success.

### Rate limits

Past a limit the API answers **429** with `Retry-After`, a whole number of seconds, at least 1, and a problem whose `title` is `Too Many Requests` ([fixture](fixtures/problems/too-many-requests.json)). It checks the limit before it reads the body, so the refused request costs nothing and changed nothing.

| What | Limit | Counted |
|-|-|-|
| `POST /api/items` | 60 sends in any 60 seconds, per user ([0017](../decisions/0017-tokens-and-limits.md)) | Every send let through, one refused as invalid or at the [item limit](#the-item-limit) too. A send refused with 429 isn't counted, so room comes back as each send turns a minute old, and `Retry-After` says when the oldest does |
| `POST /api/uploads` | 60 uploads in any 60 seconds, per user, apart from the sends ([0019](../decisions/0019-files.md)) | Every upload let through, one refused or given up too |
| `GET /api/me/export/files` | One at a time, per user ([0019](../decisions/0019-files.md)) | The [export](#exporting-the-files) that is running, until its last byte or until it is broken off. `Retry-After` is how often to ask, not when it ends |
| `GET /api/items/{id}/thumbnail` | 100 on their way at once, per user ([0019](../decisions/0019-files.md)) | The [thumbnails](#thumbnails) that are being made or wait for that. One that is made already is never refused. `Retry-After` is how often to ask |
| `POST /api/auth/google` | 10 a minute per client address | Every request let through, a refused sign-in too |
| `POST /api/auth/refresh` | 30 a minute per client address, apart from sign-in's | Every request let through, a refused refresh too |
| `POST /api/client-errors` | 10 a minute per client address, and 60 a minute in all | [Below](#client-error-reports) |

- **A 429 is not a refusal of the credentials.** A refresh that gets one leaves the refresh token working: the client keeps it, and tries again after `Retry-After`. Only a 401 signs a device out.
- **A send that gets one wasn't stored.** It can be sent again after `Retry-After`; unlike a 5xx, there is no chance it arrived.
- **Sign-out isn't limited,** so a device can always revoke its refresh token. An unknown token costs the API one lookup.
- **The client address** is the connection's address, or behind Caddy the last `X-Forwarded-For` hop, which is the address Caddy saw: the hops before it are whatever the client sent. An IPv6 address counts as its /64. Addresses are keys in the API's memory only, forgotten once idle, and neither they nor any header is logged.
- **Each API instance counts on its own,** in memory. Production runs one.

## Files

A file takes two requests: an upload of its bytes, and a send that names the upload and gives the file's name ([0019](../decisions/0019-files.md)). Until it is sent, an upload isn't an item: it is in no feed, event or export.

### Uploading

`POST /api/uploads`, with the file's bytes as the body, answers **201**:

```json
{ "id": "Tz6mW3xE9pL5kN8uA2vC7jSr", "size": 182044, "mediaType": "application/pdf" }
```

- **The body is the bytes as they are,** not a form. The request's `Content-Type` isn't used, and the file's name isn't part of this request.
- **Send a `Content-Length` when the size is known,** as `fetch` does for a `File` or a `Blob`. Then an upload that can't fit is refused before it starts. A chunked body works too, but two of them that run at once and don't both fit can both be refused.
- **Check the size first.** A client doesn't start an upload over 100 MB, and shows its own message. A refusal can come while the client is still sending, and some clients then report a network error instead of the answer.
- **One request, from start to end.** An upload that breaks off leaves nothing behind, and the client starts it again from the beginning. One that sends no bytes for two minutes gets **408**. An upload whose connection was lost can count towards the user's 1 GB for those two minutes, so a retry right after it can get **409** although the file fits.
- **It waits an hour to be sent.** After that the API deletes it, within 15 minutes, and the user uploads the file again.

### Sending a file

`POST /api/items` with the upload's `id` and the file's name answers **201** with the item, like every send:

```json
{ "kind": "file", "uploadId": "Tz6mW3xE9pL5kN8uA2vC7jSr", "name": "Café menu.pdf" }
```

- **`name`** is kept exactly as sent. It is a name, not a path: a client that has a path sends its last part. The [rules](#items) are the API's, and a file system may be stricter, so a client that saves a file replaces what its system doesn't allow.
- **An upload is sent once.** A send that names an upload already sent, one that is gone, another user's or none at all gets **400**, with `uploadId` in `errors`. After a send whose response was lost, that 400 can mean the first one arrived. Any other refused send leaves the upload waiting, so it can be corrected and sent again.
- **`mediaType`** is told from the file's first bytes, by the API. It is one of a short list of image, audio, video, archive and PDF types, `text/plain` for anything that reads as UTF-8 text, HTML and SVG included, or `application/octet-stream`. Office documents are `application/zip`. Clients use it for an icon, and don't rely on it to be exact.

### Downloading

`GET /api/items/{id}/file` answers **200** with the bytes, and the item's `mediaType` as the `Content-Type`.

- **For the owner only, with the access token.** There are no public or signed links, so a client fetches the file with its `Authorization` header and saves what it gets. A plain link or an `<img>` can't send one.
- **Another user's file** gets the same **404** as one that doesn't exist, and so does an item that isn't a file.
- **Ranges.** `Range: bytes=...` gets **206** with that part, so a download that broke off can go on where it stopped. The `ETag` is strong and never changes; send it as `If-Range`. A range past the end gets **416**. Several ranges at once get the whole file.
- **All of them at once** come as one zip, from the [export](#exporting-the-files).
- **Never shown as a page.** Every download has `Content-Disposition: attachment` with the file's name in both of its forms (`filename` in ASCII and `filename*` in UTF-8), `Content-Security-Policy: sandbox`, `X-Content-Type-Options: nosniff` and `Cache-Control: no-store`.

### Thumbnails

`GET /api/items/{id}/thumbnail` answers **200** with a small picture of an image file, for its card in the feed. It is a WebP image (`image/webp`), whatever the file is.

- **What it looks like.** It has the image's shape, the right way up, and is at most 1,024 pixels on its longer side, which is sharp across a phone's card at 3x. A smaller image keeps its size. An animation gives its first frame, and what is transparent stays transparent. None of the original's metadata is in it, such as where a photo was taken. Most photos come to well under 100 KB.
- **When to ask.** Ask for a `file` whose `mediaType` starts with `image/`, once its card is on the screen. When it was sent doesn't matter: images from before thumbnails have one too. Nothing in the item says whether there is one, so the card shows the file's icon until the picture has arrived, and keeps it if none does.
- **404 means that there is none.** Only JPEG, PNG, GIF and WebP images have one. An image in another format, such as HEIC, has none, nor does one that is damaged or too large to decode (today over 268 megapixels for a JPEG, and over 52 for the others; a progressive JPEG takes more memory to decode, so it can be too large well before 268). An item that isn't an image, a missing item and another user's get the same answer. The client keeps the icon, and doesn't ask for that item again while the app is open. An API from before thumbnails answers 404 as well, so a client needn't know which release it talks to.
- **It is made when it is first asked for,** which takes a few tenths of a second, or up to two seconds for a very large image. After that it is ready at once. Each user's are made one at a time, so a screen full of images that nobody has seen yet fills in one by one. Ask for a few at a time. A client can give up a request, as when its card leaves the screen, and loses nothing: the API makes the picture all the same.
- **A 429** means that 100 of the user's are on their way already, or that the API is about to restart. Ask again after `Retry-After`. After any other failure, show the icon and ask again when the card is next shown, not in a loop.
- **For the owner only, with the access token,** like a download. An `<img>` can't send one, so a web client fetches the picture, shows it with `URL.createObjectURL`, and revokes that URL when it is done with it. The response has the download's `Content-Security-Policy: sandbox`, `X-Content-Type-Options: nosniff` and `Cache-Control: no-store`.
- **What a client may keep.** It keeps thumbnails in memory only, and for as long as the user is signed in and the item is in the feed. It never writes one to the device: not to a browser's or a service worker's cache, a database, the extension's storage or the Android app's cache directory. It forgets an item's when the item is deleted, here or on another device, and all of them when the user signs out or deletes the account. So nothing of a deleted image is left behind.

### The limits

| Limit | Refused with | What counts |
|-|-|-|
| A file is at most 100 MB (104,857,600 bytes) | **413**, `file-too-large` | The file's bytes |
| A user's files add up to at most 1 GB (1,073,741,824 bytes) | **409**, `storage-full` | Every file, the uploads that wait to be sent, and the ones still arriving. Notes, links and [thumbnails](#thumbnails) don't count. Nothing is ever deleted to make room |
| The server's disk keeps some space free | **507**, `server-storage-full` | For every user alike. Notes and links still work |
| A user has at most 10,000 items | **409**, `too-many-items` | [Every item](#the-item-limit): links, notes and files together. The uploads that wait to be sent don't count |

The first two are the owner's ([0017](../decisions/0017-tokens-and-limits.md)), and so is the last ([0020](../decisions/0020-item-limit.md)). The first three hold while the bytes arrive, whatever `Content-Length` says, so an upload can be refused part-way through. The last is checked before an upload's body is read, and again when the file is sent. The fixtures have all four: [`file-too-large`](fixtures/problems/file-too-large.json), [`storage-full`](fixtures/problems/storage-full.json), [`server-storage-full`](fixtures/problems/server-storage-full.json) and [`too-many-items`](fixtures/problems/too-many-items.json).

### Deleting a file

Deleting the item deletes the bytes and the [thumbnail](#thumbnails) at once, and gives the user their room back. [Deleting the account](#deleting) deletes every file of it, the uploads that wait to be sent too. Only the backups keep a copy of the files, for up to 90 days. A download already running when the file is deleted goes on to its end. An [export](#exporting-the-files) that hasn't reached the file yet breaks off.

## Client error reports

The web app, the extension and the Android app report their unhandled errors to `POST /api/client-errors` ([0011](../decisions/0011-monitoring.md)). The API logs each one at Error, so the monitoring stack alerts on it as it does on the API's own errors ([Monitoring](../monitoring.md)).

```json
{ "client": "web", "appVersion": "1.4.0", "message": "TypeError", "stack": "    at renderItem (https://passel.link/_app/immutable/chunks/feed.Bq3x.js:1:2045)" }
```

- **Only these four properties.** Any other refuses the report with a 400, so nothing a client adds by mistake reaches the log. `client` is `web`, `extension` or `android`. `appVersion` is 1 to 32 letters, digits and `.` `+` `_` `-`, starting with a letter or digit. `message` is up to 500 characters and not blank. `stack` is up to 2,000 characters, or `null` or left out. The body is at most 16 KB.
- **Clients cut the message and the stack to fit** before they send. A report that breaks a limit is refused, not shortened. The limits keep the API's log line for a report under the 16 KB at which Docker splits a line.
- **Only the error's type and its stack frames.** `message` is the error's type, such as `TypeError`, or a fixed phrase when it has none, and `stack` holds only the frames, with `[url]` for a location outside the app's own code. Neither carries the error's own message text, which may quote what the user sent. The API logs both as they are, and Loki keeps them 14 days ([0010](../decisions/0010-privacy-and-deletion.md)), as the privacy policy promises.
- **No credentials.** An error on the sign-in page has no session, and a report doesn't say who sent it. A client sends no `Authorization` header; one sent anyway is ignored.
- **Rate limited:** 10 reports a minute from one address (an IPv6 address counts as its /64), and 60 a minute from all of them. Past either, the API answers **429** with `Retry-After` in seconds, before it reads the body, and reports refused as invalid count. Clients drop a report that gets a 429 rather than queue it, and don't retry a 400. The address is the one the other [rate limits](#rate-limits) use.
- **It answers 204,** with no body.

## Deleting and exporting the account

Both are for the signed-in user only, as [0010](../decisions/0010-privacy-and-deletion.md) decides: deletion in the Android app and the web app, and export from the web app.

### Deleting

`DELETE /api/me` deletes the account at once, and answers **204** with no body:

```json
{ "userId": "Rb4nT8kWq2Lm9Zx3VcP7sYd" }
```

- **The body names the account,** by the `id` that `GET /api/me` gives. A body that names another account, or no account, deletes nothing and gets a **400** whose `errors` has `userId`. That guards against a request meant for another account, such as one sent with a token kept from before the user switched accounts. Clients also ask the user to confirm before they send it.
- **Everything goes:** the user, every item, every [file](#files), sent or not, and every installation with its refresh token and push token. Only the backups keep a copy, for up to 90 days ([0009](../decisions/0009-backups.md)). A send, an upload or a sign-in that was already under way when the account was deleted can't leave anything behind either: the database refuses what it would write, and the request gets **401**.
- **Every token stops working at once,** on every device, from the next request on: access tokens get **401**, and refreshing gets **401**. Deletion also ends every open [event stream](#live-events) of the account at once, on every instance of the API, as [signing out](#google-sign-in) ends one installation's. There is no `item-deleted` for each item: the stream ends, and reconnecting gets 401.
- **Retrying.** A retry after a lost response gets 401, since the account and its tokens are gone. A client that was deleting treats that 401 as done, clears its tokens and shows the sign-in page.
- **The place frees up.** The [signup cap](#the-signup-cap) counts the accounts that exist, so another account can be created once this answers. Signing in again with the same Google account creates a new, empty account, with a new `id`, if Passel has room for it.
- **Under the development scheme** the next request with the same name creates a new, empty user, as a first request always does.

### Exporting

`GET /api/me/export` answers **200** with every item of the caller, newest first, as one JSON document:

```json
{ "exportedAt": "2026-12-21T09:30:00.000Z", "user": { "id": "Rb4nT8kWq2Lm9Zx3VcP7sYd", "name": "dev" }, "items": [ { "kind": "note", "id": "x7Kp2mQ9vR4tL8wN3bZ6cHf", "createdAt": "2026-12-17T10:15:30.123Z", "text": "Pick up milk" } ] }
```

- **The caller's own items only,** each in the same shape as in the feed, and all of them, with no paging. A kind this version of the API doesn't know is left out, as the feed leaves it out.
- **To save as a file:** the response has `Content-Disposition: attachment` with the file name `passel-export-<date>.json` (the date in UTC), and `Cache-Control: no-store`.
- **Streamed.** The API writes the items as it reads them, in one query, so the export is one consistent snapshot, and a large one starts arriving at once.
- **Files** appear in `items` like any other kind, with their name, size and type. Their contents aren't in this document: they come [as a zip](#exporting-the-files), from an endpoint of their own. New properties may be added to this document, which clients ignore.

### Exporting the files

`GET /api/me/export/files` answers **200** with the contents of every file the caller has sent, as one zip (`application/zip`).

- **The caller's sent files only,** newest first. An upload that wasn't sent isn't in it.
- **Each under its own name,** the item's `name`, in UTF-8. It is changed only where a file of that name might not extract on Windows, macOS, Linux or Android:
  - Each `:`, `*`, `?`, `"`, `<`, `>` and `|` becomes `_`. So do the characters that turn the direction of text around (U+202A to U+202E and U+2066 to U+2069), U+FFFE and U+FFFF, and a last `;` that only digits follow, or nothing.
  - Spaces of any kind around the name, and dots at its end, are left out. When that leaves nothing that can be seen, the name is `file`.
  - A name that Windows keeps for a device, such as `CON` or `nul.txt`, gets a `_` before it.
  - A name over 150 UTF-16 code units, or over 255 bytes, is cut before its extension.
- **Files of the same name get a number,** before the extension: `photo.jpg`, `photo (2).jpg`, `photo (3).jpg`. The one sent first keeps the name, and no number makes a name that another file has of its own. Names are the same here when one of those systems takes them for the same, as `Photo.jpg` and `photo.jpg`, or `é` as one character and as two. The same files get the same names in every export. A file deleted or sent in between can change the numbers.
- **Which item a file is:** the comment of its entry in the zip is the item's `id`, the one the [export of the items](#exporting) has. `unzip -l`, 7-Zip and Python's `zipfile` show it. It stays in the zip, so extracted files don't have it.
- **The two halves are two requests,** so an item sent or deleted in between is in only one of them.
- **No files:** a user who has none gets **204**, with no body. A client says so, rather than save an empty file.
- **To save as a file:** the response has `Content-Disposition: attachment` with the file name `passel-files-<date>.zip` (the date in UTC), and is as [closed to a browser](#downloading) as a download of one file.
- **The length is exact.** The files are in the zip as they are, not compressed, so `Content-Length` gives its size from the start, for showing progress and for checking that there is room. The largest is a little over 1 GB.
- **Whole, or broken off.** When anything goes wrong once the zip has begun, the API breaks the connection off, so reading the body fails before `Content-Length` bytes have arrived. It never ends the zip early: what did arrive lacks the list of entries that a zip ends with.
- **After a break, start again from the beginning,** when the user asks for it: unlike other `GET`s, a client doesn't repeat this one on its own. It throws away what it has, and never offers that as an export. A `Range` is ignored, so an export can't go on where it stopped.
- **What breaks it off:** the server stopping or failing, a client that takes no bytes, or hardly any, for two minutes, and a file that is deleted, by itself or with the account, before the zip has reached it. Started again, the zip holds the files there are by then. A file deleted after the zip has passed it stays in the zip.
- **Before deleting the account,** a client lets a running export end, or tells the user that deleting stops it. There is nothing to start again from.
- **Lost contents:** a file whose contents the server has lost can't be in the zip, and doesn't stop the others. The zip then also has `missing.txt`, a text for people, in UTF-8. It has a line for each such item: its `id`, a space, and its `name` as it was sent. No file of the user's is ever called `missing.txt` in the zip: one with that name gets a number, whether or not any contents are lost.
- **One at a time.** While an export of the same user runs, on any device, another gets **429** ([Rate limits](#rate-limits)). After a connection was lost without a word, the API can take two minutes to notice, and refuses a new export until then.
- **The access token** is checked when the export starts, not while it runs, however long that takes. Refresh it first when it is close to its end.

**Saving 1 GB in a browser.** The request needs the `Authorization` header, so it is a `fetch`, and the page saves what it gets:

1. **Choose the place first, then `fetch`.** A file picker (`showSaveFilePicker`, where the browser has it) opens only shortly after a click, and an export that nobody reads for two minutes is broken off.
2. **Write `response.body` to the file as it arrives.** `response.blob()` gathers the whole zip before the page can save any of it, so keep it for browsers that offer nothing better.
3. **Keep the file only once the body has ended without an error** and `Content-Length` bytes were written. Otherwise delete it.

## Devices and push

A device is an installation: each sign-in is one, with its own refresh token ([0018](../decisions/0018-devices-and-push.md)). New items, and deletions, are pushed to the account's Android devices through FCM, as data-only messages, and the web app and the extension keep their live [event streams](#live-events).

| Endpoint | What it does |
|-|-|
| `GET /api/devices` | The caller's signed-in devices, most recently seen first, with the caller's own marked `current` |
| `PUT /api/devices/current` | Names the caller's own device: `{ "name": "Pixel 8", "kind": "android" }` |
| `PUT /api/devices/current/push` | Sets the caller's own device's FCM token: `{ "token": "..." }` |
| `DELETE /api/devices/current/push` | Clears it |
| `DELETE /api/devices/{id}` | Signs a device out, from any device of the same account |

**Why these paths.** The caller's own device is `current`, never an id, as the signed-in user is `/api/me`: a device only ever describes itself and sets its own token, so it needs no id for that, and can't name another device by mistake. Only signing out names a device, by the `id` the list gives. That `id` is a public id like the others, but of the installation's session, never of the installation itself, which is half its refresh tokens.

### The device list

```json
{ "devices": [ { "id": "Hq3vN8mXr2Tk7Lp4WcZ9sBd", "name": "Pixel 8", "kind": "android", "signedInAt": "2026-12-21T09:00:00.000Z", "lastSeenAt": "2026-12-21T10:15:30.123Z", "current": true, "push": true } ] }
```

- **Every device still signed in,** most recently seen first. A device whose refresh token expired is gone from the list.
- **`name` and `kind` are the device's own,** set by `PUT /api/devices/current`, and `null` until it says. Clients send it after each sign-in, and again when the name changes. `kind` is `android`, `web` or `extension`; `name` is trimmed, and 1 to 64 characters with no control characters. It answers **200** with the device as the list now shows it.
- **`lastSeenAt`** is when the device last signed in or refreshed its tokens, so it lags real use by up to the 15 minutes an access token lasts.
- **`push`** says whether the device has an FCM token. The token itself is never returned.

### Push tokens

- **`PUT /api/devices/current/push`** sets the device's FCM registration token, replacing any it had, and answers **204**. The Android app sends it after signing in and whenever FCM gives it a new one. A token is 1 to 4,096 characters from `A-Z`, `a-z`, `0-9`, `-`, `_`, `:` and `.`; anything else gets **400**.
- **One token, one device.** Setting a token takes it from any other device that had it, of any account. So a phone signed in to a second account stops getting the first account's pushes, even if the first never signed out.
- **`DELETE /api/devices/current/push`** stops pushes to the device, and answers **204** whether or not it had a token. Signing out, by any route, and deleting the account delete the token too.
- **Tokens FCM refuses are deleted:** when FCM says a token is unregistered, or isn't a valid token. An answer that would be the same for every device, such as a key from the wrong project, deletes none. The device then shows `push: false`, and the app sets a new token when FCM gives it one.
- **Never logged,** by the API or anything it calls.

### What a push carries

When an item is sent, every other signed-in device of the account with a token gets one FCM message. The device it was sent from never does. The message is data only, with no `notification` block, and its `data` holds no content of the item:

```json
{ "type": "item-created", "itemId": "x7Kp2mQ9vR4tL8wN3bZ6cHf", "kind": "note", "deviceId": "Hq3vN8mXr2Tk7Lp4WcZ9sBd" }
```

When an item is deleted, every other signed-in device of the account with a token gets one too, so that the app can take the item's notification away. The device that deleted it never does, and neither does any device when there was nothing to delete (**404**):

```json
{ "type": "item-deleted", "itemId": "x7Kp2mQ9vR4tL8wN3bZ6cHf", "deviceId": "Hq3vN8mXr2Tk7Lp4WcZ9sBd" }
```

- **The app doesn't fetch a new item** for its notification. In the background, or when it isn't running, it shows one that names only the kind, such as "New note" ([0018](../decisions/0018-devices-and-push.md#decision) says why). The item arrives in the feed over the app's own signed-in connection when the app is open. Google sees only the ids and the kind.
- **A deletion has no `kind`.** The app has no use for it, so Google sees only the ids.
- **`deviceId`** is the device the message is for. An app that has since signed in again, perhaps to another account, drops a message whose `deviceId` isn't its own.
- **A `type` the app doesn't know** is ignored, so later messages can be added. An app from before `item-deleted` ignores it.
- **The order isn't guaranteed.** An item's `item-deleted` can arrive before its `item-created`, which FCM may deliver later, or the API may still be trying. An app that acts on `item-deleted` has to cope with both orders: it leaves no notification for an item it was told is gone.
- **Priority.** A new item is sent at high priority, which wakes a sleeping phone. A deletion is sent at normal priority, so a sleeping phone may get it only when it wakes ([0018](../decisions/0018-devices-and-push.md#consequences) says why).
- **Best effort.** The API sends pushes in the background, after the send or the deletion is committed, so neither ever waits for FCM. It tries a push up to four times while FCM is busy or unreachable, then gives up; a push still waiting when the API stops is lost. The feed is right either way, but a notification whose deletion was lost stays until the user dismisses it or opens the app.
- **While a phone is off,** FCM keeps its messages for up to four weeks, and at most 100 of them: past that it drops them all.
- **Without an FCM key** the API sends no pushes, and everything else works as before ([Deploying](../deploying.md#push-notifications)). The endpoints above still answer as they do with one.

### Signing a device out

`DELETE /api/devices/{id}`, from any device of the account, answers **204**:

- **The device's tokens stop working** from the next request on: its access tokens get **401**, and refreshing gets **401**, as after it [signs out](#google-sign-in) itself.
- **Its push token goes** with it.
- **Its open event streams end at once,** on every instance of the API, as when the account is deleted. Reconnecting gets **401**.
- **Not found:** a malformed id, another account's device, and one already signed out all get **404**.
- **A device may sign itself out** this way too; `POST /api/auth/sign-out` with its refresh token is the usual way.

### Under the development scheme

`Authorization: Dev <user>` signs in no installation, so it has no device: the list shows the user's development devices, none of them `current`, and `PUT /api/devices/current`, `PUT` and `DELETE /api/devices/current/push` get **403**.

`Authorization: Dev <user> <device>`, for example `Dev dev android`, signs in as that device: an installation of the user, created on its first request, and the same one for the same user and device on every later request. So a debug build can describe itself, register its FCM token, and be pushed to when another client sends, such as the web app signed in as `Dev dev`. It has no refresh token; its expiry and "last seen" are renewed as it is used. Signed out from another device, its streams end, and its next request creates it again, with no name or push token. This is a development-only detail: production devices are still made only by signing in with Google.

## Ordering and paging

- **Newest first.** The feed lists items newest first, on every client. The API orders them by id, in creation order, and that order is the one clients show.
- **One page at a time.** `GET /api/items` answers one page: `{ "items": [...], "nextCursor": "..." }`. Ask for the next, older page with `?cursor=<nextCursor>`. `nextCursor` is `null` on the last page, and on an empty feed.
- **Page size:** `limit` is 1 to 100, and 50 when left out. A page may hold fewer items than `limit` and still not be the last; only `nextCursor: null` means the end.
- **Cursors are opaque.** Pass them back unchanged, and don't keep them across sessions. One the API can't read gets **400**.
- **Keyset paging.** A cursor marks a position, not an offset. An item sent after the first page was fetched never shifts later pages; it arrives through the event stream instead. A cursor stays valid when the item it was taken from is deleted, and the next page starts after where that item was.

## Live events

`GET /api/events` is a [server-sent events](https://html.spec.whatwg.org/multipage/server-sent-events.html) stream (`text/event-stream`) of the caller's changes. It carries changes made from every client, the one holding the stream included.

### Reading the stream

- **With `fetch`, not `EventSource`.** The stream needs the `Authorization` header, which `EventSource` can't send. The web app and the extension read the response body with `fetch` and parse the frames themselves. The Android app uses Dart's `http` client in the same way.
- **In the extension, an open page holds the stream,** not the service worker. Chrome stops a Manifest V3 service worker after about 30 seconds without extension events, and the bytes of an open `fetch` stream don't count as activity. So the side panel or popup opens the stream while it is open, and starts from `resync` each time it opens. With no extension page open, the extension has no live stream; push notifications don't cover it either: they go to the Android app only ([0018](../decisions/0018-devices-and-push.md)).
- **The parser follows the specification's rules:**
  - Lines end in LF, CR or CRLF.
  - `event:`, `data:`, `id:` and `retry:` are fields.
  - A line that starts with `:` is a comment and is ignored.
  - A blank line ends the event.
  - Several `data:` lines join with LF.
  - An unknown event name is ignored.
- **Every event's `data` is one JSON value on one line.**

### Events

| Event | `data` | What the client does |
|-|-|-|
| `resync` | `{}` | Fetches the first page again and replaces its list with it (see [Starting and resyncing](#starting-and-resyncing)) |
| `item-created` | The item, in the same shape as a list entry | Adds the item at the top of its list, or replaces the item with the same id if it already has it |
| `item-deleted` | `{ "id": "..." }` | Removes the item with that id, if it has it |
| `ping` | `{}` | Nothing: it proves the stream is alive |

- **The sender sees its own item twice:** in the send response and as `item-created`, in either order. Clients upsert by id, so it appears once.
- **A deleted item is announced to the client that deleted it too,** and removing an item that is already gone does nothing.
- **Items arrive at the top.** A new item is always the newest, so `item-created` puts it first. When two items are sent at almost the same moment, they may land in the opposite order to the API's; the next fetch of the list puts them right, and clients don't sort to fix it.

### Starting and resyncing

The server's first event on every stream is either `resync` or, later, the events the client missed. The milestone 2 server always starts with `resync`.

A client never fetches the list on its own and then opens the stream, which would miss what happens in between. It opens the stream, and fetches the first page when `resync` arrives:

1. **On `resync`,** start fetching the first page.
2. **Hold back the events that arrive while that fetch is in flight.**
3. **When it returns,** replace the list with the page, then apply the held-back events in order. An item deleted during the fetch stays deleted whether or not the page still had it; one created during the fetch appears once whether or not the page already had it.
4. **If the fetch fails,** retry it with backoff, still holding back events.
5. **If another `resync` arrives during the fetch,** discard the events held back so far, abandon that fetch's result, and start again from step 1.
6. **If the stream drops during the fetch,** let the fetch finish and apply it as above. The new stream's own `resync` fetches the page again.

Older pages that the user scrolled to are dropped on a `resync` and fetched again as they scroll.

### Responses that arrive late

Other responses can also arrive after events that change the same items. The rules for them are the same as for a resync fetch: events win over older responses.

- **Deleted ids:** a client remembers the ids that `item-deleted` removed while a send or an older-page fetch was in flight. When the response arrives, it leaves out any item with one of those ids. A send's response for an item already deleted adds nothing.
- **Older pages:** a `resync` abandons any older-page fetch in flight, and its result is discarded.
- **Sends across a resync:** when a `resync` arrives while a send is in flight, that send's response no longer adds its item to the list. It still tells the user whether the send succeeded. The item is in the resync's page if it was stored before the page was read, and arrives as `item-created` if it was stored after, so nothing is lost. An item deleted while the stream was down then stays deleted.
- **Duplicates:** a send's response or an older page that holds an item the list already has replaces it in place, rather than adding a second copy.

### Event ids and reconnecting

- **`Last-Event-ID`:** an event may carry an `id:`, which is opaque to clients. A client remembers the last id it received, and sends it as the `Last-Event-ID` header when it reconnects.
- **Today the server sends no ids,** keeps no log of events, ignores `Last-Event-ID`, and starts every stream with `resync`. Clients still implement `Last-Event-ID`, so that replay ([Later](#later)) can arrive without a client change: a server that can replay what was missed after the id will do so without a `resync`, and start with `resync` when it can't.
- **Reconnect delay:** the server's first frame carries a `retry:` field, in milliseconds (3,000 in milestone 2). After a stream ends, a client waits that long, or 3,000 ms when no `retry:` arrived, plus up to 50% of it again at random. After consecutive failed attempts it doubles the wait each time, up to 60 seconds, and goes back to the `retry:` value once a stream opens.
- **The server may close a stream at any time,** for example when it restarts. That is normal, and the client reconnects.
- **401** means the credentials are wrong. With a Bearer token, the client refreshes once and reconnects; if the refresh gets 401 too, or under the development scheme, it doesn't retry, and shows the user that they are signed out.
- **The access token's expiry** closes the stream ([Google sign-in](#google-sign-in)); that is a normal close.

### Heartbeat

- **The server sends `ping`** after 20 seconds with no other event.
- **A client that has received no bytes for 45 seconds** treats the stream as dead, aborts the request, and reconnects.
- **It is an event, not a comment line,** so that every client's parser sees it.

### An example stream

```
retry: 3000
event: resync
data: {}

event: item-created
data: {"kind":"note","id":"x7Kp2mQ9vR4tL8wN3bZ6cHf","createdAt":"2026-12-17T10:15:30.123Z","text":"Pick up milk"}

event: item-deleted
data: {"id":"x7Kp2mQ9vR4tL8wN3bZ6cHf"}

event: ping
data: {}

```

The response has `Content-Type: text/event-stream` and `Cache-Control: no-store`, and isn't compressed or buffered, so every event is sent as soon as it happens.

## Later

Each of these gets its full contract when it is built. Until then, the thin slice above doesn't depend on them.

| Part | One line |
|-|-|
| Resumable uploads | An upload that goes on where it broke off, instead of starting again |
| Link previews | The API fetches a link's page in the background and announces the preview with a new `item-updated` event. Clients that ignore it lose nothing |
| Limits | Caps on open event streams. The [rate limits](#rate-limits), the [files' limits](#the-limits) and the [item limit](#the-item-limit) are built |
| Event replay | Event ids and a server-side log, so a reconnect gets what it missed instead of a `resync` |
| Idempotent sends | A client-generated key on a send, so a retry after a lost response doesn't send the item twice |
