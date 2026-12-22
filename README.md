# Passel

Passel sends links, notes and files between your own devices. Send something from an Android phone, a Chrome extension or the web, and it appears at once on the others.

Passel is one service, run by its owner at `passel.link` for at most 100 users. This repository holds all of it: the API, the web app, the Chrome extension and the Android app. It is MIT licensed ([License](#license)).

**Status:** milestones 1 to 4 are done ([the kickoff brief](docs/history/kickoff.md)). A thin version of the whole product runs on one machine, and a note sent from any client appears live on the others. CI builds and tests every part on each pull request, and each push to `main` is deployed to `passel.link` once the owner approves it. Claude Code cloud sessions are ready to build and test when they start. Every client signs in with Google (the web app, the extension and the Android app). All three also send and save files and delete items, and push notifications reach the Android app.

## Set up

One bootstrap sets up any machine. It installs the .NET SDK that `global.json` names if none satisfies it, restores the .NET tools (Atom and the Aspire CLI), installs the pinned Node, npm and Flutter where the ones on the `PATH` aren't exactly those versions, and installs the npm and pub packages. Running it again changes nothing.

| Host | Command |
|-|-|
| Linux, macOS, dev container, cloud session | `bash eng/bootstrap.sh` |
| Windows (PowerShell 5.1 or 7) | `powershell -NoProfile -ExecutionPolicy Bypass -File eng/bootstrap.ps1` |

Running everything also needs Docker. The Android app needs a JDK, the Android SDK and an emulator, which the bootstrap doesn't install.

## Run everything

```
dotnet aspire run
```

This starts PostgreSQL 18, the API on `http://localhost:5080`, the web app on `http://localhost:5173` and the extension's `wxt dev`, and prints the Aspire dashboard's address. Then:

- **The web app:** open `http://localhost:5173`.
- **The extension:** in `chrome://extensions`, turn on Developer mode, choose **Load unpacked** and pick `apps/extension/.output/chrome-mv3-dev`.
- **The Android app:** start an emulator, then run `flutter run` in `apps/mobile`. It reaches the API at `http://10.0.2.2:5080`.

Local runs sign every client in as the development user `dev`, so all three share one feed. [Running Passel locally](docs/running-locally.md) has the details.

## Build and test

Every build and test step is an Atom target, run the same way locally and in CI: `dotnet atom BuildApi`, `TestApi`, `BuildWeb`, `TestWeb`, `TestMobile`, `BuildMobile` and `TestMobileKotlin`. `dotnet atom --help` lists them all.

## Layout

| Path | What it holds |
|-|-|
| `src/Passel.Api/` | The API: .NET minimal APIs on Marten and PostgreSQL |
| `src/Passel.AppHost/` | The Aspire AppHost that runs everything locally |
| `tests/Passel.Api.Tests/` | The API's integration tests |
| `tests/Passel.Build.Tests/` | Unit tests of the build's helpers |
| `packages/core/` | The web clients' core: the API client, the event stream and the feed store |
| `packages/ui/` | The design tokens and the Material 3 Svelte components |
| `apps/web/` | The SvelteKit web app |
| `apps/extension/` | The WXT Chrome extension |
| `apps/mobile/` | The Flutter app for Android |
| `docs/` | The docs site: the API contract, the decisions and how to run Passel |
| `_atom/` | The Atom build: every build, test and setup target |
| `eng/` | The bootstraps, and the docs server's configuration |

## Docs

- [The docs site](docs/README.md), which is the Markdown in `docs/`. `npm run docs` serves it locally.
- [The API contract](docs/api/README.md)
- [Decisions](docs/decisions/README.md)
- [AGENTS.md](AGENTS.md): how to work in this repository, for people and agents
- [The kickoff brief](docs/history/kickoff.md): the original brief and milestones 1 to 4, kept for history

## License

MIT, copyright Invex Games: see [LICENSE](LICENSE) and [decision 0002](docs/decisions/0002-repository.md).
