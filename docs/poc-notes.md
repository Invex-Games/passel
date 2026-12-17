# Notes from the proof of concept

Passel's proof of concept, built in October and November 2026, is archived on the owner's machine. It includes every branch, its docs and its decision records. Its location is in the owner's local Claude project memory, and the owner can share it. It isn't in this repository, because it holds old secrets.

Read it for ideas, from milestone 2 onwards; don't copy code wholesale. The paths below are inside that archive.

## Worth keeping

| Topic | Where | Keep |
|---|---|---|
| Storage | `docs/decisions/0001-packets-as-documents.md` | Packets as plain Marten documents, not event sourcing. Version 7 `Guid` ids, which sort in creation order, encoded publicly with Sqids. A composite index on user and id serves the feed |
| Product decisions | `docs/decisions/0002-product-decisions.md`, `docs/evaluation/` | Vocabulary and ordering; the Svelte choice replaces its web app stack. The evaluation chapters list security, performance and UX findings that are worth meeting from day one |
| Hosting | `docs/decisions/0004-hosting-on-docker-compose.md`, `docs/guides/deploying.md`, `deploy/` | <ul><li>A Compose stack, with images tagged by version and never moved.</li><li>A one-shot `db-migrate` run as the owner role, an API role with DML only, and a schema check at startup.</li><li>Add-only migrations, so a rollback works.</li><li>An SSH forced-command deploy gate.</li><li>Backups that dump the database and archive the files together.</li></ul> |
| Push | `docs/decisions/0005-push-notifications-on-android.md`, and ADR 0006 on branch `docs/self-hosting-adr` | <ul><li>FCM through a thin HTTP v1 client, queued after the commit and never sent to the sending device.</li><li>Every message is data only, and names its recipient device, so the app drops anything meant for a previous account.</li><li>Notification text carries a link's host or the kind of item, never what the user wrote.</li></ul> |
| Sign-in | `docs/evaluation/features.md` (feature 7), and ADR 0006's token exchange | A Google ID token exchanged once for Passel's own access token and a rotating refresh token, per device. Users keyed by issuer and subject, not email. The ID token's nonce is checked |
| Live updates | `src/webapi/Invex.Passel.WebApi/Services/PacketNotificationListener.cs`, `Endpoints/PacketEndpoints/GetPacketEvents.cs` | Server-sent events fed by PostgreSQL `LISTEN`/`NOTIFY`, dispatched in batches, with heartbeats and `resync` events. The clients reconnect with jitter |
| Link previews | `docs/components/web-api.md#link-previews` | <ul><li>Fetched in the background.</li><li>`http`/`https` only, and public addresses only, checked on every redirect.</li><li>Caps on time and size.</li><li>Left out of telemetry.</li></ul> |
| Files (parcels) | `docs/components/web-api.md#parcels` | <ul><li>The type sniffed from the bytes.</li><li>Thumbnails with SkiaSharp (`NativeAssets.Linux.NoDependencies`; ImageSharp needs a licence key).</li><li>A filesystem store that writes a temp file, flushes, renames and syncs the directory.</li><li>A sweep and an orphan scan.</li><li>Files served under `Content-Security-Policy: sandbox`.</li></ul> |
| Abuse controls | `docs/components/web-api.md#abuse-controls` | Per-user rate limits; packet, byte and file quotas; caps on event streams per user and per instance. With 100 users, size the disk from the per-user file quota |
| Devices | `docs/components/web-api.md#device-registry` | A device per installation, registered idempotently, with a push token that belongs to one device at a time and never appears in logs or responses |
| Contracts | `contracts/` | One wire shape, a committed OpenAPI document, JSON fixtures, and feed scenarios that both client test suites run |
| Dev loop | `docs/getting-started/` | A `Dev <user>` auth scheme in Development only, so nothing needs Google locally. `adb reverse` for a phone on USB, and the emulator reaching the host at `10.0.2.2` |
| Extension | `docs/components/chrome-extension.md` | <ul><li>Manifest V3, with a side panel, keyboard shortcuts and the `passel` address-bar keyword.</li><li>The API called through the service worker.</li><li>A fixed id through the manifest `key`. The Chrome Web Store assigns its own item id, so register its redirect URI too, or use the store's public key as the manifest key.</li></ul> |
| Web app | `docs/components/web-app.md` | Configuration read at startup, so one build serves every environment. Security policies as response headers. Landing, privacy and terms pages; an unmerged draft of the privacy policy is on branch `docs/privacy-policy` |
| Deploy | ADR 0006's decided questions | CI reaches the server over Tailscale, as a short-lived `tag:ci` node allowed only port 22. Deploys go by image digest |

## Left behind

- **Azure hosting** (ADR 0003): the Container Apps path, the Bicep, Key Vault and Application Insights.
- **The open-source, self-hosted model** (ADR 0006): runtime server discovery, a central OAuth project, push modes per server, and API versioning for servers the owner doesn't run.
