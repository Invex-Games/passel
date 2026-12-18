# Running Passel locally

Everything runs on one machine: PostgreSQL and the API under Aspire, the web app in a browser, the extension loaded unpacked into Chrome, and the Android app on an emulator. All three clients sign in as the same development user, `dev`, so they share one feed.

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
| `api` | `http://localhost:5080` | The API, in Development, so it accepts `Authorization: Dev <user>`. Its `https` endpoint gets a port from Aspire |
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

## Without Aspire

The web clients can run against a stub API in memory, which follows the same contract:

```
npm run stub --workspace @passel/core
npm run dev --workspace @passel/web
npm run dev --workspace @passel/extension
```

The stub listens on `http://127.0.0.1:5080`, the API's address, so the clients need no configuration. [AGENTS.md](https://github.com/Invex-Games/passel/blob/main/AGENTS.md) lists the variables that point them elsewhere.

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
