# Passel: notes for agents

Passel sends links, notes and files between your own devices. Decisions are recorded in [docs/decisions/](docs/decisions/), and the topic pages are in [docs/](docs/README.md). The original brief, with milestones 1 to 4, is kept for history in [docs/history/kickoff.md](docs/history/kickoff.md) and is no longer maintained.

Passel is one service, run by the owner at `passel.link` on the owner's server for at most 100 users; nobody else self-hosts it. Keep hosting choices portable: the plan, when the user count gets close to the cap, is to move to Azure. The words are fixed: the verb is **Send**, a thing sent is a **link**, a **note** or a **file**, "item" is the word when the kind is unknown, and the feed is newest first on every client.

## Set up

One bootstrap sets up any machine. It installs the .NET SDK that `global.json` names if none satisfies it, restores the .NET tools, and runs `dotnet atom SetupDevEnvironment`. Running it again changes nothing.

| Host | Command |
|-|-|
| Linux, macOS, dev container | `bash eng/bootstrap.sh` |
| Windows (PowerShell 5.1 or 7) | `powershell -NoProfile -ExecutionPolicy Bypass -File eng/bootstrap.ps1` |
| Claude Code cloud session | Nothing: the environment's setup script and a `SessionStart` hook run the bootstrap and start Docker ([docs/cloud-sessions.md](docs/cloud-sessions.md)) |

`SetupDevEnvironment` uses a Node, npm or Flutter already on the `PATH` only when it is exactly the pinned version. Otherwise it installs its own copy into the tools directory, and never changes a global install. It ends with a report of every tool's version, and fails if one is wrong.

| Environment variable | Effect |
|-|-|
| `PASSEL_TOOLS_DIR` | Where tools are installed. The default is `.tools/` in the repository, which git ignores |
| `PASSEL_SETUP_MOBILE=0` | Skips Flutter and `flutter pub get` |
| `DOTNET_INSTALL_DIR` | Where the bootstrap installs the .NET SDK when it needs to. The default is `~/.dotnet` |

The bootstrap prints the line that puts installed tools on your `PATH`. The list of directories is in `paths.txt` in the tools directory.

### Where each version is pinned

