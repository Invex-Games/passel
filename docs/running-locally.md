# Running Passel locally

Everything runs on one machine: PostgreSQL and the API under Aspire, the web app in a browser, the extension loaded unpacked into Chrome, and the Android app on an emulator. All three clients sign in as the same development user, `dev`, so they share one feed. [Signing in with Google](#signing-in-with-google) covers trying the real sign-in locally.

## What you need

- **Docker,** running. Aspire starts PostgreSQL 18 in a container.
- **The bootstrap,** run once. It installs the pinned .NET SDK if none is installed, the Aspire CLI and Atom, and the pinned Node, npm and Flutter where the ones on the `PATH` aren't exactly those versions. It also installs the npm and pub packages.

  | Host | Command |
  |-|-|
  | Linux, macOS, dev container | `bash eng/bootstrap.sh` |
  | Windows | `powershell -NoProfile -ExecutionPolicy Bypass -File eng/bootstrap.ps1` |

  Run `dotnet atom SetupDevEnvironment` again after `package-lock.json` changes.
- **For the Android app:** a JDK (17 or later), the Android SDK and an emulator. The bootstrap doesn't install them.

## Start everything

From the repository's root:

```
dotnet aspire run
```

(or `aspire run` once the bootstrap's tools are on your `PATH`, or `dotnet run --project src/Passel.AppHost`). It prints the address of the Aspire dashboard, which shows every resource, its logs and its traces. Ctrl+C stops everything.

| Resource | Address | What it is |
|-|-|-|
| `postgres` | assigned by Aspire | PostgreSQL 18. Its data volume keeps the feed across runs; each checkout gets its own |
| `api` | `http://localhost:5080` | The API, in Development, so it accepts `Authorization: Dev <user>`, and `Dev <user> <device>` to sign in as a device. Its `https` endpoint gets a port from Aspire |
| `web` | `http://localhost:5173` | The web app's Vite dev server. It proxies `/api` to the API, so the browser sees one origin, as in production |
| `extension` | port 3000 | The extension's `wxt dev`. It writes `apps/extension/.output/chrome-mv3-dev` and reloads it as the code changes |

The web app and the extension run on the Node and npm that the bootstrap pinned, even when another Node comes first on your `PATH`.

The ports are fixed, so every client finds the API without configuration. The API's port is fixed because the Android emulator can't read Aspire's environment. The cost is that only one run of Passel fits on a machine at a time: stop one checkout's `aspire run` before you start another, and don't start the stub API (below) alongside it.

## The web app

Open `http://localhost:5173`. The header says **Live** once the event stream is connected.

## The extension

1. Open `chrome://extensions` and turn on **Developer mode**.
2. Choose **Load unpacked** and pick `apps/extension/.output/chrome-mv3-dev`.
3. Open the extension's popup from the toolbar.

The development build calls the API at `http://localhost:5080` directly, with a host permission for that origin. Its id is fixed by the key in its manifest: `eianfkdfjnjfaampejhlkkhmepenfban`.

Branded Chrome ignores the `--load-extension` command-line switch, so to load it from a script, use a Chromium build such as Playwright's.

## The Android app

Start an emulator, then:

```
cd apps/mobile
flutter run
```

The debug build calls the API at `http://10.0.2.2:5080`: `10.0.2.2` is the emulator's address for the host machine. `--dart-define=PASSEL_DYNAMIC_COLOR=false` shows the brand palette instead of the wallpaper's colours. [The app's README](https://github.com/Invex-Games/passel/blob/main/apps/mobile/README.md) has the other build values.

**Push in a local run.** The development sign-in has no device unless it names one: `Authorization: Dev <user> <device>`, for example `Dev dev android`, signs in as that device, created on its first request ([the API contract](api/README.md#under-the-development-scheme)). A debug build that sends it can register its FCM token, and is pushed to when the web app or the extension, signed in as plain `Dev dev`, sends. The API sends pushes only when it has an FCM service account key (`Push:Fcm:ServiceAccountKey`); without one, the token is kept and nothing is pushed.

## Signing in with Google

Production builds of the web app and the extension always sign in with Google and Passel's own tokens ([the API contract](api/README.md#google-sign-in)). Development builds use the development sign-in unless told otherwise:

| Client | Variable | Locally |
|-|-|-|
| The web app | `VITE_PASSEL_AUTH=google` | Google's button shows, but Google refuses to sign in: the web OAuth client lists `https://passel.link` as its only origin ([0014](decisions/0014-owner-only-steps.md)), and adding `http://localhost:5173` is the owner's step |
| The extension | `WXT_PASSEL_AUTH=google` | Works against the API under Aspire: the extension's id is fixed, so its `chromiumapp.org` redirect is the one the extension's OAuth client lists, and the API in Development takes Google sign-in as well as the development one. The consent screen is in Testing, so only its test users can sign in |

How the clients keep the tokens:

- **The web app** keeps them in `localStorage`, which its tabs share, and its tabs refresh in turn under one Web Lock.
- **The extension** keeps them in `chrome.storage.local`, which the popup and the service worker share, and they too refresh under one Web Lock. Google's sign-in window runs from the service worker, because the popup closes as soon as the window opens: open the popup again after signing in. If Passel was full, the popup shows that page when it opens.
- **"Passel is full"** shows when the sign-in would create an account past the [signup cap](deploying.md#the-signup-cap).

The stub API (below) takes the development sign-in only.

## Exporting and deleting the account

The web app's **Account** button, in the feed's app bar, opens the account screen, as [0010](decisions/0010-privacy-and-deletion.md) asks:

- **Download items** saves `GET /api/me/export` as a file, `passel-export-<date>.json`, with the name the API gives it.
- **Download files** saves every file as one zip, from `GET /api/me/export/files`. Chrome and Edge ask where to save it first, and write it there as it arrives. A browser without that file picker, such as Firefox or Safari, gathers the whole zip before it downloads it. The zip is kept only when it is whole: cancelling it, a lost connection, or a file deleted before the zip has reached it leaves nothing, and **Start again** starts from the beginning. It goes on while you are back at the feed. Signing out or deleting the account stops it, and closing the page does too, so the browser asks first.
- **Delete account** asks first, in a dialog that says what goes and that it can't be undone. Once confirmed, it sends `DELETE /api/me` with the signed-in account's id, signs this browser out and shows "Your account is deleted"; **Done** leads to the sign-in page. The API ends the account's other sign-ins and event streams, so the extension, or another tab, shows its sign-in page at its next request.
- **Under the development scheme** the page asks `GET /api/me` for the id, since it knows only the user's name, and after **Done** the next request makes a new, empty user of the same name. The stub API and the API in Development both work this way.

When the API breaks an export of the files off, as when it stops or a file is deleted, the web app's dev server doesn't pass that on: the page notices only after two minutes without a byte. Behind Caddy, as in production, it notices at once.

The extension's account screen has the devices and Sign out only: exporting and deleting are the web app's. [The API contract](api/README.md#deleting-and-exporting-the-account) has the details, such as the 400 for a deletion that names another account.

## Files

The web app and the extension send files of up to 100 MB each, and save the ones in the feed:

- **In the web app,** press **Send a file**, drop files anywhere on the page, or paste them. They upload one at a time, each with its progress and **Cancel**. An upload that fails offers to start again from the beginning. When only the send failed, **Try again** repeats the send alone, and never sends the file twice. Leaving the page stops an upload, so the browser asks first.
- **In the extension,** **Send a file** opens Passel in a tab (`files.html`), which does the same as the web app. Chrome closes a popup as soon as something else takes the focus, and that stops its upload. The popup saves files of up to 5 MB itself, and opens the tab to save a larger one.
- **Save** fetches the file with the sign-in, then hands it to the browser as a download. The page never opens a file's content.

To see the refusals, run the [stub API](#without-aspire) with lower limits: `PASSEL_STUB_FILE_MB=1` for a file that is too large, `PASSEL_STUB_STORAGE_MB=1` for a full quota, and `PASSEL_STUB_DISK_FULL=1` for a server that is short of space. With the real API, the web app's dev server hides them: the API refuses an upload before it has read it all, and Vite's proxy then drops the connection, so the page only says that the upload stopped. The extension calls the API directly and shows them, and so does the web app behind Caddy, as in production.

The API keeps the files sent to it in `src/Passel.Api/.files/`, which git ignores. With curl, as the user `dev`:

```bash
curl -H 'Authorization: Dev dev' --data-binary @photo.jpg http://localhost:5080/api/uploads
curl -H 'Authorization: Dev dev' --json '{"kind":"file","uploadId":"<the id it answered>","name":"photo.jpg"}' http://localhost:5080/api/items
curl -H 'Authorization: Dev dev' -OJ http://localhost:5080/api/items/<the item's id>/file
```

### Pictures of images

In the web app and the extension, the card of an image shows a small picture of it, from `GET /api/items/{id}/thumbnail` ([the API contract](api/README.md#thumbnails)). `Thumbnails` in `packages/core` holds the rules, and `ItemPicture.svelte` in `packages/ui` is the picture.

- **The place for it** is 4:3, across the card and above the file's name, and the picture fills it, cropped from the centre. It is never taller than half of the window: past that it keeps the card's whole width. The popup, which Chrome sizes to its content, has a fixed limit of 280 pixels instead, half of its least height. Until the picture arrives, and for good when there is none, the image icon stands there on a tonal surface, so the card's size never changes. The picture fades in, or appears at once with reduced motion.
- **Which files:** any whose `mediaType` starts with `image/`. Only the API knows which formats have a picture.
- **Only what is on the screen:** a client asks for four at a time, once their place is on the screen, and gives a request up when it leaves, or when the tab is hidden.
- **No picture:** after a 404, as for a HEIC photo, a client doesn't ask for that item again until the page is reloaded or the sign-in ends. After a 429 it asks for no picture at all until `Retry-After` has passed. After any other failure it asks again when the card is next shown, never on its own.
- **In memory only,** as object URLs: 16 MB of pictures, those shown longest ago going first, but never one that is on the screen. One is forgotten as soon as its item leaves the feed, and all of them on signing out, deleting the account and signing in as another user.

The stub API answers with the image itself rather than a smaller copy, and has no picture of a HEIC photo or of a file that isn't an image.

### Deleting an item

In the web app and the extension, every card in the feed has a **Delete** button (the bin), which asks first and then sends `DELETE /api/items/{id}`.

- **The item leaves the feed** once the API confirms or the event stream announces it, whichever is first. Until then its card says that it is being deleted.
- **A deletion that fails** leaves the item where it was, with the reason and **Try again** on its card.
- **A file deleted while a client saves it,** from that client or another one, isn't saved, and the client says so.
- **Deleting a file makes room at once:** after a full quota refused an upload, delete a file and press **Try again**. `PASSEL_STUB_STORAGE_MB` shows it on the stub API, and `Files__MaxUserBytes` lowers the real API's limit.

An upload that isn't sent is deleted after an hour. If the database's volume is deleted, the API deletes the files left over from it when it next runs, once they are an hour old.

## Devices

The web app's account screen, and the extension's (its **Account** button, in the popup's app bar), list the account's devices, as [0018](decisions/0018-devices-and-push.md) asks: each sign-in of each client, most recently seen first, with its name, which app it is, when it was last seen, and this device marked.

- **Sign out** on another device asks first, then sends `DELETE /api/devices/{id}`: its tokens stop working and its live feed ends at once. On this device it is the usual sign-out.
- **Each device names itself** after each Google sign-in, with `PUT /api/devices/current`: the browser and the system, such as `Chrome on Windows`, and `web` or `extension`. A device signed in before clients did so names itself when it next shows the list. The web clients set no push token: push goes to the Android app only.
- **The list doesn't update live,** since the event stream carries no device events: it loads when shown, after each sign-out, and on **Refresh**. "Last seen" is the last sign-in or refresh, so up to 15 minutes behind.
- **Under the development scheme** the web clients send plain `Dev dev`, which has no device of its own, so nothing is marked and nothing names itself. `Dev <user> <device>` signs in as a device, on the stub API as on the API, and that device shows in the list. The stub API starts the user `dev` with three sample devices to sign out.

## Without Aspire

The web clients can run against a stub API in memory, which follows the same contract:

```
npm run stub --workspace @passel/core
npm run dev --workspace @passel/web
npm run dev --workspace @passel/extension
```

The stub listens on `http://127.0.0.1:5080`, the API's address, so the clients need no configuration. It starts the user `dev` with a few sample items and three sample devices. It has the API's [rate limits](api/README.md#rate-limits); to see how a client shows one, lower the send limit, for example to 3 with `PASSEL_STUB_SENDS_PER_MINUTE=3`, and send four notes. [AGENTS.md](https://github.com/Invex-Games/passel/blob/main/AGENTS.md) lists the variables that point them elsewhere.

## Build and test

Every build and test step is an Atom target, run the same way locally and in CI:

| Target | What it does |
|-|-|
| `dotnet atom BuildApi` | Builds the API, the AppHost and the tests |
| `dotnet atom TestApi` | Runs the build's unit tests, and the API's integration tests against PostgreSQL 18 in Docker |
| `dotnet atom BuildWeb` | Type-checks and builds the web app and the extension |
| `dotnet atom TestWeb` | Runs the npm workspace's tests |
| `dotnet atom TestMobile` | Checks the Flutter app's formatting, analyzes it and runs its tests |
| `dotnet atom BuildMobile` | Builds the Flutter app's debug APK |
