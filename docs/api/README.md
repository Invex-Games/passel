# The Passel API contract

[`openapi.yaml`](openapi.yaml) is the HTTP contract that the API, the web app, the extension and the Android app are built against. This page covers what OpenAPI expresses badly: authentication, the conventions every endpoint shares, ordering and paging, and the live event stream. Where the two disagree, fix whichever is wrong in the same pull request.

**Scope: milestone 2's thin slice.** Sign in as a development user, read the current user, send a note or a link, read the feed, delete an item, and see changes live. Milestone 3's monitoring adds the anonymous [error reports](#client-error-reports). Everything else is listed under [Later](#later) with a line each, and gets its full contract when it is built.

## Endpoints

| Endpoint | What it does |
|-|-|
| `GET /api/health` | Whether the API can reach its database, and its version. Needs no credentials |
| `GET /api/me` | The signed-in user |
| `GET /api/items` | The feed: one page of items, newest first |
| `POST /api/items` | Sends a note or a link |
| `GET /api/items/{id}` | One item |
| `DELETE /api/items/{id}` | Deletes an item |
| `GET /api/events` | The live event stream |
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

### Milestone 2: the development scheme

Every endpoint but `GET /api/health` needs an `Authorization` header:

```
Authorization: Dev dev
```

- **The user name** after `Dev ` is 1 to 64 characters from `A-Z`, `a-z`, `0-9`, `.`, `_` and `-`. Names are case-sensitive.
- **Users are created on first use:** the first request with a new name creates that user, and every later request with the same name is the same user. Each name is its own user with its own items.
- **Development only:** the API accepts the scheme only when its environment is Development. In any other environment, the request gets 401.
- **Every client takes the name from its development configuration, and defaults to `dev`.** With nothing configured, all three clients are the same user, so a note sent from one appears on the others.
- **401:** a missing header, another scheme, or a name that breaks the rules gets **401**. Its body may be empty, so clients must not require a problem body on a 401.

The event stream needs the header too. A browser's `EventSource` can't send one, so the web app and the extension read the stream with `fetch` ([Live events](#live-events)).

### Later: Google sign-in

Google sign-in ([0005](../decisions/0005-sign-in-providers.md)) replaces the development scheme in production. As the proof of concept learned ([notes](../poc-notes.md)), the client exchanges a Google ID token once for Passel's own tokens. Its contract is written when it is built; at the level of endpoints, the change is:

- **New:** `POST /api/auth/google` takes a Google ID token and the nonce the client gave Google, and answers with an access token, a rotating refresh token for that installation, and the user. Users are keyed by issuer and subject. This is where the [signup cap](../decisions/0006-signup-cap.md) refuses a new account, with a problem the clients show as the "Passel is full" page.
- **New:** `POST /api/auth/refresh` swaps a refresh token for a new pair. `POST /api/auth/sign-out` revokes the installation's refresh token.
- **Changed:** every other request sends `Authorization: Bearer <access token>` instead of `Dev <user>`. Nothing else about them changes: `GET /api/me` and the item and event endpoints keep their shapes.
- **Changed:** an event stream also ends when the access token that opened it expires, and the client reconnects with a fresh one.
- **Kept:** the development scheme stays, in Development only, so local runs and tests need no Google.

## Conventions

### JSON

- **Bodies are JSON** in UTF-8 (`application/json`), with camelCase property names.
- **Responses always include nullable properties,** as `null` when they have no value. In requests, an optional property may be left out or sent as `null`, to the same effect.
- **Unknown properties are ignored,** by the API in requests and by the clients in responses. New properties can arrive without a new API version.
- **Requests are at most 1 MB.** That holds the longest note even when every character is written as a `\uXXXX` escape. A larger body gets **413**, and a body that isn't `application/json` gets **415**.

### Items

An item is a note or a link. The `kind` property says which, and the other properties depend on it:

| `kind` | Properties |
|-|-|
| `note` | `id`, `createdAt`, `text` |
| `link` | `id`, `createdAt`, `url`, `title` (nullable) |

```json
{ "kind": "note", "id": "x7Kp2mQ9vR4tL8wN3bZ6cHf", "createdAt": "2026-12-17T10:15:30.123Z", "text": "Pick up milk" }
{ "kind": "link", "id": "Gm3xV9pQ2wK7rT4nB8cZ5hL", "createdAt": "2026-12-17T10:14:02.481Z", "url": "https://example.com/article?id=42", "title": null }
```

- **`kind` may come anywhere among the properties** of a request, not only first. (In System.Text.Json this means `AllowOutOfOrderMetadataProperties`.)
- **Clients skip an item whose `kind` they don't know,** in the list and in events. Files arrive later as another kind, and older app versions must keep working when they do.
- **Text is stored exactly as sent.** Nothing is trimmed or normalised. Lengths are counted in UTF-16 code units, which is what .NET, Dart and JavaScript all count as a string's length.
- **Clients choose the kind from what was typed.** When the text, trimmed, is a single absolute URL that starts with `http://` or `https://`, has a host whose ASCII characters are only letters, digits, `-`, `.` and `_` (or a bracketed IPv6 address) and which has no empty label (one trailing dot is fine), is at most 2,048 code units and has no whitespace or control characters inside, the client sends it, trimmed, as a link: with no title when it was typed, and with the page's title when it is a page shared from the Android share sheet or a tab sent from the extension. Anything else is sent as a note, exactly as typed. The test is stricter than the API's, so text it calls a link is never refused ([`compose.ts`](../../packages/core/src/compose.ts) in the web clients).
- **"Whitespace only" is the API's test,** .NET's `string.IsNullOrWhiteSpace`. Dart's and JavaScript's `trim` treat a few characters differently (U+FEFF, for example). Clients may check first, to disable the Send button, but the API's answer decides.

| Field | Rule |
|-|-|
| `text` | 1 to 65,536 code units, and not whitespace only |
| `url` | An absolute `http` or `https` URL, at most 2,048 code units |
| `title` | `null`, or 1 to 256 code units and not whitespace only. Optional when sending |

### Ids

- **Ids are opaque strings** of 1 to 32 characters from `0-9`, `A-Z` and `a-z`. Clients compare them for equality only, and never parse them or sort by them.
- **On the server,** an id is a version 7 `Guid` encoded with Sqids, using an alphabet from the server's secrets ([poc-notes](../poc-notes.md)). Version 7 `Guid`s sort in creation order, but their Sqids encodings don't sort as strings.
- **Item ids and user ids** are separate spaces.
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

- **Clients branch on the HTTP status,** not on `type`. They show `detail`, or `title` when there is no `detail`. Passel-specific `type` URIs arrive with the first error a client must tell apart from others of the same status (the signup cap is likely the first).
- **A validation problem** (400) has `errors`, keyed by the field's JSON name, or by the query parameter's name for `cursor` and `limit`. The messages are for people. A body that can't be read at all (malformed JSON, a missing or unknown `kind`) gets a 400 that may have no `errors`.

| Status | When |
|-|-|
| 200, 201, 204 | Success. A send answers **201** with the whole item and a `Location` of `/api/items/{id}`; a delete answers **204** with no body |
| 400 | A request that breaks a rule, or an invalid `cursor` or `limit` |
| 401 | No credentials, or credentials the API doesn't accept. The body may be empty |
| 404 | A malformed id, a missing item, or another user's item |
| 413 | A request body over 1 MB, or over 16 KB for an error report |
| 415 | A request body that isn't `application/json` |
| 429 | Too many error reports: wait the seconds in `Retry-After` |
| 5xx | A server fault. Clients retry `GET` and `DELETE` with backoff, but not a send (see below) |

**Retrying a send.** `POST /api/items` isn't idempotent yet ([Later](#later)): a send that fails with a 5xx, or with no response at all, may still have been stored. Clients don't retry it on their own. They show the send as failed and let the user send it again. If it was stored after all, it arrives as `item-created`, or with the next `resync`, and the user can delete the copy. A `DELETE` is safe to retry, because a 404 counts as success.

## Client error reports

The web app, the extension and the Android app report their unhandled errors to `POST /api/client-errors` ([0011](../decisions/0011-monitoring.md)). The API logs each one at Error, so the monitoring stack alerts on it as it does on the API's own errors ([Monitoring](../monitoring.md)).

```json
{ "client": "web", "appVersion": "1.4.0", "message": "TypeError", "stack": "    at renderItem (https://passel.link/_app/immutable/chunks/feed.Bq3x.js:1:2045)" }
```

- **Only these four properties.** Any other refuses the report with a 400, so nothing a client adds by mistake reaches the log. `client` is `web`, `extension` or `android`. `appVersion` is 1 to 32 letters, digits and `.` `+` `_` `-`, starting with a letter or digit. `message` is up to 500 characters and not blank. `stack` is up to 2,000 characters, or `null` or left out. The body is at most 16 KB.
- **Clients cut the message and the stack to fit** before they send. A report that breaks a limit is refused, not shortened. The limits keep the API's log line for a report under the 16 KB at which Docker splits a line.
- **Only the error's type and its stack frames.** `message` is the error's type, such as `TypeError`, or a fixed phrase when it has none, and `stack` holds only the frames, with `[url]` for a location outside the app's own code. Neither carries the error's own message text, which may quote what the user sent. The API logs both as they are, and Loki keeps them 14 days ([0010](../decisions/0010-privacy-and-deletion.md)), as the privacy policy promises.
- **No credentials.** An error on the sign-in page has no session, and a report doesn't say who sent it. A client sends no `Authorization` header; one sent anyway is ignored.
- **Rate limited:** 10 reports a minute from one address (an IPv6 address counts as its /64), and 60 a minute from all of them. Past either, the API answers **429** with `Retry-After` in seconds, before it reads the body, and refused reports count. Clients drop a report that gets a 429 rather than queue it, and don't retry a 400. The address is a key in memory only: neither it nor any header is logged. Behind Caddy it is the last `X-Forwarded-For` hop, which Caddy sets.
- **It answers 204,** with no body.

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
- **In the extension, an open page holds the stream,** not the service worker. Chrome stops a Manifest V3 service worker after about 30 seconds without extension events, and the bytes of an open `fetch` stream don't count as activity. So the side panel or popup opens the stream while it is open, and starts from `resync` each time it opens. With no extension page open, the extension has no live stream; push notifications cover that case later ([Later](#later)).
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

- **`Last-Event-ID`:** an event may carry an `id:`, which is opaque to clients. A client remembers the last id it received, and sends it as the `Last-Event-ID` header when it reconnects. When the server can replay what was missed after that id, it does, without a `resync`; when it can't, it starts with `resync`.
- **The milestone 2 server sends no ids,** keeps no log of events, and starts every stream with `resync`. Clients still implement `Last-Event-ID`, so that replay can arrive later without a client change.
- **Reconnect delay:** the server's first frame carries a `retry:` field, in milliseconds (3,000 in milestone 2). After a stream ends, a client waits that long, or 3,000 ms when no `retry:` arrived, plus up to 50% of it again at random. After consecutive failed attempts it doubles the wait each time, up to 60 seconds, and goes back to the `retry:` value once a stream opens.
- **The server may close a stream at any time,** for example when it restarts. That is normal, and the client reconnects.
- **401** means the credentials are wrong. The client doesn't retry, and shows the user that they are signed out.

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
| Google sign-in | Token exchange, refresh and sign-out, as [above](#later-google-sign-in) |
| Signup cap | `POST /api/auth/google` refuses a new account past the cap with a problem the clients show as "Passel is full" ([0006](../decisions/0006-signup-cap.md)). Existing accounts always sign in |
| Files | A third item kind, `file`: an upload endpoint, then a send that names the upload, a download and a thumbnail. Files are served under `Content-Security-Policy: sandbox` ([poc-notes](../poc-notes.md)) |
| Link previews | The API fetches a link's page in the background and announces the preview with a new `item-updated` event. Clients that ignore it lose nothing |
| Devices | `/api/devices`: one per installation, registered idempotently with a client-generated installation id. A send may name the device it came from |
| Push tokens | An FCM token per Android device, set and removed under `/api/devices/{id}/push`, never returned or logged. A push goes to the sender's other devices only ([0012](../decisions/0012-fcm-authentication.md)) |
| Account export | From the web app: the user's items as JSON, and their files as a zip ([0010](../decisions/0010-privacy-and-deletion.md)) |
| Account deletion | `DELETE /api/me`, immediate, covering the account, items, files, devices and push tokens. Backups keep data for up to 90 days ([0010](../decisions/0010-privacy-and-deletion.md)) |
| Limits | Per-user rate limits beyond the error reports' (**429** with `Retry-After`), item and storage quotas, and caps on open event streams |
| Event replay | Event ids and a server-side log, so a reconnect gets what it missed instead of a `resync` |
| Idempotent sends | A client-generated key on a send, so a retry after a lost response doesn't send the item twice |
