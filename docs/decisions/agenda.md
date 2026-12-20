# Decision agenda

**Decided on 17 December 2026.** Every item below was settled in the session; the answers are records 0001 to 0014 in this folder. The owner chose differently from the recommendation on two points: backups go to Azure Blob Storage, not B2 or R2 (0009), and error alerts are log-based with Loki and Grafana, not Sentry (0011). This agenda is kept as the record of what was asked.

Written at the end of milestone 1, on 17 December 2026, for one decision session with the owner. It lists every [open point](../history/kickoff.md#open-points), every [question to answer before milestone 2](../history/kickoff.md#questions-to-answer-before-milestone-2) and every [owner-only step](../history/kickoff.md#2-owner-only-steps-up-front-and-in-order), each with a recommendation.

**How to use it:** for each item, accept the recommendation, pick an alternative, or write your own answer. Each answer becomes a dated decision record in this folder (`0001-...md` onwards), and [the kickoff brief](../history/kickoff.md) then marked the point as decided, with a link to its record. Items marked **Blocks M2** must be answered before milestone 2 starts.

## Part 1: open points

### 1. The Android application id (blocks M2)

It is permanent on Play and registered against the signing key. The Firebase app and the Android OAuth client need it.

- **Recommendation: `link.passel.app`.** It is the reverse of the domain the owner already holds, so nobody else can claim it, and it matches the Android App Links file at `passel.link/.well-known/assetlinks.json` later.
- **Alternatives:**
  - `com.invex.passel`, which is close to the proof of concept's `com.invex.passel.mobileapp`, with the `.mobileapp` suffix dropped.
  - Keep `com.invex.passel.mobileapp`. Nothing is published under it, so there is no reason to keep it.

### 2. The repository (blocks M2)

- **Visibility. Recommendation: public.** On GitHub Free a public repository gets environments, environment secrets and required reviewers on `production`, so the deploy gate in [Secrets](../history/kickoff.md#secrets) works as designed at no cost. A private repository needs GitHub Pro for environment secrets, and even then has no required reviewers. The server's own secrets never go through CI, so publishing the code exposes none of them.
- **Name. Recommendation: `passel`,** under the same GitHub organisation as Atom. Say which account if that isn't right.
- **License.** There are two reasonable choices:
  - **Recommendation: MIT,** the same as Atom. It is the simplest, and nobody else is meant to run the service.
  - **AGPL-3.0,** if the owner wants anyone who runs a modified copy as a public service to publish their changes.
  - No license (all rights reserved) also works for a public repository, but then forks can't legally be run, and contributors' rights are unclear.

### 3. One origin or two (milestone 2)

- **Recommendation: one origin.** Serve the web app at `passel.link` and the API under `passel.link/api`, with Caddy routing the path.
  - No CORS at all for the web app.
  - One certificate, and one origin on the web OAuth client.
  - The extension needs one host permission.
  - The path split moves to Azure unchanged: Container Apps and Front Door both route by path.
- **Alternative:** `api.passel.link` for the API. This needs CORS, a second DNS record and certificate, and two origins in the extension's host permissions. It gains independent scaling and caching, neither of which matters at 100 users.

### 4. The web app's base (milestone 2)

- **Recommendation: SvelteKit with `@sveltejs/adapter-static`.**
  - The landing, privacy and terms pages are prerendered as real HTML. Google's OAuth consent screen and the stores link to the privacy page.
  - It has file-based routing, and `@vite-pwa/sveltekit` handles install and the share target.
  - Caddy serves the output as static files.
- **Alternative:** a plain Vite single-page app with `vite-plugin-pwa`. It is slightly smaller and simpler, but the privacy and terms pages would then need hand-written HTML, or would render only with JavaScript.

### 5. Sign-in providers for launch (milestone 2)

- **Recommendation: Google only at launch.** Users are keyed by issuer and subject, not email, so adding Microsoft later is a new provider, not a migration.
  - Every Android phone has a Google account.
  - Microsoft needs its own app registration, a second sign-in flow in three clients, and its own consent setup.

### 6. The signup cap's rules (milestone 2)

- **Waitlist. Recommendation: none at launch.** A new sign-in after the cap sees "Passel is full", with no email collected. A waitlist stores personal data for people who aren't users, which the privacy policy would then have to cover.
- **Invites. Recommendation: owner-only, through the admin override** (see [question 1](#1-the-signup-cap-mechanics-blocks-m2)). Users can't invite anyone.
- **Does a deleted account free a place? Recommendation: yes.** The cap counts accounts that exist now, so it stays a capacity limit and not a lifetime count.

### 7. Pre-prod (milestone 3)

- **Recommendation: no pre-prod at launch.** Verify each change locally under Aspire and in CI. Deploy to production by image digest, with a smoke test after each deploy and a one-command rollback to the previous tag (add-only migrations make that safe).
  - A pre-prod on the same server would need production's approval anyway, because a deploy gets the whole Docker daemon. It would also add a second database, a second set of OAuth redirect URIs and a second DNS name, for little extra safety at this size.
  - Revisit when Passel moves to Azure, where a separate environment is cheap.

### 8. Android distribution (milestone 3)

- **Recommendation: the Play Store, with a full developer account** ($25 once, and a government ID).
  - The free limited-distribution account allows 20 or 50 devices (Google's pages disagree). Either way that is fewer than 100 users.
  - Sideloaded apps from unregistered developers need the "advanced flow" once enforcement goes global in 2027. That means a one-day wait, then a warning on every install, which is a poor first experience.
  - Play also handles updates, and its "account deletion" rule matches what Passel will build anyway.
- **Also:** attach the same signed APK to each GitHub Release, for anyone who prefers Obtainium. It costs nothing, since CI builds the APK anyway.

## Part 2: questions to answer before milestone 2

### 1. The signup cap mechanics (blocks M2)

- **Counting. Recommendation:** create an account inside a transaction that first takes a PostgreSQL transaction-level advisory lock (`pg_advisory_xact_lock` on a fixed key), then counts the accounts and inserts. Two sign-ins at the same moment queue on the lock, so there can't be an account 101. The lock is held for milliseconds, and only on account creation.
- **Does the owner's account count? Recommendation: yes.** The cap is "at most 100 users", and the owner is one. Raise the cap to 101 if you'd rather keep 100 places for others.
- **New devices past the cap:** a sign-in for an existing account always succeeds; only creating an account checks the cap. Tests will cover this.
- **The admin override. Recommendation:** two settings in the server's configuration:
  - `Signup:Cap`, default 100
  - `Signup:AllowList`, Google subjects or verified emails that may sign up past the cap

  Changing either is a server configuration change, not a feature with a UI.

### 2. Backups and restore (blocks M2's design, built in M3)

- **Recommendation:**
  - Every night, dump the database and archive the files together, encrypt them with **restic**, and send them off the server to object storage. Backblaze B2 or Cloudflare R2 both cost cents a month at this size.
  - Run a healthcheck ping after each backup, so a missed backup alerts (see [question 4](#4-monitoring)).
- **Recovery point:** 24 hours. Recovery time: under 2 hours, from the documented restore.
- **Retention:** 7 daily, 4 weekly and 3 monthly snapshots. So **a deleted account's data is gone from backups within 90 days**, and the privacy policy says so.
- **Restore drill:** a milestone 3 task. Restore the latest backup into a fresh Compose stack on another machine, check that the counts and a sample of files match, and write the steps down. Repeat it every six months.
- **Owner-only:** the storage account, and the restic repository password, kept in the password manager with the offline copy.

### 3. Privacy and deletion (blocks M2's data model, published in M3)

- **Legal documents. Recommendation:** a short, plain privacy policy and terms at `passel.link/privacy` and `passel.link/terms`, drafted by Claude in milestone 3 from what the code actually stores, for the owner to review. They name the owner as the data controller. The proof of concept's unmerged draft is a starting point.
- **Deletion in the app and on the web**, as Play requires. Deletion is immediate and covers the account, items, files, devices and push tokens. Only backups keep data, for up to 90 days.
- **Export:** a download of the user's items as JSON, plus their files as a zip, from the web app.
- **Contact:** `privacy@passel.link` for privacy requests and `abuse@passel.link` for abuse reports, forwarded to the owner's mailbox. This adds an owner-only step: email forwarding for the domain (step 8 in Part 3).

### 4. Monitoring

| Need | Recommendation |
|-|-|
| External uptime check | A free external monitor, such as UptimeRobot or Better Stack, on `passel.link` and the API's health endpoint, checked every 5 minutes. It also warns when the certificate is close to expiry, which covers renewal failures |
| Disk-usage alerts | Host monitoring on the server that alerts the owner, with a threshold on the volume that holds files and the database. Per-user file quotas sized so 100 full quotas still fit |
| Error alerts | **Sentry** (the free plan) for the API, the web app, the extension and the app, with personal data scrubbed and no request bodies. The alternative is log-based alerts, which means running a log stack |
| Log retention | Docker's `local` log driver with rotation, keeping about 14 days on the server. Logs never contain item content, push tokens or tokens of any kind |
| Certificate renewal | The uptime monitor's expiry warning, plus Caddy's own logs |
| Backups | A Healthchecks.io check, pinged by each nightly backup, alerting when a ping is late |

### 5. How the server authenticates to FCM (blocks the push work)

- **Recommendation: a Google Cloud project with no organisation, and a service-account key.**
  - A project created under "No organization" isn't subject to the policy, applied by default since May 2024, that blocks service-account keys.
  - The key lives only in the server's root-only `.env` or a Compose secret, never in CI, and has only the Firebase Cloud Messaging role.
  - Rotate it yearly.
- **Why not workload identity federation:** it needs an identity provider whose tokens Google trusts. A self-hosted server doesn't have one. Running one just for this is more moving parts than a scoped key.
- **On Azure:** switch to workload identity federation with the Container App's managed identity, and drop the key.

### 6. Cost

| Item | Cost | Recommendation |
|-|-|-|
| Domain `passel.link` | Yearly renewal at the registrar's `.link` price | Turn on auto-renew |
| Play developer account | $25 once | If the Play decision stands |
| Chrome Web Store | $5 once | Yes: publishing the extension needs it |
| GitHub Pro | About $4 a month | Not needed if the repository is public |
| Off-site backups | Cents a month at this size | Backblaze B2 or Cloudflare R2 |
| Monitoring | Free plans | As in question 4 |
| Donation channel | Platform fees only | GitHub Sponsors, which has low or no fees for personal accounts, linked from the app's About page. Ask a tax adviser how donations are treated before turning it on |

## Part 3: owner-only steps

Done all at once, after this session and before milestone 2, in this order, since each needs what comes before it. Claude prepares everything it can for each step and lists exactly what to click.

| Step | What the owner does | What Claude prepares | Depends on |
|-|-|-|-|
| 1a. Android application id | Confirms it (Part 1, point 1) | Nothing more | |
| 1b. Extension manifest `key` | Stores the private key in the password manager, with an offline copy | Generates the key pair, and computes the extension id from it | |
| 1c. Android release keystore | Stores the keystore and its passwords in the password manager, with an offline copy | Generates it with `keytool`, and prints its SHA-1 for the OAuth client | |
| 1d. SSH deploy key | Creates the deploy user on the server, and installs the key with its forced command, with sudo | Generates the key, and writes the forced-command gate script and the `authorized_keys` line | |
| 2. GitHub repository | Creates it, the `production` environment with the owner as required reviewer, and the secrets | Lists every variable and secret by name. Pushes nothing until milestone 3 | Point 2 |
| 3. Google Cloud project | Creates it under "No organization", the OAuth consent screen (left in Testing), and the three OAuth clients | The exact values: origins, redirect URIs, the extension id and the release SHA-1 | Steps 1a to 1c, point 3 |
| 4. Firebase project | Adds Firebase to that project, registers the Android app under the application id, and creates the FCM service-account key | Where the key goes on the server | Steps 1a, 3, question 5 |
| 5. Tailscale | Sets up the tailnet, the access rule (`tag:ci` to port 22 on the server only) and the CI OAuth client | The access-rule JSON | Step 1d |
| 6. Store accounts | Creates the Play developer account (with ID verification) and the Chrome Web Store account | Nothing; both take days to verify, so start them early | Point 8 |
| 7. DNS | Points `passel.link` (and `www`) at the server. Also `api.passel.link` if point 3 chooses two origins | The records | Point 3 |
| 8. Email forwarding (new) | Sets up `privacy@` and `abuse@passel.link` forwarding at the registrar or mail host | Nothing | Question 3 |
| 9. Off-site backup storage (new) | Creates the bucket and an access key scoped to it, and stores the restic password | The restic and cron setup, in milestone 3 | Question 2 |

Steps 8 and 9 aren't in the kickoff brief's list. They come from the recommendations above, and fall away if those are declined.

## Not on this agenda

These are already decided, in [the kickoff brief](../history/kickoff.md), and aren't reopened: the stack, secrets in GitHub until Azure, the brand palette on the web with dynamic colour on Android, no shadcn-svelte, and no `@material/web`.
