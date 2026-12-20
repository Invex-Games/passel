# 0015: Pull requests from milestone 2

- **Date:** 17 December 2026
- **Status:** Accepted
- **Changes:** "How work lands" in [the kickoff brief](../history/kickoff.md), which pushed the repository in milestone 3

## Context

Milestone 2 builds the API, the npm workspace with the web app and the extension, and the Flutter app. Those parts can be built in parallel once the API contract and the design tokens exist, and parallel work needs branches that are reviewed and merged one at a time. The GitHub repository `Invex-Games/passel` was created in owner-only step 2 and was still empty.

## Decision

The local history is pushed to `Invex-Games/passel` at the start of milestone 2, not milestone 3. From then on every change is a draft pull request to `main`, which only the owner merges.

Milestone 2 lands as these pull requests:

1. The API contract, as a document.
2. The npm workspace and the design tokens, with the brand seed.
3. The API, its tests and the AppHost with PostgreSQL. After 1.
4. `packages/core`, the web app and the extension. After 1 and 2.
5. The Flutter app. After 1 and 2.
6. End to end: the AppHost runs every part, `README.md` and the `docs/` site. After 3, 4 and 5.

## Consequences

- Milestone 3 still generates the workflows from Atom. Until then pull requests have no CI checks, so each one says which targets it ran locally.
- Milestone 3's "push to the new GitHub repository" is already done.
