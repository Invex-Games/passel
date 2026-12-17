# 0004: SvelteKit with the static adapter for the web app

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 4 in the [decision agenda](agenda.md)

## Context

The web app could be SvelteKit with the static adapter or a plain Vite single-page app.

## Decision

- `apps/web` is **SvelteKit** with **`@sveltejs/adapter-static`**, and **`@vite-pwa/sveltekit`** for install and the share target.

## Consequences

- The landing, privacy and terms pages are prerendered as real HTML, which the OAuth consent screen and the stores link to.
- Caddy serves the build output as static files.
- Configuration is read at startup, so one build serves every environment.