| Tool | Pinned in |
|-|-|
| .NET SDK | `global.json` |
| Atom, the Aspire CLI | `dotnet-tools.json` |
| GitVersion, for the images' version | `GitVersionTool` in `_atom/Targets/IImages.cs` (run with `dotnet tool exec`) |
| Atom's packages, and the API's, AppHost's and tests' NuGet packages (Aspire's match the Aspire CLI) | `Directory.Packages.props` |
| Node | `.node-version` |
| npm, Flutter | `_atom/appsettings.json` (`npm-version`, `flutter-version`); npm also in `packageManager` in `package.json` |
| The Kotlin tests' libraries and the Android they run on | `apps/mobile/android/app/build.gradle.kts`; the Android also in `src/test/resources/robolectric.properties` beside it |
| npm packages | `package.json` in the root and in each workspace package, locked in `package-lock.json` |
| Claude Code in the dev container | `.devcontainer/devcontainer.json` |
| The images' bases (.NET SDK and chiselled ASP.NET, Node, Caddy) | `deploy/images/*/Dockerfile`; PostgreSQL in `deploy/server/compose.yaml` |

## Run targets

Every build, test and setup step is an Atom target in `_atom/`, run the same way locally and in CI:

```
dotnet atom <Target>
dotnet atom --help
```

| Target | What it does |
|-|-|
| `SetupDevEnvironment` | Installs the pinned Node, npm and Flutter where needed, restores npm and pub packages once they exist, and reports versions |
| `BuildWeb` | Builds and type-checks the npm workspace (`npm run build` in the root): `svelte-check` on every Svelte package, and the web app's and the extension's production builds |
| `TestWeb` | Runs the npm workspace's vitest tests (`npm test` in the root), including the check that the generated token files are up to date |
| `BuildApi` | Builds `Passel.slnx`: the API, the AppHost, the API's tests and the build's unit tests |
| `TestApi` | Runs the tests in `Passel.slnx`: the build's unit tests, and the API's integration tests, which start PostgreSQL 18 in Docker with Testcontainers, or use the connection string in `PASSEL_TEST_POSTGRES`, which must be a superuser's: the schema tests create databases and roles |
| `TestMobile` | Checks the Flutter app's formatting, analyzes it and runs its unit and widget tests |
| `BuildMobile` | Builds the Flutter app's debug APK. Needs a JDK and the Android SDK, which the bootstrap doesn't install |
| `TestMobileKotlin` | Runs the unit tests of the Flutter app's Kotlin code (`apps/mobile/android/app/src/test/`) on the JVM, with Robolectric in Android's place and no emulator. Needs JDK 21 or later, in `JAVA_HOME` or on the `PATH`, and the Android SDK |
| `BuildMobileRelease` | Builds the release APK, signed with the release key from .NET user secrets on `_atom`, and checks it with `apksigner verify` ([docs/android-releases.md](docs/android-releases.md)) |
| `TestDeploy` | Tests the deploy gate (`deploy/test/gate-tests.sh`), lints the deploy scripts and `eng/*.sh` with shellcheck when it is installed (always in CI), validates both compose files and both Caddyfiles, runs the monitoring stack and its alert rules on Docker (`deploy/test/monitoring-tests.sh`, about a minute), tests the log trim on made-up logs and on Docker (`deploy/test/log-trim-tests.sh`), and tests the backup against a throwaway PostgreSQL and a local restic repository (`deploy/test/backup-tests.sh`). Needs bash, Docker, curl and jq |
| `BuildImages` | Builds the API and web images from `deploy/images/`, without pushing. Needs Docker; the version is GitVersion's, so run it from a normal clone or give `--image-version` |
| `PublishImages` | Builds the images and, with `--push-images true`, pushes them to `ghcr.io/invex-games` and hands their digests to `Deploy`. CI runs it on `main` only. Depends on every build and test target but `TestMobileKotlin`, which CI runs in `BuildMobile`'s job: `--skip` leaves them out |
| `PublishApk` | Builds the signed release APK with `PublishImages`' version, verifies it, and with `--publish-apk true` attaches it to the GitHub Release `v<version>`. Only CI publishes, in the `production` environment |
| `Deploy`, `Rollback` | Deploy the published release to the owner's server, or roll it back, through the deploy gate over SSH, then smoke test. Only CI runs them, in the `production` environment ([docs/deploying.md](docs/deploying.md)) |
| `SmokeTest` | Checks a live site: TLS, HSTS, `/api/health` and its version, the privacy and terms pages, that the development sign-in is refused, and that the refresh endpoint refuses an unknown token with an uncached 401. `--smoke-url`, `--smoke-version`, `--smoke-connect-to` and `--smoke-ca-cert` aim it elsewhere |

`BuildWeb` and `TestWeb` use the pinned Node and npm and install nothing: run `SetupDevEnvironment` first, and again after `package-lock.json` changes.

`TestMobile`, `BuildMobile` and `TestMobileKotlin` use the pinned Flutter and install nothing either, and skip when `PASSEL_SETUP_MOBILE=0`. [apps/mobile/README.md](apps/mobile/README.md) covers running the app.

## CI

The GitHub workflows in `.github/workflows/` are generated from the Atom build definition (`Workflows` in `_atom/IBuild.cs`, shared steps in `_atom/Ci.cs`). Never edit them by hand.

| Workflow | Runs on | Jobs |
|-|-|-|
| `Validate` | Every pull request into `main`; a newer commit cancels the run it supersedes | `BuildApi`, `TestApi`, `BuildWeb`, `TestWeb`, `TestMobile`, `BuildMobile`, `TestDeploy` and `BuildImages`, in parallel, each on its own `ubuntu-24.04` runner |
| `Build` | Every push to `main`, queued, never cancelled | The same jobs but `BuildImages`; then `PublishImages` once they all pass, then `Deploy` and `PublishApk`, which each wait for the owner's approval in `production` |
| `Rollback` | By hand (`workflow_dispatch`) | `Rollback`, in `production` |

Each job checks out, sets up .NET from `global.json`, runs `bash eng/bootstrap.sh --headless` and then its target. `BuildMobile`'s job then runs `TestMobileKotlin` as well, which needs the same JDK, Android SDK and Gradle downloads. The jobs without Flutter set `PASSEL_SETUP_MOBILE=0`. `BuildMobile` and `PublishApk` add a JDK; the runner image has the Android SDK. The workflow token has no permissions, except `packages: write` for `PublishImages`, `id-token: write` for the deploy jobs (Tailscale's OpenID Connect sign-in) and `contents: write` for `PublishApk` (the release), and the workflows never use `pull_request_target`. Every action is pinned to a full commit SHA in `_atom/Ci.cs`.

