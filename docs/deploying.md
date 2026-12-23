# Deploying Passel

Passel runs on the owner's server as a Docker Compose project behind the server's own Caddy, at `https://passel.link`. Every push to `main` builds and tests everything, publishes two images and, once the owner approves, deploys them by digest and smoke tests the live site. A rollback is one click, or one command on the server. There is no pre-production environment ([0007](decisions/0007-no-pre-prod.md)).

The first deploy was the skeleton ([0016](decisions/0016-milestone-3-deploy.md)): the health endpoint, the privacy and terms pages, and a web app nobody could sign in to. Every client now signs in with Google ([Google sign-in](#google-sign-in)).

## How it fits together

| Piece | What it is | Where it comes from |
|-|-|-|
| `ghcr.io/invex-games/passel-api` | The API, which also runs `db-migrate` | [`deploy/images/api/Dockerfile`](https://github.com/Invex-Games/passel/blob/main/deploy/images/api/Dockerfile): chiselled Ubuntu, no shell, user 1654 |
| `ghcr.io/invex-games/passel-web` | The web app's static build, served by Caddy on port 8080 | [`deploy/images/web/Dockerfile`](https://github.com/Invex-Games/passel/blob/main/deploy/images/web/Dockerfile) and its Caddyfile, user 1000 |
| `/opt/passel` | The compose project: `compose.yaml`, `db-roles.sh`, `roles.sql`, `.env`, and the gate's release files and logs | [`deploy/server/`](https://github.com/Invex-Games/passel/tree/main/deploy/server), put there by `install.sh` |
| `/usr/local/bin/passel-deploy-gate` | The only command CI's deploy key can run | `deploy/server/passel-deploy-gate`, put there by `install.sh` |
| The `passel-edge` Docker network | How the server's Caddy reaches the API (`passel-api:8080`) and the web app (`passel-web:8080`) | `install.sh` creates it; the owner's Caddy joins it |
| `/usr/local/bin/passel-backup` and `passel-backup.timer` | The nightly backup to Azure Blob Storage, and the restore ([Backups and restore](backups.md)) | `deploy/server/`, put there and enabled by `install.sh` |
| `/opt/passel/monitoring`, `passel-monitoring`, `passel-probe.timer` and `passel-log-trim.timer` | Loki, Alloy and Grafana in a compose project of their own, which no deploy touches, the probe that checks the containers, the disks and the certificate every minute, and the hourly trim that keeps Docker's logs of Passel's containers within 14 days ([Monitoring](monitoring.md)) | `deploy/monitoring/` and `deploy/server/`, put there by `install.sh`; started by the owner |
| The `passel.link` site block | TLS, HSTS and the security headers, `/api/*` to the API and everything else to the web app | [`deploy/caddy/passel.link.caddy`](https://github.com/Invex-Games/passel/blob/main/deploy/caddy/passel.link.caddy), pasted into the owner's Caddyfile |

The web app's container, not the owner's Caddy, serves the static files. Its Caddyfile sends `/privacy` and `/terms` to their prerendered pages (`try_files {path} {path}.html`), answers a missing asset with 404, and falls back to the app shell for every other path. So a release is two images, and a rollback restores both together, pages included.

### The compose project

| Service | Image | What it does |
|-|-|-|
| `postgres` | `postgres:18` | The database, in the `pgdata` volume, on the `backend` network only |
| `db-roles` | `postgres:18` | One-shot: runs `roles.sql` as the superuser and sets the two roles' passwords from `.env` ([The database schema](database.md)) |
| `db-migrate` | The API image | One-shot: applies the schema add-only as `passel_owner` |
| `api` | The API image | The API in Production, as `passel_api`, with the `files` volume. Health check: `dotnet Passel.Api.dll healthcheck`, which asks `/api/health` |
| `web` | The web image | The static site. Health check: `wget` on `/` |

The API, `db-migrate` and the web app drop every capability, can't gain new ones and have read-only root file systems. PostgreSQL and `db-roles` keep the capabilities PostgreSQL's image needs to step down from root to its own user, but can't gain new ones. Every container carries labels that keep Watchtower, What's Up Docker and Diun away, so nothing changes outside a deploy. Logs rotate at 10 MB, five files each. Every container but PostgreSQL's also writes its compose project and service into its log lines, by which the monitoring's Alloy knows them ([Monitoring](monitoring.md)).

### A deploy, step by step

1. **Build** (on every push to `main`): the six build and test jobs, and `TestDeploy`.
2. **PublishImages**, once they all pass: GitVersion gives the commit its version (for example `0.3.0-rc.7`), the two images are built with it and pushed to `ghcr.io/invex-games` under that tag. A tag is never moved: if it already exists, it must be from the same commit (a re-run), and its digest is reused. A sign-in, push or pull that fails is tried again, up to five times in all over just under four minutes, with a warning in the log each time; before each new push the job asks whether the tag is there after all. A refused sign-in or a missing permission fails the job at once. The job hands the version and both digests on.
3. **Deploy**, in the `production` environment, which waits for the owner's approval. The job joins the tailnet as `tag:ci` with GitHub's OpenID Connect token, and sends `deploy <version> <api-digest> <web-digest>` over SSH. The gate:
   1. checks the request, logs it, and runs itself as root through its sudoers rule;
   2. pulls both images by digest, starts PostgreSQL, runs `db-roles` and then `db-migrate`;
   3. starts the API and the web app, and waits up to five minutes for both to be healthy;
   4. records the release in `/opt/passel/release.env`, moving the one before to `release.previous.env`, and removes Passel's older images.

   If any step fails, nothing is recorded: the gate prints the logs and the job fails. A failure before `db-roles` has succeeded leaves the running release alone. A later one recreates the running release's containers, so they pick up any password `db-roles` has just changed; a failed first deploy removes its own instead.
4. **The smoke test** checks `https://passel.link`: the certificate validates and has at least 7 days left, every page sends HSTS and `Cache-Control: no-cache`, `/api/health` is healthy and reports the deployed version, `/privacy` and `/terms` are their prerendered pages (by their titles) rather than the app shell, `/api/me` with the development sign-in answers 401, and `POST /api/auth/refresh` with a token that isn't one answers a 401 problem with `Cache-Control: no-store`, which shows the anonymous auth endpoints are reached without needing a Google token. A 429 with `Retry-After` passes too, with a warning: the runner's address, which other jobs may share, is over the refresh limit, and the release is not at fault. If it fails, the job sends `rollback <version>`, which rolls back only while that release is still the current one, so a rollback or deploy that ran in the meantime stays, smoke tests the release it went back to, and fails.

## The owner's one-time steps

In this order, once this change is merged: its Build run publishes the images and then waits for the owner's approval, and steps 1 to 4 come before approving it.

1. **Get the files onto the server.** A clone of the repository at `main`, anywhere, for example:

   ```bash
   git clone https://github.com/Invex-Games/passel.git ~/passel
   ```

2. **Install the gate, its sudoers rule and the compose project,** from that clone:

   ```bash
   cd ~/passel && sudo bash deploy/server/install.sh
   ```

   It checks that the `passel-deploy` user, Docker, Compose, sudo, flock, curl and systemd are there, installs `/usr/local/bin/passel-deploy-gate` (root's, mode 755) and `/etc/sudoers.d/passel-deploy` (after `visudo` checks it), creates `/opt/passel` (root only) with `compose.yaml`, `db-roles.sh`, `roles.sql` and `env.example`, creates the `passel-edge` network, and creates `/opt/passel/.env` from `env.example`, mode 600, if there is none. It also installs the backup and enables its nightly timer, and creates `/opt/passel/backup.env`, which [Backups and restore](backups.md#the-owners-one-time-setup) covers. It installs the monitoring too, enables its probe timer and creates `/opt/passel/monitoring.env`, which [Monitoring](monitoring.md#the-owners-one-time-setup) covers. It starts no container. It warns if `passel-deploy` is in the `docker` group: take it out, since that group is root on the server. The deploy key's `authorized_keys` line from [0014](decisions/0014-owner-only-steps.md) already names the gate, so the key works from now on, and can do nothing else.

3. **Fill in `/opt/passel/.env`** (`sudo nano /opt/passel/.env`). Every value is described in the file:

   | Value | How |
   |-|-|
   | `POSTGRES_PASSWORD`, `PASSEL_OWNER_DB_PASSWORD`, `PASSEL_API_DB_PASSWORD` | `openssl rand -hex 32`, each different. Hex only: they go into connection strings |
   | `PASSEL_IDS_ALPHABET` | `printf '%s\n' {0..9} {A..Z} {a..z} \| shuf --random-source=/dev/urandom \| tr -d '\n'; echo`. Set it once and never change it: every public id depends on it |
   | `PASSEL_AUTH_SIGNING_KEY` | `openssl rand -base64 48`. It signs Passel's access tokens, and the API refuses to start without it ([Google sign-in](#google-sign-in)) |

   Put all five in the password manager. `POSTGRES_PASSWORD` is fixed when PostgreSQL first creates its data; the two role passwords can change later: edit `.env`, then deploy, for example by re-running the latest Build run's `Deploy` job, which deploys the running release again. `db-roles` sets them on every deploy; a rollback doesn't run it, so it would start the API with a password PostgreSQL doesn't have yet. Check the file stays root's with mode 600; the gate refuses to run otherwise.

4. **Connect the owner's Caddy.** In the compose file of the stack that runs Caddy, add the network to the Caddy service and declare it external:

   ```yaml
   services:
     caddy:
       networks:
         - default        # or whatever it is on now
         - passel-edge

   networks:
     passel-edge:
       external: true
   ```

   Paste [`deploy/caddy/passel.link.caddy`](https://github.com/Invex-Games/passel/blob/main/deploy/caddy/passel.link.caddy) into its Caddyfile, check it (`docker compose run --rm --no-deps caddy caddy validate --config /etc/caddy/Caddyfile`), then recreate the container (`docker compose up -d caddy`), which joins the network and loads the new Caddyfile together. The owner's Caddyfile sets `admin off`, so `caddy reload` can't reach Caddy's admin endpoint: after a later change to the Caddyfile, restart the container (`docker compose restart caddy`) instead. Caddy gets the certificates for `passel.link` and `www.passel.link` from Let's Encrypt at once: the DNS records point at the server and the CAA record allows Let's Encrypt. Until the first deploy, `passel.link` answers 502.

5. **The first deploy.** The merge's Build run has published the two packages, which start **private**. Before approving its `Deploy` job:
   1. On GitHub, under the organisation's Packages, open `passel-api`, then Package settings, then Change visibility, and make it **Public**. The same for `passel-web`. The server pulls them without a token ([0016](decisions/0016-milestone-3-deploy.md)).
   2. In the workflow run, approve the `Deploy` job's `production` deployment.

   It creates the database, its roles and schema, starts everything and smoke tests the site. Check `https://passel.link/privacy` in a browser afterwards, from outside the home network, since a local DNS override sends `passel.link` to a LAN address there.

6. **Backups.** Set them up as [Backups and restore](backups.md#the-owners-one-time-setup) says: until then the database has no off-site copy.

7. **Monitoring.** Set it up as [Monitoring](monitoring.md#the-owners-one-time-setup) says: until then nothing alerts but the smoke test after a deploy.

## Google sign-in

The API signs its own access tokens with `PASSEL_AUTH_SIGNING_KEY` from `/opt/passel/.env`, which `compose.yaml` hands it as `Auth__SigningKey`. Outside Development the API stops at startup without it, with an error that names it, rather than run without sign-in.

**Before approving the first deploy with Google sign-in,** on a server that already runs Passel:

1. Add the key to `/opt/passel/.env` (`sudo nano /opt/passel/.env`), and put it in the password manager:

   ```
   PASSEL_AUTH_SIGNING_KEY=<the output of: openssl rand -base64 48>
   ```

   Base64 of 48 random bytes; the API refuses fewer than 32. The file stays root's, mode 600. The running release ignores it.
2. Then update the server's files, since `compose.yaml` changed: `cd ~/passel && git pull && sudo bash deploy/server/install.sh` ([Changing the server's files](#changing-the-servers-files)).

In that order: the new `compose.yaml` requires the key, so once it is installed, every command that runs through Compose fails until `.env` has it: the gate's deploy, rollback and status, and the backup's restore. A deploy that fails that way stops at starting PostgreSQL, before `db-roles`, so the running release stays as it was.

**Changing the key** later signs every device out of its access tokens, which each client then refreshes within 15 minutes; refresh tokens are kept in the database, not signed, so they keep working. Edit `.env`, then deploy again.

**The Google client ids** aren't secrets, and nothing on the server sets them: the web, extension and Android client ids ([0014](decisions/0014-owner-only-steps.md)) are in the API's `appsettings.json` as `Auth:Google:ClientIds`, the audiences a Google ID token may name. A new OAuth client whose tokens name it as their audience goes there, in a pull request. The API fetches Google's signing keys from `accounts.google.com` and caches them, so it needs outbound HTTPS, which the `backend` network has.

## The signup cap

Passel has room for 100 accounts, the owner's included ([0006](decisions/0006-signup-cap.md)). A sign-in that would create an account past the cap gets the "Passel is full" page; an existing user always signs in, on any device. A deleted account frees its place. Two optional values in `/opt/passel/.env`, which `compose.yaml` hands the API as `Signup__Cap` and `Signup__AllowList`, change that. With neither set, the cap is 100 and nobody is let past it.

| Value | What it does |
|-|-|
| `PASSEL_SIGNUP_CAP` | The cap, a whole number. Lowering it below the accounts there are turns nobody away; it only stops new ones |
| `PASSEL_SIGNUP_ALLOW_LIST` | Who may create an account past the cap, comma-separated: Google subjects (the ID token's `sub`, digits), or email addresses, which match only when Google says the address is verified and the client asked Google for the email. For example `PASSEL_SIGNUP_ALLOW_LIST=104593827364512345678,someone@example.com` |

To change either, edit `.env` (`sudo nano /opt/passel/.env`), then deploy again, for example by re-running the latest Build run's `Deploy` job: the API reads them at startup. The API never stores or logs the email it checks, and logs a refused sign-in without saying whose.

The first `compose.yaml` with these values needs the server's files updated once (`cd ~/passel && git pull && sudo bash deploy/server/install.sh`, [Changing the server's files](#changing-the-servers-files)). Until then the API runs with the defaults, which are the same as leaving both unset.

## Push notifications

The API pushes new items, and deletions, to the Android app through FCM ([0018](decisions/0018-devices-and-push.md)), signed in as the service account `passel-fcm@passel-link.iam.gserviceaccount.com`, whose only role is Firebase Cloud Messaging API Admin ([0012](decisions/0012-fcm-authentication.md), [0014](decisions/0014-owner-only-steps.md) step 4). Its JSON key is `PASSEL_FCM_SERVICE_ACCOUNT_KEY` in `/opt/passel/.env`, base64 on one line, which `compose.yaml` hands the API as `Push__Fcm__ServiceAccountKey`. It never goes through CI.

The value is optional. Without it the API starts and runs as before, with no pushes, and logs one warning at startup: `Push notifications are off: PASSEL_FCM_SERVICE_ACCOUNT_KEY ... is not set`. A value it can't read as a service account key doesn't stop it either: every release reads the same `.env`, so stopping would take a rollback down too. Push is off, and the API logs one Error at startup, `Push notifications are off: PASSEL_FCM_SERVICE_ACCOUNT_KEY is set but can't be used: ...`, which alerts ([Monitoring](monitoring.md#push-notifications)). The message says what is wrong and never quotes the key.

**The owner's step, to turn push on.** Claude never handles the key.

1. Copy the key file the owner created on 17 December 2026 (from the password manager) to the server, for example to `/root/passel-fcm-key.json`, over the tailnet.
2. Encode it, and add it to `.env` (`sudo nano /opt/passel/.env`):

   ```
   sudo base64 -w0 /root/passel-fcm-key.json; echo
   ```

   ```
   PASSEL_FCM_SERVICE_ACCOUNT_KEY=<that one line>
   ```

   The file stays root's, mode 600. Then delete the copy: `sudo shred -u /root/passel-fcm-key.json`.
3. Update the server's files, since `compose.yaml` changed: `cd ~/passel && git pull && sudo bash deploy/server/install.sh` ([Changing the server's files](#changing-the-servers-files)).
4. Deploy again, for example by re-running the latest Build run's `Deploy` job: the API reads the key at startup. Its log then says `Push notifications are on, through FCM project passel-link`: `sudo docker logs passel-api-1 2>&1 | grep Push`, or Grafana's Explore ([Monitoring](monitoring.md#push-notifications)).

Steps 3 and 4 can come in either order: the running API ignores `.env` until it is recreated, and a `compose.yaml` without the value ignores it.

**Rotating the key**, yearly ([0012](decisions/0012-fcm-authentication.md)): create a new JSON key for `passel-fcm` in the Google Cloud console (IAM, Service accounts, `passel-fcm`, Keys), put it in the password manager, replace the value in `.env` as above, deploy, check the log says push is on, and then delete the old key in the console. To turn push off, empty the value and deploy.

## Files

The API keeps files ([0019](decisions/0019-files.md)) in the `files` volume, which `compose.yaml` has mounted since the first deploy, on the same disk as the database. Nothing has to be set for them to work.

**The owner's step: the site block changed,** so do this before approving the first deploy with files. The API sends a downloaded file with `Content-Security-Policy: sandbox`, which keeps a browser from ever running it as a page of Passel's. The site block used to replace every response's policy with its own; it now leaves one that is already there.

1. In the owner's Caddyfile, in the `passel.link` block, put a `?` before `Content-Security-Policy`, or paste [`deploy/caddy/passel.link.caddy`](https://github.com/Invex-Games/passel/blob/main/deploy/caddy/passel.link.caddy) again:

   ```
   ?Content-Security-Policy "frame-ancestors 'none'; base-uri 'self'; object-src 'none'"
   ```

2. Check it (`docker compose run --rm --no-deps caddy caddy validate --config /etc/caddy/Caddyfile`), and restart the container (`docker compose restart caddy`).
3. If the Caddyfile's global options, or anything in front of Caddy, set a limit on the size of a request's body or on how long one may take to arrive (`request_body`, or `read_body` under `servers` and `timeouts`), let an upload of 100 MB through on a slow connection. The site block sets neither, and Caddy has neither by default.

Every other page keeps the policy it had. Until the block is changed, files work, and are still attachments with `nosniff`, but without the `sandbox`.

**A deploy or a rollback cuts off** the uploads and downloads still running 10 seconds after the API is told to stop. The client starts an upload again from the beginning, and can go on with a download where it stopped.

**The margin on the disk.** An upload that would leave less than 5 GB free on the disk is refused, so files can't fill the disk the database needs. To keep another margin, set it in `/opt/passel/.env`, in bytes, and deploy again:

```
PASSEL_FILES_MIN_FREE_BYTES=10737418240
```

`compose.yaml` hands it to the API as `Files__MinFreeBytes`. It is optional, and needs the server's files updated once ([Changing the server's files](#changing-the-servers-files)); until then the margin is 5 GB.

## Deploying

Nothing to do but approve: every push to `main` (a merged pull request) runs the Build workflow, and its `Deploy` job waits for the owner's approval in the `production` environment, as does `PublishApk`, which publishes the Android APK ([Android releases](android-releases.md)). Pushes are queued one at a time, never cancelled, and a run waiting for approval holds the queue: approve or reject each one, or the next push waits behind it. GitHub keeps only the newest waiting run, so a push replaces an older one still queued. To deploy the same commit again, re-run the `Deploy` job; redeploying the running release changes nothing and keeps the previous release as it was.

## Rolling back

**From GitHub:** Actions, then **Rollback**, then Run workflow, and approve it. It sends `rollback`, prints the gate's status and smoke tests the release it went back to.

**On the server:**

```bash
sudo passel-deploy-gate rollback
```

A rollback starts the previous release's two images on the current database, without `db-migrate`: migrations only add, so the previous build's startup check passes ([The database schema](database.md#rollback)). It then swaps `release.env` and `release.previous.env`, so a second rollback returns to the newer release. Only those two releases are kept; for anything older, deploy it again from GitHub by re-running its Build workflow's `Deploy` job.

## Looking at it

| What | How, on the server |
|-|-|
| The current and previous releases, and the containers | `sudo passel-deploy-gate status` |
| Every request the gate received, refused or not | `journalctl -t passel-deploy-gate` |
| What the gate did, as root | `sudo cat /opt/passel/deploy.log` |
| Every release that went live | `sudo cat /opt/passel/releases.log` |
| A service's logs | `sudo docker logs --tail 200 passel-api-1` (or `passel-web-1`, `passel-postgres-1`), at most 13 days of them ([Log retention](monitoring.md#log-retention)), or the last 14 days in Grafana ([Monitoring](monitoring.md#where-to-look)) |

Compose by hand, for anything else, always with both env files:

```bash
sudo docker compose --project-name passel --project-directory /opt/passel --file /opt/passel/compose.yaml \
  --env-file /opt/passel/.env --env-file /opt/passel/release.env ps
```

## Changing the server's files

`install.sh` puts the files in `deploy/server/` and `roles.sql` on the server; a deploy changes only the images. A pull request that changes any of them says so, and once it is merged the owner updates them before approving its deploy:

```bash
cd ~/passel && git pull && sudo bash deploy/server/install.sh
```

The compose file and the gate are root's configuration, so they stay in the owner's hands rather than arriving with an image: the deploy key can choose which of Passel's published images run, and nothing more. The cost is that nothing checks the installed files match the release: a deploy after a merged change to them, without `install.sh`, runs on the old files.

**PostgreSQL's minor releases** come only by hand, since the labels keep updaters away: `sudo docker pull postgres:18`, then the next deploy recreates the container on it (or `up -d postgres` with the compose command above). PostgreSQL restarts, so the API is briefly unavailable.

## Security

- **The deploy key** is in GitHub's `production` environment only. Its `authorized_keys` line accepts it only from Tailscale addresses, with no pty, forwarding or agent, and runs only the gate. The tailnet's policy lets the CI node reach only the server's port 22.
- **The gate** accepts three fixed requests. Versions must be semantic versions and digests `sha256:` with 64 hex digits; the images always come from `ghcr.io/invex-games`. As the deploy user it only checks and logs the request; it then runs itself as root through one sudoers rule, which resets the environment, and checks everything again. It takes a lock, so deploys and rollbacks run one at a time and status never reads a release half-swapped, and it checks each release file it reads, so nothing else reaches Compose.
- **The deploy user** is not in the `docker` group, and can't read `/opt/passel`.
- **Secrets** are only in `/opt/passel/.env`, root's with mode 600: the database passwords, the ids alphabet and the access token signing key. CI sends digests and a version, nothing else.
- **Development sign-in** is refused outside Development by the API itself, and the smoke test checks it on every deploy.
- **Tokens:** only the SHA-256 of each refresh token is stored, and neither token is ever logged.

## What the local run covers

`bash deploy/test/local-stack.sh` runs this deploy on a developer's machine with Docker: it publishes two releases to a local registry, installs the server's files into `.tools/local-stack/root`, runs a Caddy with its own CA on the `passel-edge` network serving the same site block, and drives the gate in its test mode through deploy, deploy, rollback, with the smoke test after each. `bash deploy/test/local-stack.sh down` removes it all.

With the local stack still running, `bash deploy/test/ssh-deploy.sh` runs the `Deploy` and `Rollback` targets as CI does, over SSH to a throwaway SSH server whose key's forced command is the gate (in its test mode, with a fake docker): a first deploy whose smoke test fails and can't roll back, a deploy that passes, a deploy whose smoke test fails and is rolled back, a rollback, and requests the gate refuses.

Neither covers sudo and the sudoers rule, the tailnet, Let's Encrypt, the owner's own Caddy, or pulling public images from GHCR: the first real deploy proves those.
