# Passel: kickoff brief

> **History.** This is Passel's original brief, kept for the record and no longer maintained. Milestones 1 to 4 are done. [AGENTS.md](../../AGENTS.md), the [docs](../README.md) and the [decisions](../decisions/README.md) are what is current; where they disagree with this brief, they win. Its notes on cloud sessions in particular are out of date: [Claude Code cloud sessions](../cloud-sessions.md) has what was measured.

Read this first. It hands Passel over from a proof of concept to a fresh start, and was written on 26 and 27 November 2026. Keep it until milestone 4 is done, then fold what still matters into the real docs and delete it.

## What Passel is

Passel sends things between your own devices. A **link**, a **note** or a **file**, sent from an Android phone, a Chrome extension or the web, appears at once on the others. The verb is **Send**. Use "item" when the kind is unknown. The feed is newest first, on every client.

## The shape of the new project

- **One service, run by the owner.** It is hosted on the `passel.link` domain on the owner's own Linux server, with Docker Compose behind Caddy. Nobody else self-hosts it. The app and the extension talk only to Passel's own server, so its address and the sign-in client ids can be build values. The API shares the web app's origin, under `passel.link/api` ([0003](../decisions/0003-one-origin.md)).
- **At most 100 users.** Registration closes once 100 accounts exist, and a new sign-in after that sees a "Passel is full" page. When the count gets close, the plan is to move to Azure and ask for donations, so keep hosting choices portable ([The path to Azure](#the-path-to-azure)).
- **Clean slate.** The old GitHub repository, the Google Cloud and Firebase projects, the Key Vault and every credential are being retired. Nothing carries over except this brief, [the proof-of-concept notes](../poc-notes.md) and the files kept in this folder.

## How we work: decide early, then build autonomously

The aim is for Claude to do as much of the work as possible on its own, with the owner stepping in rarely. Three things make that possible.

### 1. Decide early, all at once

At the end of milestone 1, write `docs/decisions/agenda.md`. It lists every [open point](#open-points), every [question to answer](#questions-to-answer-before-milestone-2) and every owner-only step, each with a recommendation. Then stop and hold one decision session with the owner.

Record each answer as a decision record in `docs/decisions/`, dated. Then mark the point here as decided, with a link to its record, so no later session asks again. A question that comes up later goes to the owner in a batch, not one at a time.

### 2. Owner-only steps, up front and in order

Some steps need the owner's accounts, money or identity. Do them all in one go after the decision session and before milestone 2, in this order, since each needs what comes before it. The session added email forwarding and Azure Blob Storage for backups as steps 8 and 9 ([0014](../decisions/0014-owner-only-steps.md)):

1. **Identifiers and keys:**
   - **The Android application id** is decided in the session. It is permanent on Play, and developer verification registers it against the signing key.
   - **The extension's manifest `key`** fixes the extension's id, which its OAuth client needs. Claude generates the key pair; the owner stores the private key.
   - **The Android release keystore:** Claude can generate it. The owner stores it in the password manager, with one offline copy.
   - **The SSH deploy key** for the forced-command gate on the server: Claude generates it, and the owner installs it with sudo, under a new deploy user.
2. **The GitHub repository,** its `production` environment and its secrets ([Secrets](#secrets)).
3. **The Google Cloud project:**
   - **The OAuth consent screen.** It can stay in "Testing" until the privacy policy is live at `passel.link/privacy` in milestone 3, because publishing it needs that URL.
   - **The OAuth clients:** web, extension (with the id from step 1) and Android (with the application id and the release key's SHA-1).
4. **The Firebase project,** with the Android app under the application id, and the FCM credential in whichever form the session chose.
5. **The Tailscale tailnet,** its access rules and the CI credential (OpenID Connect, so no stored secret).
6. **The Android developer and Chrome Web Store accounts,** if the distribution decision needs them.
7. **DNS** for `passel.link`, and for `api.passel.link` if the API gets its own host.

### 3. Every part running end to end, early

Milestone 2 is a thin version of the whole product on the owner's machine, not one finished part:

- the API and PostgreSQL under Aspire
- the web app in the browser
- the extension loaded unpacked
- the Android app on the emulator

Sending a note from one client must show it on the others. Once that works, Claude can check its own work on every client: tests, the AppHost, the browser, the emulator through `adb`, and screenshots.

### When Claude stops

Claude stops only for:

- a decision that isn't recorded
- an owner-only step
- something irreversible or outward-facing: a push to production, publishing to a store, a destructive change on the server

Anything else, Claude does and verifies itself.

**How work lands:**

- **Until there is a remote,** commit straight to `main` with conventional-commit messages.
- **From milestone 2,** every change is a draft pull request to `main`, which only the owner merges. The repository was pushed at the start of milestone 2, not milestone 3 ([0015](../decisions/0015-pull-requests-from-milestone-2.md)).

**Permissions:** a shared `.claude/settings.json` in the repository allows the routine commands, so a session isn't stopped by prompts for everyday work. Those are the Atom targets, `dotnet`, `npm`, `flutter`, `adb`, `docker` and `git`. Rules are per tool, and sessions on this machine use both shells, so list each command twice: as a `Bash(...)` rule and as a `PowerShell(...)` rule.

## Stack

| Part | Choice |
|---|---|
| API | .NET 11 (pinned in `global.json`), minimal APIs, Marten on PostgreSQL 18 |
| Local orchestration | Aspire AppHost: PostgreSQL, the API, the web app's Vite dev server and the extension's `wxt dev` |
| Mobile app | Flutter, Android only, Riverpod 3 |
| Extension and web app | Svelte 5 (runes) and TypeScript in one npm workspace ([Web app and extension](#web-app-and-extension)) |
| Design | Bold Material You on every client: Material 3's colour, type, shape and motion, from one set of tokens ([Design](#design)) |
| Build and CI | Atom (`dotnet atom <Target>`) for every target, locally and in CI. The GitHub workflows are generated from the Atom build definition, not written by hand |
| Versions | GitVersion with conventional commits (`GitVersion.yml`) |
| Hosting | Docker Compose on the owner's server, images on GHCR, Caddy for TLS |

## Web app and extension

Chosen for small bundles, so the popup opens at once, and for polished UI with little code:

- **Layout of the workspace:**
  - `packages/core`: plain TypeScript with no framework (the feed store, server-sent events, parsing and the API client), tested with vitest.
  - `packages/ui`: Passel's Material 3 Svelte components, and the design tokens that the app's theme is generated from too.
  - `apps/web`: SvelteKit with the static adapter served by Caddy, with `@vite-pwa/sveltekit` for install and the share target ([0004](../decisions/0004-web-app-base.md)).
  - `apps/extension`: **WXT**, using `ui` and `core`. It is built on Vite and Manifest V3, hot-reloads the popup, the side panel and the service worker, and generates the manifest from the entry points. It ships its own browser types (`@wxt-dev/browser`), so `@types/chrome` isn't needed.
- **Styling:** Tailwind CSS v4 on the Material 3 tokens ([Design](#design)). Components are built on **Bits UI**, which is headless and accessible.
- **Build:** Vite (on Rolldown) for both apps, and vitest for tests.
- **npm 12 and install scripts.** npm 12 skips dependencies' install scripts unless they are allowed (its `allow-scripts` setting). In milestone 2, allow the ones the workspace needs in its npm configuration, and check that every tool still runs afterwards.
- **TypeScript 6, not 7.** `svelte-check` declares `typescript: ^5 || ^6` as its peer, and the Svelte language server `^5.9.2 || ^6.0.2`: the native TypeScript 7 compiler doesn't offer the API they build on. Pin `typescript` to `~6.0.3`, because `latest` is now 7.0.2 and a bare `npm i -D typescript` installs 7. Move only when TypeScript 7.1 is final and `npm view svelte-check peerDependencies` accepts it.

## Design

The frontends are **bold, and lean hard into Material You**: Material 3 at its expressive end, the same on the Android app, the web app and the extension. That means:

- strong tonal colour on large surfaces, rather than grey with one accent
- big, confident type
- large rounded shapes and pill buttons
- motion with spring and character

A quiet neutral UI with an accent colour is the wrong result.

- **Colour:**
  - **The seed** is the brand colour, taken from the Passel icon in `resources/`. Work it out once, in milestone 2, from `icon-512.png` with the colour utilities' quantiser and scorer, and record it here as a hex value. **Worked out:** `#00AAFF`, by `packages/ui/scripts/derive-seed.ts`, which a test runs again.
  - **Where each client gets its colours:**
    - On Android 12 and later, the app takes its colours from the wallpaper (dynamic colour, through `dynamic_color`), with the brand palette as the fallback.
    - The web app and the extension always use the brand palette. Browsers can't read the wallpaper, and the owner decided against syncing the phone's palette to them.
  - **The palette.** `@material/material-color-utilities` turns the seed into the full set of Material 3 colour roles (primary, secondary and tertiary, their containers, and the surface levels), for light and dark. Compute the roles once, in `packages/ui`, with one scheme variant: **Vibrant, on the 2025 colour spec**, which keeps the brand blue as the primary container and tints the surfaces (the 2021 spec's surfaces are close to grey). Both are one constant in `packages/ui/src/tokens/seed.ts`.
    - **On the web** they become CSS custom properties. Tailwind v4's `@theme` maps its utilities to them, so components say `bg-primary-container` and never a raw colour.
    - **For the app** the same computed roles are written into the generated Dart theme. Don't recompute them with Dart's own colour library, which is a separate implementation and can drift.
- **One source of tokens.** `packages/ui` holds the tokens as data: the seed, the computed colour roles, the type scale, the shape scale and the motion. The web's CSS and the app's generated Dart theme both come from it.
- **Type:** Roboto Flex (variable, OFL licensed), self-hosted on the web through `@fontsource-variable/roboto-flex` and bundled in the app. Use Material 3's type scale (display, headline, title, body and label), leaning on the large sizes.
- **Shape:** Material 3's shape scale, with large corner radii on cards and sheets, and full pills for buttons and the floating action button.
- **Motion:** spring-based, as Material 3's expressive motion describes. On the web that means Svelte's `Spring` class from `svelte/motion` (the lower-case `spring` is deprecated). On Flutter it means its spring simulations. Use it for live arrivals, the send sheet and the undo snackbar, and honour `prefers-reduced-motion` and the system's animation scale.
- **Components:**
  - **Flutter** uses Material 3 widgets from `material_ui`, themed by the tokens.
  - **The web app and the extension** use Passel's own Material 3 components in `packages/ui`, built on Bits UI primitives.
  - **Not `@material/web`.** Google's Material web components are in maintenance mode, pending new maintainers.
  - **Not shadcn-svelte** (the owner's decision). It is Bits UI with a flat, neutral look, the opposite of Material You, and its colour variables don't map onto Material 3's roles. Its source is still a useful example of how to put Bits UI parts together for the harder components, such as a combobox, a dialog or a date picker. Read it; don't install it.
- **Accessibility:** the colour roles give text a contrasting pair on every surface, and dark mode comes with the palette. Every control gets a visible focus ring, and touch targets are at least 48 px.

## Isolated environments

The repository must build and test the same way on this machine, in a Claude Code cloud session, in a GitHub Codespace, on a GitHub Actions runner and in a fresh clone anywhere else. The host provides a short list of basics, and the repository supplies the rest.

**Host prerequisites**, the only things any environment must have:

- **Linux:** git, bash, curl, ca-certificates, unzip, xz-utils and libicu, plus Docker wherever the tests run. On a bare `ubuntu:24.04` image that is `apt-get install -y git curl ca-certificates unzip xz-utils libicu74`. The `mcr.microsoft.com/devcontainers/base:ubuntu-24.04` image already has all of them.
- **Windows:** PowerShell, git and Docker Desktop. This machine has both Windows PowerShell 5.1 and PowerShell 7 (`pwsh`). `bootstrap.ps1` must run on both, since 5.1 is what every Windows machine has.

A .NET SDK is not on the list: the bootstrap installs the one `global.json` names when none on the machine satisfies it.

### One bootstrap, used everywhere

`eng/bootstrap.sh`, with a `bootstrap.ps1` twin, does four things:

1. It installs the SDK that `global.json` names with Microsoft's `dotnet-install` script, into `~/.dotnet`, if no installed SDK satisfies it.
2. It runs `dotnet tool restore`.
3. It runs `dotnet atom SetupDevEnvironment`.
4. It makes the installed tools reachable on the `PATH` (see [Getting tools onto the PATH](#getting-tools-onto-the-path)).

**`SetupDevEnvironment` lives in the `_atom` project, and must be written there.** Atom 5.3.1 has no Flutter or Node module. It does the rest in C#, so nothing depends on the shell:

- **One tools directory.** The target installs everything it needs into one directory, set by `PASSEL_TOOLS_DIR`. The default is `.tools/` in the repository. The dev container and the cloud set it to `/opt/passel-tools`, outside the repository.
- **Flutter at the pinned version.** Use a Flutter on the `PATH` only when it is exactly that version; otherwise install one into `$PASSEL_TOOLS_DIR/flutter`. Never modify a global install. The proof of concept's `IFlutterHelper` is a starting point, but it ran `git fetch` and checked out the pinned tag inside the owner's own `C:\Apps\flutter`: don't copy that. Flutter can be skipped with `PASSEL_SETUP_MOBILE=0`.
- **Node at the version in `.node-version`,** installed into `$PASSEL_TOOLS_DIR/node` when the one on the `PATH` doesn't match. `actions/setup-node` reads the same file. Node 26 bundles npm 11.20.0, so the target installs npm 12.2.3 into that Node. Node 25 and later no longer ship corepack, so a `packageManager` field alone wouldn't do it.
- **Packages:** `npm ci` and `flutter pub get`, each skipped when its `package.json`, lockfile or `pubspec.yaml` doesn't exist yet. In milestone 1 none of them exist.
- **A check of every tool's version,** npm included, printed as one report.
- **No build version.** It doesn't turn on GitVersion's build version. GitVersion fails before the first commit, in a worktree and in a shallow clone.

**Commit the script as executable.** Run `git update-index --chmod=+x eng/bootstrap.sh`, since a commit from Windows loses the bit, and call it as `bash eng/bootstrap.sh` wherever possible.

### Each environment

| Environment | How it gets set up | Notes |
|---|---|---|
| This machine | `eng/bootstrap.ps1` | Docker Desktop must be running. The Android emulator and device runs happen here, and so does the fallback release APK build |
| GitHub Codespaces, and dev containers in VS Code or Rider | `.devcontainer/devcontainer.json` ([Dev container](#dev-container)) | Check locally with `npx @devcontainers/cli up --workspace-folder .` |
| Claude Code cloud sessions | The cloud environment's setup script runs `bash eng/bootstrap.sh`. A `SessionStart` hook in the repo's `.claude/settings.json` does the per-session part | [Cloud sessions](#claude-code-cloud-sessions) |
| GitHub Actions | The workflows Atom generates set up the .NET SDK from `global.json`, run `bash eng/bootstrap.sh --headless` and then the Atom target ([AGENTS.md](../../AGENTS.md#ci)) | Not run inside the dev container: building the image on every run is slower, and Atom on the runner is enough |

### Getting tools onto the PATH

A tool installed by a child process doesn't reach the shell that called it, so each host needs its own way. Aspire's `npm` and `wxt dev` resources need `node` on the `PATH` too.

| Host | How |
|---|---|
| Dev container | `containerEnv` sets `PASSEL_TOOLS_DIR=/opt/passel-tools`. `remoteEnv` puts `/opt/passel-tools/node/bin`, `/opt/passel-tools/flutter/bin` and `~/.dotnet` first on the `PATH`, and sets `DOTNET_ROOT` |
| Cloud session | The setup script sets `PASSEL_TOOLS_DIR=/opt/passel-tools` and links the tools into `/usr/local/bin`, or the `SessionStart` hook writes them to `CLAUDE_ENV_FILE`. **Superseded:** sessions set no `CLAUDE_ENV_FILE`, the Bash tool reads no `.bashrc`, and `/opt/node22/bin` comes before `/usr/local/bin`, so the bootstrap links the tools into `~/.local/bin` instead ([Claude Code cloud sessions](../cloud-sessions.md)) |
| Actions | The target appends to `$GITHUB_PATH` |
| Windows | The bootstrap prints the line to add to the user's `PATH` |

### What makes a target portable

- **No secrets to build or test.** The `Dev <user>` auth scheme stands in for Google, and the Firebase files are optional. A fork's CI, a Codespace or a cloud session runs everything with nothing configured.
- **Ports.** Aspire assigns ports, and the tests start their servers on port 0, because parallel sessions on one machine were a real problem in the proof of concept. The emulator (through `10.0.2.2`) and the unpacked extension still need the API's address. Have the AppHost hand it to them: the extension through WXT's environment, and the app through a `--dart-define` when the AppHost runs it. A fixed development port for the API endpoint, in the AppHost only, is the fallback.
- **Docker for every dependency.** Aspire runs PostgreSQL 18 for the local run, Testcontainers runs it for the integration tests, and Compose runs it in production. As a fallback, the tests honour an external connection string (`PASSEL_TEST_POSTGRES`, say). Know what that costs: in a cloud session the fallback is the preinstalled PostgreSQL 16, which tests against an older version than production's 18.
- **Images built without a Docker daemon** where possible: the .NET SDK's container support can push an image straight to a registry.
- **Mobile, in three parts:**
  - Unit and widget tests run anywhere Flutter installs.
  - The APK build also needs a JDK and the Android SDK, which the bootstrap doesn't install. CI builds and signs the release APKs, in a job that installs them. A local build on this machine is the fallback. Cloud sessions have OpenJDK 21 but no Android SDK.
  - Emulators and devices are local only: Codespaces and the cloud VM have no hardware virtualisation for them.

### Dev container

Codespaces, VS Code and Rider read `devcontainer.json` natively, so one thin file gives a one-click environment:

- **Base:** the `mcr.microsoft.com/devcontainers/base:ubuntu-24.04` image, with the `docker-in-docker` feature.
- **Setup:** `"postCreateCommand": "bash eng/bootstrap.sh"`, with `containerEnv` and `remoteEnv` as above, so the Linux tools live in `/opt/passel-tools` and never in the checkout.
- **This machine's checkout is a Windows folder.** Bind-mounted into the container, it would get Linux `node_modules` next to the Windows ones, and they would overwrite each other. On this machine, open the dev container with "Clone Repository in Container Volume" rather than on the Windows checkout. Codespaces is unaffected.
- **Claude Code, from Anthropic's native installer, at a pinned version.** Run `curl -fsSL https://claude.ai/install.sh | bash -s <version>` after the bootstrap, with the version from the [Versions](#versions) table, and set `DISABLE_AUTOUPDATER=1` in `remoteEnv`.
  - Not through npm: npm 12 skips the package's install script, which leaves a `claude` command that fails ("claude native binary not installed"). An npm install also updates itself.
  - Not Anthropic's dev container feature, `ghcr.io/anthropics/devcontainer-features/claude-code:1.0`: it installs a Node of its own when the image has none, and always installs the latest Claude Code.
- **Claude's configuration on a named volume** (`claude-code-config-${devcontainerId}`), mounted at `/home/vscode/.claude`, with `CLAUDE_CONFIG_DIR` set to that path, so the sign-in survives a rebuild. The user is `vscode` here. Anthropic's reference container is built `FROM node:20` and runs as `node`, so its paths say `/home/node`.
- **No egress firewall.** If one is added later, start it after the bootstrap.

Don't install .NET, Node or Flutter through features, or the versions will drift from the repository's pins. Claude Code cloud sessions run on Anthropic's own VM and never build a `.devcontainer`, and Actions doesn't need one, so the bootstrap stays the single source of truth. A weekly CI job that builds the dev container keeps it from rotting unnoticed.

### Claude Code cloud sessions

From code.claude.com/docs/en/cloud-environments, read on 27 November 2026. A real session later showed some of this wrong: the snapshot lasts about 2 days, not 7, and the image has Node 22 and 24, not 20 to 22 ([Claude Code cloud sessions](../cloud-sessions.md)):

- **Machine:** an Ubuntu 24.04 VM with about 4 vCPUs, 16 GB of RAM and 30 GB of disk; the docs say these are approximate and may change.
- **Preinstalled:** Docker and Compose, Node 20 to 22, OpenJDK 21, and PostgreSQL 16 (not running). .NET and Flutter are not.
- **The setup script runs as root before the session starts, and is cached only if it finishes in about five minutes.** The cache is a snapshot of the filesystem. It is rebuilt when the script or the allowed hosts change, or after about seven days. Running processes are lost, so a container the tests need starts per session, from the hook or the test itself.
- **Keep the default setup fast:** .NET, the tool restore, Node and pulling the Docker images. Leave Flutter out with `PASSEL_SETUP_MOBILE=0` unless the session needs it.
- **Install the tools outside the repository,** with `PASSEL_TOOLS_DIR=/opt/passel-tools`. The docs don't say whether the repository is cloned before the setup script runs, so files inside it may not be cached. Detect the cloud with `CLAUDE_CODE_REMOTE=true`.
- **Network:** the default "Limited" access allows nuget.org, npm, nodejs.org, pub.dev, GitHub, `storage.googleapis.com` (Flutter's artifacts) and Docker Hub. `dotnet-install` downloads from `builds.dotnet.microsoft.com` and `ci.dot.net`, which aren't on that list, so add both as custom domains.
- **Timeouts:** foreground commands time out after 2 minutes by default. A first Flutter run needs a longer `BASH_DEFAULT_TIMEOUT_MS`.
- **Testcontainers:** Docker is there and Docker Hub is allowed, so Testcontainers should work. Confirm it in the first cloud session.

## Secrets

Decided by the owner on 27 November 2026: **GitHub's variables and secrets now, Azure Key Vault only when Passel moves to Azure.**

- **What goes through CI:**
  - the deploy credentials: the Tailscale OpenID Connect credential, with which the runner joins the tailnet without a stored secret, and the SSH key for the deploy gate's forced command
  - the Android release keystore and its passwords
  - later, the Chrome Web Store and Play upload credentials

  These are **environment secrets**, held by a `production` environment, so only a job in that environment ever sees them. GHCR pushes use the built-in `GITHUB_TOKEN`.
- **The approval gate depends on the repository's visibility,** which is an [open point](#open-points). This design assumes a public repository:
  - **Public:** required reviewers on `production`, with the owner as the reviewer. Don't turn on "Prevent self-review", since the owner is the only reviewer.
  - **Private:** on GitHub Free there are no environments or environment secrets at all, so it needs GitHub Pro. Even then there are no required reviewers below Enterprise. The gate becomes deployment branches (`main` and version tags only) plus a manual `workflow_dispatch`.
- **Public values are variables, not secrets.** The Google client ids and the Firebase app options are examples.
- **The server's own secrets never go through CI:** the database passwords, the Sqids alphabet and the FCM credential. They stay in the server's root-only `.env` and in Compose secrets. Key Vault wouldn't help there, since the server would need a credential to read the vault.
- **Pulling images.** GHCR packages are private when first published, whatever the repository's visibility. Either make them public, or add a `read:packages` pull token to the server's secrets.
- **Forks get nothing.** GitHub withholds secrets from `pull_request` workflows triggered from forks, so CI there runs on public values alone ([What makes a target portable](#what-makes-a-target-portable)). The workflows never use `pull_request_target`, which does get secrets. Checked in milestone 3: the generated workflows use only `pull_request`, `push` and `workflow_dispatch`.
- **Every secret is a named Atom parameter.**
  - The generated workflows map the environment secrets onto those names.
  - Local release builds read them from .NET user secrets on the `_atom` project (Atom's `IDotnetUserSecrets`). Atom reads `appsettings.Development.json` only when the environment is Development, so that file isn't the place.
  - Moving to Key Vault later means turning on Atom's Key Vault module with the same names. No target changes.
- **GitHub is not a backup.** Its secrets can't be read back. Keep the release keystore and its passwords, the extension's private key and the SSH deploy key in the owner's password manager, with one offline copy as well.

## Kept from the proof of concept

These files are kept:

- **As they were:** `.editorconfig`, `.gitattributes` (LF everywhere), `GitVersion.yml` and `resources/` (the icons, and the banner and icon sources).
- **Edited:** `.gitignore`, for the new layout. It tracks `packages/`, and has lost the proof of concept's paths. It ignores:
  - the tools directory `.tools/`, and `.flutter/` and `.pub-cache/`
  - `.claude/settings.local.json`
  - Atom's `_atom/appsettings.Development.json` (but not the apps' development settings)
  - the frontend build output: `.svelte-kit/`, `.output/`, `.wxt/` and `dist/`
- **Updated:** `dotnet-tools.json`, now Atom 5.3.1 and the Aspire CLI 17.0.0. Atom installs the GitVersion it needs by itself.
- **New:** `global.json`, which pins .NET 11.

[docs/poc-notes.md](../poc-notes.md) lists the ideas worth taking from the proof of concept, for milestone 2 onwards.

## Versions

Checked on 26 and 27 November 2026. Check again if the start slips by weeks.

| Tool | Version | Where it is pinned |
|---|---|---|
| .NET SDK | 11.0.100 (runtime 11.0.0; standard-term support to November 2028) | `global.json` |
| Atom | 5.3.1 (the `Invex.Atom.*` packages are 5.3.1 too) | `dotnet-tools.json`; the `_atom` project's package references |
| Aspire CLI | 17.0.0 | `dotnet-tools.json`; match the AppHost's Aspire packages to it |
| Flutter | 3.50.1 stable (the tag exists; check the bundled Dart, 3.14.0, with `flutter --version`) | the `_atom` project's settings |
| Node.js | 26.13.1 LTS | `.node-version` |
| npm | 12.2.3, installed by `SetupDevEnvironment` (Node 26.13.1 bundles 11.20.0) | `packageManager` in the workspace `package.json`, and the target |
| Claude Code (dev container) | 2.1.332 | the native installer's version argument in `devcontainer.json` |
| TypeScript | `~6.0.3` ([Web app and extension](#web-app-and-extension)) | workspace `devDependencies` |
| Svelte | 5.59.2, with `@sveltejs/vite-plugin-svelte` 7.3.2 and `svelte-check` 4.7.8 | workspace `devDependencies` |
| SvelteKit | 3.4.1, with `@sveltejs/adapter-static` 4.0.1 | web app `devDependencies` |
| WXT | 0.21.5 | extension `devDependencies` |
| Vite | 8.4.0 (Rolldown 1.3 inside) | workspace `devDependencies` |
| Tailwind CSS | 4.3.5, with `@tailwindcss/vite` 4.3.5 | `packages/ui` `devDependencies` |
| Bits UI | 2.22.0 | `packages/ui` `dependencies` |
| PWA plugin | `@vite-pwa/sveltekit` 2.0.4, or `vite-plugin-pwa` 2.0.0 for a plain Vite app | web app `devDependencies` |
| Material colour utilities | `@material/material-color-utilities` 0.4.0 | `packages/ui` `dependencies` |
| Roboto Flex | `@fontsource-variable/roboto-flex` 5.3.0 | `packages/ui` `dependencies` |
| Flutter Material | `material_ui` 1.11.1 and `dynamic_color` 2.1.0 (pub.dev) | the app's `pubspec.yaml` |
| vitest | 5.1.2 | workspace `devDependencies` |
| `@types/node` | 26.6.12 | workspace `devDependencies` |
| pngjs | 7.0.0, with `@types/pngjs` 6.0.5, for the seed script | `packages/ui` `devDependencies` |
| jsdom | 31.0.1 | workspace `devDependencies` |

## Milestones

None of the [open points](#open-points) blocks milestone 1, so start building it straight away. Milestone 1 ends by writing the decision agenda; then stop for the owner to check the milestone and hold the decision session ([How we work](#how-we-work-decide-early-then-build-autonomously)). After the owner-only steps, work through milestones 2 to 4 on your own.

### Milestone 1: the bootstrap

The repository has no commits yet. This milestone makes the first one.

**Build:**

- `eng/bootstrap.sh` and `eng/bootstrap.ps1`
- `.node-version`
- the `_atom` build project, with the `SetupDevEnvironment` target described above
- `.devcontainer/devcontainer.json`
- `AGENTS.md`, saying how to bootstrap and run the targets, and linking to this brief until milestone 4 is done
- a new `CLAUDE.md` that points to `AGENTS.md` and to this brief
- `.claude/settings.json`, allowing the routine commands as both `Bash(...)` and `PowerShell(...)` rules ([When Claude stops](#when-claude-stops))
- `docs/decisions/agenda.md`, the decision agenda ([Decide early, all at once](#1-decide-early-all-at-once))

The API, the apps, the workflows and the docs site come later.

**Done when:**

1. **The first commit is made locally,** on `main` with a conventional-commit message and with this brief still in place. There is no remote yet, so the checks below clone that commit.
2. **A bare Linux container works.** From the repository root, after the first commit, this passes, and its version report shows .NET 11.0.100, Flutter 3.50.1, Node 26.13.1 and npm 12.2.3:

   ```
   docker run --rm -v "$PWD:/src:ro" ubuntu:24.04 bash -c "apt-get update && apt-get install -y git curl ca-certificates unzip xz-utils libicu74 && git clone /src /w && cd /w && bash eng/bootstrap.sh"
   ```
3. **The same container works without Flutter.** With `-e PASSEL_SETUP_MOBILE=0` added, the bootstrap also passes, without installing Flutter.
4. **This machine works.** `eng/bootstrap.ps1` gives the same report under both `powershell` (5.1) and `pwsh` (7), using the SDKs already installed and leaving the global Flutter untouched.
5. **A second run changes nothing** and passes again.
6. **The dev container builds** with `npx @devcontainers/cli up --workspace-folder .`, and its `postCreateCommand` succeeds. In a new terminal in it, `dotnet --version`, `node --version` and `claude --version` all run and report their pinned versions.
7. **Permission prompts are gone.** A fresh Claude Code session here runs `dotnet atom SetupDevEnvironment` without asking for permission.
8. **The agenda is written,** in `docs/decisions/agenda.md`.
9. **The owner has checked it.** Fixes from that check go into the same local history before anything is pushed.

Docker Desktop isn't running on this machine at the moment, and points 2, 3 and 6 need it.

### Later milestones

Before milestone 2: **the decision session and the owner-only steps.**

2. **Every part running end to end, on the owner's machine.** **Done** on 18 December 2026: [the check](../end-to-end-check.md), with screenshots.
   - **Build:** the API, its tests, the AppHost, the Flutter app and the npm workspace with the web app and the extension. Each gets a build and a test target in Atom, and a thin first version of the feed and of sending.
   - **Done when:** `aspire run` starts everything, and a note sent from any of the web app, the extension (loaded unpacked) and the app on the emulator appears live on the other two.
   - **Also:** work out the brand seed as a hex value ([Design](#design)). Add `README.md` and a `docs/` site.
3. **CI, the repository and the deploy.** **Done** on 20 December 2026.
   - Generate the workflows from Atom. The repository was already pushed in milestone 2 ([0015](../decisions/0015-pull-requests-from-milestone-2.md)). **Done** on 18 December 2026: every pull request and every push to `main` builds and tests everything ([CI](../../AGENTS.md#ci)).
   - Deploy to the owner's server, with a new deploy user and gate, and the Caddy site blocks back in place.
   - Publish the privacy policy at `passel.link/privacy`.
   - **Delivered:**
     - **CI:** the `Validate` and `Build` workflows, generated from Atom, with every action pinned to a commit ([CI](../../AGENTS.md#ci)).
     - **The deploy:** each push to `main` publishes the images and, once the owner approves in `production`, deploys them to the owner's server through the SSH deploy gate over Tailscale, then smoke tests the site; `Rollback` goes back one release ([0016](../decisions/0016-milestone-3-deploy.md), [docs/deploying.md](../deploying.md)).
     - **The privacy policy and terms** at `passel.link/privacy` and `passel.link/terms`, prerendered, and linked from the extension ([0010](../decisions/0010-privacy-and-deletion.md)).
     - **The signed APK:** `PublishApk` signs the release APK with the release key, checks it with `apksigner`, and attaches it to the GitHub Release ([0008](../decisions/0008-android-distribution.md), [docs/android-releases.md](../android-releases.md)).
     - **Backups:** a nightly restic backup of the database and files to Azure Blob Storage, watched by Healthchecks.io, with a scratch and a production restore ([0009](../decisions/0009-backups.md), [docs/backups.md](../backups.md)).
     - **Monitoring:** Alloy ships Passel's logs to Loki, and Grafana alerts on them to Telegram ([0011](../decisions/0011-monitoring.md), [docs/monitoring.md](../monitoring.md)).
     - **Log retention:** Loki keeps 14 days, and an hourly trim keeps the Docker logs of Passel's containers within that too ([docs/monitoring.md](../monitoring.md#log-retention)).
     - **Client error reports:** the web app, the extension and the Android app report unhandled errors to `POST /api/client-errors`, which logs them at Error so the alert fires. A report carries only the error's type and its stack frames.
   - **Still the owner's to do:**
     - The server steps for monitoring and the log trim ([docs/monitoring.md](../monitoring.md#the-owners-one-time-setup)): re-run `install.sh`, fill in `monitoring.env` with the Telegram bot, start the stack, reach Grafana over the tailnet and send a test alert, set up UptimeRobot, and check that `passel-log-trim` runs each hour. Outside the repository: keep the owner's own Caddy error log, and the repository's Actions logs, within 14 days.
     - The first restore drill ([docs/backups.md](../backups.md#the-restore-drill)).
     - The open privacy and retention questions: those raised with the privacy policy that it leaves out (such as what a push message carries, link previews and a minimum age), and whether the policy should still say server logs record IP addresses, when Passel's own logs don't.
     - Confirm the version-code scheme before the first Play release, since it can't change after ([docs/android-releases.md](../android-releases.md#version-names-and-codes)).
4. **The cloud environment's setup script,** with Testcontainers confirmed there. **Done** on 20 December 2026: the setup script and the session hook landed in pull request #26, and a fresh cloud session ran `dotnet atom TestApi --headless` on Testcontainers with PostgreSQL 18 ([Claude Code cloud sessions](../cloud-sessions.md)).

After milestone 4, the product's features are built on top of this skeleton, and the decisions already recorded let that run with little input from the owner.

## Open points

Each is tagged with the milestone it would block. **All were settled in the decision session on 17 December 2026**; the records are in [docs/decisions/](../decisions/).

- **The Android application id (before milestone 2):** **Decided:** `link.passel.app` ([0001](../decisions/0001-android-application-id.md)). it is permanent on Play and is registered against the signing key, and the Firebase app and the Android OAuth client need it. The proof of concept used `com.invex.passel.mobileapp`.
- **The repository (before milestone 2):** **Decided:** public, named `passel`, MIT ([0002](../decisions/0002-repository.md)). public or private, its name, and the license (MIT, AGPL or none). Visibility sets the deploy gate ([Secrets](#secrets)): a private repository needs GitHub Pro for environment secrets, and gets no required reviewers below Enterprise.
- **One origin or two (milestone 2):** **Decided:** one origin, the API at `passel.link/api` ([0003](../decisions/0003-one-origin.md)). the web app and the API both on `passel.link`, or the API on its own host, `api.passel.link`. This sets CORS, the OAuth origins and the extension's host permissions.
- **The web app's base (milestone 2):** **Decided:** SvelteKit with the static adapter ([0004](../decisions/0004-web-app-base.md)). SvelteKit with the static adapter, or a plain Vite single-page app.
- **Sign-in providers for launch (milestone 2):** **Decided:** Google only ([0005](../decisions/0005-sign-in-providers.md)). Google only, or Microsoft too.
- **The signup cap's rules (milestone 2):** **Decided:** no waitlist, owner-only invites, a deleted account frees its place ([0006](../decisions/0006-signup-cap.md)). whether there is a waitlist, how invites work under it, and whether a deleted account frees a place. Its mechanics are under [questions to answer](#questions-to-answer-before-milestone-2).
- **Pre-prod (milestone 3):** **Decided:** none at launch ([0007](../decisions/0007-no-pre-prod.md)). whether there is one, and where it runs. If it shares the production server, its deploys need production's approval, because a deploy gets the whole Docker daemon.
- **Android distribution (milestone 3):** **Decided:** Play with a full account, plus signed APKs on GitHub Releases ([0008](../decisions/0008-android-distribution.md)). the Play Store, or signed APKs on GitHub Releases installed with Obtainium. These facts are from developer.android.com/developer-verification, with its FAQ updated 10 November 2026:
  - **When:** enforcement started on 30 September 2026 in Brazil, Indonesia, Singapore and Thailand, for apps from participating stores. It goes global in 2027, sideloaded apps included, with no date yet.
  - **Exempt:** installs over ADB.
  - **The free account** is a "limited distribution" account for a few devices that end users authorise. Google's own pages disagree on the limit: 20 devices on the main page and in the FAQ, 50 in the limited-distribution guide. Either way it is fewer than 100.
  - **A full account** costs $25 and needs a government ID. Package names are registered against the signing key, and a lost key means a package can't be registered.
  - **Unregistered apps** install only through an "advanced flow": developer mode, a one-day wait, then a warning on every install.

## Questions to answer before milestone 2

A one-owner service capped at 100 users needs these settled early, in the same decision session:

- **The signup cap:** **Decided** ([0006](../decisions/0006-signup-cap.md)).
  - Count accounts under a lock or a unique sequence, so two sign-ins at the same moment can't make account 101.
  - Decide whether the owner's account counts.
  - A new device for an existing user must still work past the cap; only new accounts are refused.
  - Keep an admin override.
- **Backups and restore:** **Decided:** restic to Azure Blob Storage ([0009](../decisions/0009-backups.md)).
  - an encrypted copy off the server (the proof of concept dumped onto the same host)
  - a stated recovery point and retention
  - a restore drill as a milestone task

  The retention also sets how long a deleted account's data survives.
- **Privacy and deletion:** **Decided** ([0010](../decisions/0010-privacy-and-deletion.md)).
  - **Legal:** the owner is the data controller, so the service needs a privacy policy and terms. Google's OAuth consent screen, the Chrome Web Store and Play all require a privacy policy.
  - **Play's rules:** Play also requires account deletion both in the app and on the web.
  - **What deletion covers:** an export of the user's data, and deletion of their files, devices and push tokens, with a stated time for backups.
  - **Contact:** an address for abuse reports.
- **Monitoring:** **Decided:** Loki and Grafana, UptimeRobot, Healthchecks.io ([0011](../decisions/0011-monitoring.md)). nothing replaces the Application Insights that was left behind. Name the tools for:
  - an external uptime check
  - disk-usage alerts, since files have a quota
  - error alerts
  - log retention
  - an alert when certificate renewal fails
- **How the server authenticates to FCM.** **Decided:** a no-organisation project and a scoped key ([0012](../decisions/0012-fcm-authentication.md)). Where secrets live is decided ([Secrets](#secrets)). A Google Cloud organisation created after May 2024 blocks service-account keys by default, so choose between workload identity federation and a project outside the organisation.
- **Cost:** **Decided:** donations through GitHub Sponsors ([0013](../decisions/0013-cost-and-donations.md)). domain renewal, Play ($25 once), the Chrome Web Store ($5 once), GitHub Pro if the repository is private, and off-site backup storage. Also the donation channel, and any tax or terms it brings.

### The path to Azure

The parcel store interface and configuration from the environment are not enough on their own. Moving also means:

- **Scaling:** keep a single API replica, or move the server-sent events fan-out, `LISTEN`/`NOTIFY` and the per-instance stream caps off the instance.
- **Connection pooling:** avoid PgBouncer in transaction mode, which breaks `LISTEN`.
- **The database version:** confirm that Azure Database for PostgreSQL offers version 18.
- **The move:** `pg_dump` and a copy of the files, then a DNS cutover.
- **Secrets:** move them to Key Vault through Atom's module, under the same parameter names ([Secrets](#secrets)). The server's secrets can then come from the vault through a managed identity.

## Lessons that cost time

**Milestone 1:**

- **GitVersion and worktrees.** GitVersion 6, which Atom uses, can't read a worktree's `.git` file. Run version-dependent Atom targets from a normal clone.
- **Atom's workflow generator** writes CRLF on Windows. `git checkout -- .github` undoes the noise.
- **Node's Linux builds need `libatomic.so.1`,** which a bare `ubuntu:24.04` lacks (the devcontainers base image has it). `bootstrap.sh` installs `libatomic1` when it is missing, as root or through passwordless sudo.
- **`npm.cmd` on Windows isn't a reliable version source.** It hands over to an npm in the user's global prefix when it finds one, and finds it under Windows PowerShell but not under PowerShell 7. `SetupDevEnvironment` reads the version from the npm package inside the Node directory instead. On this machine that means the global Node, which bundles npm 11.20.0, isn't used, and the pinned Node goes into `.tools/node`.

**Milestone 2:**

- **Flutter 3.50** needs Gradle 9.3.1 or later, AGP 9.1.1 or later and Kotlin 2.4.10 or later. AGP 9 turns `resValue` off unless you turn it back on. Since Flutter 3.47, Material comes from the `material_ui` package.
- **Marten 10** (10.4.0, pinned in `Directory.Packages.props`) generates no code at runtime. It logs lost optimistic-concurrency races at Error even when the code handles them.
- **Tests that start their own server** copy the API's `appsettings.json`. Its `AllowedHosts` then answers every request with 400 unless the test overrides it.
- **The emulator can't follow Aspire's ports.** An endpoint port the AppHost assigns reaches the web clients through the environment, but the Android app's address is a build value. So the API's `http` endpoint has a fixed port, 5080, not proxied, and every client defaults to it.
- **Aspire's JavaScript resources run the `npm` they find first on the `PATH`,** whatever its version, and their `WithNpm` installs packages before starting unless told not to. The AppHost names the pinned `npm` by its full path in the resource's package-manager annotation. `AddViteApp` and `WithNpm` each add one, so remove both before adding your own: `WithAnnotation` with `Replace` throws when there are two.
- **Driving the AppHost from a script:** `dotnet aspire start` runs it in the background, `dotnet aspire logs <resource>` reads a resource's output (including the command line it started), and `dotnet aspire stop` stops everything it started.
- **`wxt dev` in a fresh clone** logs a failed dependency scan, because `.wxt/tsconfig.json` doesn't exist yet. The extension's `dev` script runs `wxt prepare` first.

**Milestone 3:**

- **Tailscale's trust credential and GitHub's OIDC subject.** The repository uses GitHub's immutable OIDC subject, which names the owner and the repository with their numeric ids (`repo:Invex-Games@<id>/passel@<id>:environment:production`). A credential set to the usual `repo:Invex-Games/passel:...` never matches: the first deploy failed with a 403 ([0014](../decisions/0014-owner-only-steps.md)). `gh api repos/<owner>/<repo>/actions/oidc/customization/sub` shows which one a repository uses.
- **Build tools 37 changed `apksigner verify --print-certs`.** It labels the certificate lines `V2 Signer:` or `V3.0 Signer:` instead of `Signer #1`, so the first `PublishApk` on `main` found no signer. `ApksignerOutput` reads both forms, and its tests use output captured from both versions.
- **Scrubbing error messages lost to type-only reports.** The first client error reports scrubbed URLs, tokens and quoted text out of the error's message, and each review round found another gap. Sending only the error's type and its stack frames, and never the message, closed the whole class at once.
- **Docker's json-file logs rotate by size only.** A quiet container's log can hold lines for months, so keeping a retention period needs a trim of its own, not smaller limits.

**Push and distribution:**

- **The Firebase options.** The Firebase docs describe only `flutterfire configure` and its generated files, so keep those files out of git and write them at build time.
- **The release key.** Back the release signing key up twice: Android developer verification ties package names to it.