- **Gradle's downloads:** Maven Central rate limits the runners (429 Too Many Requests). `BuildMobile` keeps what Gradle downloaded in a GitHub cache keyed on the app's Gradle files, `pubspec.lock` and `_atom/appsettings.json` (Flutter's pin), and falls back to the newest earlier one. The Android that the Kotlin tests run on is among them: Robolectric would fetch that jar itself while the tests run, so `apps/mobile/android/app/build.gradle.kts` has Gradle fetch it. `PublishApk` has no cache on purpose: it holds the signing key, and every job of a run on `main`, including those that run npm packages, can write the caches it would restore. Both jobs also have Gradle's own retry, which `apps/mobile/android/gradle.properties` lengthens to about two minutes for each refused dependency request. Those two property names are internal to Gradle: check them when the Gradle wrapper is bumped.
- **Regenerating:** any `dotnet atom` run without `--headless` regenerates the workflows; `dotnet atom Gen` does only that. Commit them with the change to `_atom/`.
- **The stale check:** a run with `--headless`, as every CI step is, fails with "One or more workflows are out of date" when the committed workflows differ from what the definition generates. The bootstrap gets `--headless` in CI for that reason: without it, `SetupDevEnvironment` would regenerate them on the runner first.
- **Line endings:** on Windows the generator writes CRLF; git stores LF (`.gitattributes`), and the check ignores line endings.

## Running everything

`dotnet aspire run` in the root (or `aspire run` with the tools on the `PATH`, or `dotnet run --project src/Passel.AppHost`) needs Docker, and starts:

| Resource | Address | What it is |
|-|-|-|
| `postgres` | assigned by Aspire | PostgreSQL 18, with a data volume per checkout |
| `api` | `http://localhost:5080` | The API in Development, where it accepts `Authorization: Dev <user>`. Its `https` endpoint gets a port from Aspire |
| `web` | `http://localhost:5173` | The web app's Vite dev server, proxying `/api` to the API |
| `extension` | port 3000 | The extension's `wxt dev`: load `apps/extension/.output/chrome-mv3-dev` unpacked |

The API's and the web app's ports are fixed in `src/Passel.AppHost/LocalPorts.cs` (the extension's is WXT's default), and every client's development default points at 5080: the API's port can't come from Aspire, because the Android emulator can't read Aspire's environment. So only one run fits on a machine, and the stub API can't run beside it. The AppHost runs the web app and the extension on the npm in the tools directory's `paths.txt` (`PASSEL_TOOLS_DIR`, or `.tools/`) when setup installed one there, and installs no packages itself.

The Android app stays outside Aspire: start an emulator, then `flutter run` in `apps/mobile`. Its debug build calls `http://10.0.2.2:5080`, the host's port 5080 as the emulator sees it. All three clients sign in as `dev`, so they share one feed; production builds of the web app and the extension sign in with Google instead ([docs/running-locally.md](docs/running-locally.md#signing-in-with-google)), as does the Android app's release build ([apps/mobile/README.md](apps/mobile/README.md#signing-in)). [docs/end-to-end-check.md](docs/end-to-end-check.md) is milestone 2's check that a note sent from each appears live on the other two; repeat it after a change that touches how the clients reach the API.

`npm run docs` serves the docs site, the Markdown in `docs/` rendered by Docsify, on port 3001.

## Layout

| Path | What it holds |
|-|-|
| `_atom/` | The Atom build project: targets in `Targets/`, shared helpers in `Helpers/`, the workflows in `IBuild.cs` and `Ci.cs` |
| `.github/workflows/` | The GitHub workflows, generated from `_atom/` |
| `eng/` | The bootstraps, the cloud sessions' setup script (`cloud-setup.sh`), and the Vite configuration that serves the docs site (`npm run docs`) |
| `.devcontainer/` | The dev container for Codespaces, VS Code and Rider |
| `.claude/settings.json` | Shared Claude Code permissions for the routine commands |
| `package.json` | The npm workspace's root: `packages/*` and `apps/*` |
| `packages/core/` | The client core with no framework: the API client, Google sign-in's tokens (`AuthSession`: refresh, rotation and sign-out), the event stream reader, the feed store, sending and saving files (`FileSender`, `FileSaver`), and the pictures of images (`Thumbnails`), and a fake API (`testing/`) for tests and local runs |
| `packages/ui/` | The design tokens (`src/tokens/`), the outputs generated from them, and the Material 3 Svelte components (`src/components/`) |
| `apps/web/` | The SvelteKit web app, with the static adapter and the PWA plugin |
| `apps/extension/` | The WXT Chrome extension (Manifest V3): the popup, the background service worker, and the same app in a tab (`entrypoints/files/`), which sends files and saves large ones |
| `apps/mobile/` | The Flutter app for Android |
| `apps/mobile/android/app/src/test/` | The tests of the app's Kotlin code. `Phone.kt` runs the real `MainActivity`, called over its channels as Dart calls it, and can end the app at any moment and start it again from the disk as it was then |
| `apps/mobile/lib/theme/passel_tokens.g.dart` | The tokens as Dart constants for the Flutter app, generated from `packages/ui` |
| `Passel.slnx` | The .NET solution: the API, the AppHost and the tests (not `_atom/` itself) |
| `src/Passel.Api/` | The API: .NET minimal APIs on Marten and PostgreSQL. `Database/` holds its schema setup: the `db-migrate` command, the startup check and `roles.sql` ([docs/database.md](docs/database.md)). `Files/` keeps the files' bytes on the disk ([0019](docs/decisions/0019-files.md)); locally in `.files/`, which git ignores |
| `src/Passel.AppHost/` | The Aspire AppHost that runs everything locally (`aspire.config.json` points `aspire run` at it) |
| `src/Passel.ServiceDefaults/` | OpenTelemetry and health checks, shared by the .NET services |
| `tests/Passel.Api.Tests/` | The API's integration tests |
| `tests/Passel.Build.Tests/` | Unit tests of the build's pure helpers in `_atom/Helpers/`, whose source files they compile rather than reference `_atom` |
| `deploy/` | The deploy: the two images' Dockerfiles (`images/`), the server's files and the deploy gate (`server/`), the site block for the server's Caddy (`caddy/`), the monitoring's compose project (`monitoring/`), and the gate's tests, the local end-to-end run, the backup's tests and the monitoring's tests (`test/`) ([docs/deploying.md](docs/deploying.md), [docs/backups.md](docs/backups.md), [docs/monitoring.md](docs/monitoring.md)) |
| `docs/` | The docs site: `index.html` (Docsify, with no build step), `_sidebar.md` and the pages |
| `docs/api/` | The API contract (`openapi.yaml` and its README), and the JSON fixtures in `fixtures/` that test suites share |
| `docs/decisions/` | Decision records, and the decision agenda |
| `docs/history/` | The original kickoff brief, kept for history and no longer maintained |
| `resources/` | Icons, and the banner and icon sources |

## Running the web clients without Aspire

Start the stub API, in memory, and then either client:

| What | Command | Configuration |
|-|-|-|
| The stub API, on port 5080 of the loopback address | `npm run stub --workspace @passel/core` | `PORT`. `HOST`: the address to listen on (`127.0.0.1` when unset). `PASSEL_STUB_SENDS_PER_MINUTE`, `PASSEL_STUB_SIGN_INS_PER_MINUTE`, `PASSEL_STUB_REFRESHES_PER_MINUTE`, `PASSEL_STUB_UPLOADS_PER_MINUTE`: the rate limits (the API's 60, 10, 30 and 60 when unset; 0 turns one off), lowered to see a client meet a 429. `PASSEL_STUB_FILE_MB`, `PASSEL_STUB_STORAGE_MB`: the largest file and a user's storage (the API's 100 and 1024 when unset). `PASSEL_STUB_DISK_FULL=1`: refuses every upload as a server short of space does |
| The web app, on port 5173 | `npm run dev --workspace @passel/web` | `PASSEL_API_URL`: where the dev server proxies `/api` (the stub when unset). `VITE_PASSEL_DEV_USER`: the development user (`dev` when unset). `VITE_PASSEL_AUTH=google`: sign in with Google instead, which a production build always does ([docs/running-locally.md](docs/running-locally.md#signing-in-with-google)) |
| The extension | `npm run dev --workspace @passel/extension`, then load `apps/extension/.output/chrome-mv3-dev` unpacked | `WXT_PASSEL_API_URL`: the API's origin, which also sets the host permission (the stub when unset; `https://passel.link` in a production build). `WXT_PASSEL_DEV_USER`: the development user. `WXT_PASSEL_AUTH=google`: sign in with Google instead, which a production build always does |

## Conventions

- **Commits:** conventional-commit messages (`feat:`, `fix:`, `chore:`, `docs:`, `build:`), which GitVersion reads (`GitVersion.yml`).
- **How work lands:** every change is a draft pull request to `main` on `Invex-Games/passel`, which only the owner merges ([0015](docs/decisions/0015-pull-requests-from-milestone-2.md)). CI runs every build and test target on each pull request ([CI](#ci)); a pull request also says what it ran locally that CI can't, such as the Android emulator or the end-to-end check.
- **Line endings:** LF everywhere (`.gitattributes`). `eng/bootstrap.sh` is committed as executable; after changing it on Windows, run `git update-index --chmod=+x eng/bootstrap.sh`.
- **No secrets to build or test.** Targets run with nothing configured.
- **When to stop and ask the owner:** a decision that isn't recorded in `docs/decisions/`, an owner-only step, or anything irreversible or outward-facing. Do everything else, and verify it.
- **Design tokens:** edit the data in `packages/ui/src/tokens/`, then run `npm run generate --workspace @passel/ui`, which rewrites the colour roles (`colors.g.ts`), the CSS (`src/theme/tokens.css` and the Tailwind theme `theme.css`) and the Dart constants. Commit them together: `TestWeb` fails when a generated file is stale. Components use the Tailwind utilities (`bg-primary-container`), never a raw colour.
- **npm install scripts:** npm 12 runs a dependency's install script only when `allowScripts` in the root `package.json` allows it. The workspace needs none; `fsevents` (macOS only, shipped prebuilt) is denied. After adding a dependency, `npm approve-scripts --allow-scripts-pending` lists new scripts to review, but only of packages installed on this platform: check `package-lock.json` for new `hasInstallScript` entries too.
- **GitVersion** can't read a worktree's `.git` file, so run version-dependent targets from a normal clone.
- **Permissions:** `.claude/settings.json` allows the routine commands. Rules are per tool, and sessions on Windows use both shells, so add each command twice: as a `Bash(...)` rule and as a `PowerShell(...)` rule.
- **TypeScript stays on 6** (`~6.0.3` in the root `package.json`): `svelte-check` and the Svelte language server accept only TypeScript 5 and 6 as peers, and a bare `npm i -D typescript` installs 7. Move only when `npm view svelte-check peerDependencies` accepts 7.
- **Design:** bold Material You, the same on every client: strong tonal colour on large surfaces, big type, large rounded shapes and pill buttons, and spring motion that honours reduced motion. A quiet neutral UI with one accent is the wrong result. The colour roles are computed once, in `packages/ui`, from the seed `#00AAFF` (`src/tokens/seed.ts`); the Flutter app uses the generated Dart constants and never recomputes them with Dart's own colour library, which can drift. On Android 12 and later the app takes dynamic colour, with the brand palette as the fallback; the web app and the extension always use the brand palette. The web components are Passel's own, on Bits UI: not shadcn-svelte (the owner's decision) and not `@material/web`, which is in maintenance mode.
- **Secrets:** CI holds only the deploy and signing credentials, as environment secrets of `production`; public values such as the Google client ids and the Firebase app options are repository variables. The server's own secrets (database passwords, the Sqids alphabet, the access token signing key `PASSEL_AUTH_SIGNING_KEY`, and the FCM service account key `PASSEL_FCM_SERVICE_ACCOUNT_KEY`) never go through CI and stay in the server's root-only `.env`. Every secret is a named Atom parameter, which the workflows map secrets onto and local release builds read from .NET user secrets on `_atom`. GitHub's secrets can't be read back, so the owner keeps the keys in the password manager too.

## Gotchas

These cost time once; the fixes are in place, but they bite again in new code.

- **The server's Caddy sets security headers on every response,** and replaces the ones the API sends unless the site block says otherwise (`?` before the header's name). Check a header the API sets through the local stack, not only on the API.
- **Reading a request's body with a timeout:** cancel it with `BodyReader.CancelPendingRead`. Cancelling the read's token leaves Kestrel's reader half-way, and it logs an Error, which alerts.
- **Chrome closes the extension's popup** as soon as something else takes the focus, and stops its requests with it. Anything that takes more than a moment belongs in the page in a tab (`apps/extension/entrypoints/files/`), which needs no permission.
- **Vite's dev proxy hides an upload's early refusal:** the API answers 413, 409 or 507 before it has read the body, and the page behind the proxy sees only a broken connection. Check refusals against the stub API, or through Caddy.
- **Marten 10** generates no code at runtime, and logs a lost optimistic-concurrency race at Error even when the code handles it, which an Error alert then sees.
- **A test that starts its own server** copies the API's `appsettings.json`, whose `AllowedHosts` answers every request with 400 unless the test overrides it, as `ApiFixture` does.
- **Driving the AppHost from a script:** `dotnet aspire start` runs it in the background, `dotnet aspire logs <resource>` reads a resource's output, including the command line it started, and `dotnet aspire stop` stops everything it started.
- **Aspire's JavaScript resources** run the first `npm` on the `PATH` and install packages before starting unless told not to. The AppHost names the pinned `npm` by its full path in the package-manager annotation; `AddViteApp` and `WithNpm` each add one, so remove both before adding your own, since `WithAnnotation` with `Replace` throws when there are two.
- **Flutter 3.50** needs Gradle 9.3.1, AGP 9.1.1 and Kotlin 2.4.10 or later. AGP 9 turns `resValue` off unless it is turned back on, and Material comes from the `material_ui` package.
- **The Firebase options:** keep `google-services.json` and `flutterfire configure`'s generated files out of git; nothing needs them. Their values are repository variables ([0014](docs/decisions/0014-owner-only-steps.md)), passed as `--dart-define` values, which the Android build writes as the string resources Firebase starts from ([Push and devices](apps/mobile/README.md#push-and-devices)). So Firebase starts with the app's process, before any Dart runs, as when a push starts it.
- **Push in the background** runs in an isolate of its own, even while the app's main isolate is alive. It must never refresh Passel's tokens: a second refresh rotates the refresh token under the main isolate, and the API signs the installation out for reuse.
