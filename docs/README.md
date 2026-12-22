# Passel

Passel sends things between your own devices. A **link**, a **note** or a **file**, sent from an Android phone, a Chrome extension or the web, appears at once on the others. The feed is newest first, on every client.

Passel is one service, run by its owner at `passel.link`, for at most 100 users. The code is public under the MIT license, at [Invex-Games/passel](https://github.com/Invex-Games/passel).

## Where it is

Milestones 1 to 4 are done ([the kickoff brief](history/kickoff.md)): a thin version of the whole product runs on one machine. `aspire run` starts PostgreSQL, the API, the web app and the extension's dev build, and the Android app runs on the emulator. A note sent from any of the three clients appears live on the other two ([the check](end-to-end-check.md)).

CI builds and tests every part on each pull request and each push to `main`, and each push to `main` is deployed to `passel.link` once the owner approves it ([Deploying Passel](deploying.md)). Claude Code cloud sessions are ready to build and test when they start ([Claude Code cloud sessions](cloud-sessions.md)). The web app, the extension and the Android app sign in with Google and Passel's own tokens; local runs use the development sign-in (`Authorization: Dev <user>`). All three send and save files (the web app and the extension: [Files](running-locally.md#files); the Android app: [Files](../apps/mobile/README.md#files)) and delete items, and push notifications reach the Android app.

## The parts

| Part | What it is |
|-|-|
| The API | .NET minimal APIs on Marten and PostgreSQL 18. It serves every route under `/api` |
| The web app | SvelteKit with the static adapter, installable as a PWA. It shares the API's origin |
| The extension | A Chrome extension (Manifest V3) built with WXT. Its popup shows the feed, sends notes and links, and sends the current tab. Files are sent from a page of its own in a tab, which the popup opens. A keyboard shortcut, `Alt+Shift+S` by default, sends the current tab too, and right-click sends a page, a link or the selected text |
| The Android app | Flutter, with Material 3 and dynamic colour |
| The design tokens | One set of Material 3 tokens, from the brand colour `#00AAFF`, that the web, the extension and the app are all themed from |

## Pages

- [Running Passel locally](running-locally.md): setting up a machine, starting everything, and running each client
- [The end-to-end check](end-to-end-check.md): milestone 2's check, with screenshots
- [The database schema](database.md): the migrate step, the database roles, the check at startup, and why a rollback is safe
- [The API contract](api/README.md), with [`openapi.yaml`](api/openapi.yaml) and its [fixtures](api/fixtures/README.md)
- [Decisions](decisions/README.md): every decision recorded so far
- [The owner's checklist](setup/owner-checklist.md): the steps only the owner can take
- [The kickoff brief](history/kickoff.md): the original brief and milestones 1 to 4, kept for history and no longer maintained

## Viewing these docs

The site is the Markdown in `docs/`, rendered in the browser by [Docsify](https://docsify.js.org): there is no build step. To view it locally, serve the folder with any static server, for example from the repository's root:

```
npm run docs
```

Then open the address it prints (port 3001). Wherever it is served, serve `docs/` at the root of its host: the sidebar and the images use root paths. Every page also reads well on GitHub as it is.
