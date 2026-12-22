# Contract fixtures

JSON examples of the payloads in [`openapi.yaml`](../openapi.yaml) and the [README](../README.md), for every test suite to share. The API's integration tests check its real responses against these files, so a client that parses them parses what the API sends.

| File | What it is |
|-|-|
| `me.json` | `GET /api/me` |
| `items/note.json`, `items/note-multiline.json` | A note, as a list entry, a send response, `GET /api/items/{id}` and the `item-created` event's data |
| `items/link.json`, `items/link-without-title.json` | A link with a title, and one whose `title` is `null` |
| `items/file.json` | A file, in the same places. Its `size` is only an example |
| `uploads/upload.json` | The answer to `POST /api/uploads` |
| `item-page.json` | `GET /api/items`: one page, here the last (`nextCursor` is `null`) |
| `send/*.json` | `POST /api/items` bodies that are accepted. `send/X.json` answers with `items/X.json`; `note-kind-last.json` answers with `items/note.json` |
| `send/file.json` | The one of those that needs an upload first: its `uploadId` is only an example, and the tests put a real one in its place |
| `send/rejected.json` | Bodies that are refused: the status, and for a 400 the keys of `errors`. A case has `body` (JSON) or `rawBody` (sent as is). `contentType` is `application/json` unless the case sets it, and `null` means no `Content-Type` header |
| `events/resync.json`, `events/ping.json`, `events/item-deleted.json` | The `data` of those events. `item-created`'s data is an item, as in `items/` |
| `events/stream.txt` | The example stream from the README, byte for byte |
| `client-errors/web.json`, `client-errors/extension.json`, `client-errors/android.json` | `POST /api/client-errors` bodies that are accepted, one per client. The extension's has no stack (`null`) |
| `client-errors/rejected.json` | Reports that are refused, in the same shape as `send/rejected.json` |
| `auth/google.json` | A `POST /api/auth/google` body. Its token is only an example, which the API refuses |
| `auth/refresh.json` | A `POST /api/auth/refresh` and `POST /api/auth/sign-out` body |
| `auth/tokens.json` | The answer to a sign-in or a refresh. The two tokens are opaque, and the tests compare them by type only |
| `problems/validation.json`, `problems/not-found.json`, `problems/unauthorized.json` | A 400 with `errors`, a 404, and the 401 of a refused sign-in or refresh |
| `account/delete.json` | A `DELETE /api/me` body. Its `userId` is only an example: the tests put the caller's own id in its place |
| `account/export.json` | `GET /api/me/export`: the user and their items, newest first. `exportedAt` is compared by type only |
| `problems/too-many-requests.json` | A 429 past a [rate limit](../README.md#rate-limits), here a send's. It comes with `Retry-After`; the other limits' `detail` differs |
| `devices/describe.json` | A `PUT /api/devices/current` body |
| `devices/device.json` | Its answer: the caller's device, before it has a push token. `id`, `signedInAt` and `lastSeenAt` are compared by pattern |
| `devices/list.json` | `GET /api/devices` from the Android device, with a browser of the same account signed in after it |
| `devices/push-token.json` | A `PUT /api/devices/current/push` body. The token is only an example, which FCM would refuse |
| `push/item-created.json` | Not an HTTP payload: the `data` of the FCM message the Android app gets for a new item ([Devices and push](../README.md#what-a-push-carries)). `itemId` and `deviceId` are compared by pattern |
| `push/item-deleted.json` | The same for a deleted item. It has no `kind` |
| `problems/full.json` | The 403 of a sign-in that would create an account past the signup cap: the "Passel is full" page |
| `problems/file-too-large.json`, `problems/storage-full.json`, `problems/server-storage-full.json` | The refusals of an upload that a client tells apart by `type`: over 100 MB (413), past the user's 1 GB (409), and the server's disk short of space (507) |
| `problems/too-many-items.json` | The 409 of a send, or of an upload, at the [item limit](../README.md#the-item-limit) |
| `compose/link-or-note.json` | Not a payload: the clients' rule for whether typed text is sent as a link or a note. Each case has a `name` and the `text` typed; a link has the `url` it is sent with, the text trimmed, and a note is sent with the text exactly as typed. The web app's and the Android app's tests both read it, and the API's tests check its links ([below](#the-link-or-note-cases)) |

## How the API's tests compare

A response matches a fixture when both have the same properties, recursively, with the same JSON types and the same values, except for values the server makes:

- `id`, `createdAt`, `signedInAt`, `lastSeenAt` and `traceId` must match the contract's patterns, not the fixture's values.
- `nextCursor`, when the fixture's isn't `null`, must match the cursor pattern.
- A problem's `errors` must have the same keys; the messages are for people and may differ.

The ids in these files are examples in the right format. They don't decode with the server's alphabet.

## The link-or-note cases

The web app (`packages/core/src/compose.ts`) and the Android app (`apps/mobile/lib/api/outgoing.dart`) each have their own copy of the rule, so `compose/link-or-note.json` holds the cases both must agree on, and `packages/core/test/compose.test.ts` and `apps/mobile/test/outgoing_test.dart` run every one. The API's `LinkOrNoteTests` run every link's `url` through its send validation, so none of the shared links is one the API refuses. Add a case here, not in one suite, so the two rules can't drift apart. The cases that stay in each suite are the ones JSON can't hold or that test only one client: the URL of exactly 2,048 characters and the one longer, the long run of inner spaces, which is a timing test, and how each client writes the send body.
