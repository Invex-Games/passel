# 0003: One origin for the web app and the API

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 3 in the [decision agenda](agenda.md)

## Context

The API could share the web app's origin or have its own host, `api.passel.link`. This sets CORS, the OAuth origins and the extension's host permissions.

## Decision

- The web app is served at **`passel.link`** and the API under **`passel.link/api`**, with Caddy routing by path.

## Consequences

- No CORS for the web app.
- One certificate, and one origin on the web OAuth client.
- The extension needs one host permission, `https://passel.link/*`.
- Only `passel.link` (and `www`) need DNS records.
- On Azure, the same split is done by path routing.
