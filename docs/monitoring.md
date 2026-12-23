# Monitoring

Passel's logs go to **Loki** on the server, and **Grafana** alerts on them ([0011](decisions/0011-monitoring.md)). **UptimeRobot** checks the site from outside, and **Healthchecks.io** watches the nightly backup ([Backups and restore](backups.md)). This page is the runbook: what runs, what alerts, where to look, and the owner's steps.

| | |
|-|-|
| Log retention | 14 days, the period the privacy policy states for server logs and error reports: Loki's compactor deletes older lines, and `passel-log-trim` keeps Docker's own copies of Passel's container logs to the same period ([Log retention](#log-retention)) |
| What is logged | Passel's containers, and the journal lines of `passel-probe`, `passel-backup` and `passel-deploy-gate`. Never another stack's containers or another unit's lines: Alloy drops them before Loki |
| Alerts | Grafana, to a Telegram chat. UptimeRobot, by email. Healthchecks.io, for the backup |
| Reached at | Grafana on the server's loopback address, port 3300, over the tailnet. Loki has no port outside Docker |

## What runs

| Piece | What it is | Where it comes from |
|-|-|-|
| The `passel-monitoring` compose project in `/opt/passel/monitoring` | Loki, Alloy and Grafana | [`deploy/monitoring/`](https://github.com/Invex-Games/passel/tree/main/deploy/monitoring), put there by `install.sh` |
| `loki` | `grafana/loki:3.7.11`. Keeps the logs in the `loki` volume, 14 days | `loki.yaml` |
| `alloy` | `grafana/alloy:v1.23.0`. Reads Docker's json-file logs and the journal, keeps Passel's lines and sends them to Loki | `config.alloy` |
| `grafana` | `grafana/grafana:13.3.3`. The Loki data source, the alert rules and the Telegram contact point, all provisioned from files | `grafana/provisioning/` |
| `/opt/passel/monitoring.env` | Grafana's admin password and the Telegram bot's token and chat, root's with mode 600 | Created by `install.sh` from `monitoring.env.example`, filled in by the owner |
| `/usr/local/bin/passel-monitoring` | Starts, upgrades and inspects the stack | `deploy/server/passel-monitoring`, put there by `install.sh` |
| `/usr/local/bin/passel-log-trim` and `passel-log-trim.timer` | Every hour, as root: removes or empties Docker's log files of Passel's containers once their oldest line is 13 days old ([Log retention](#log-retention)) | `deploy/server/`, put there and enabled by `install.sh` |
| `/usr/local/bin/passel-probe` and `passel-probe.timer` | Every minute, as root: the health of the `api`, `web` and `postgres` containers, how full the disks are, and the days left on the certificate `passel.link` serves, as lines in the journal | `deploy/server/`, put there and enabled by `install.sh` |

Every image is pinned by tag and digest, and every container carries the labels that keep Watchtower, What's Up Docker and Diun away.

### Apart from the deploys

The stack is its own compose project. The deploy gate runs Compose on the project `passel` only, for the `api` and `web` services, and never with `down` or `--remove-orphans` ([Deploying Passel](deploying.md)), so a deploy or a rollback never recreates, stops or removes anything here. `gate-tests.sh` checks that every Compose call the gate makes names its own project. The gate's image pruning removes only `passel-api` and `passel-web` images.

The stack changes only when the owner runs `sudo passel-monitoring up`:

- **To start it,** once `monitoring.env` is filled in.
- **To upgrade it:** a pull request that changes `deploy/monitoring/` or the probe says so. Once it is merged, on the server:

  ```bash
  cd ~/passel && git pull && sudo bash deploy/server/install.sh && sudo passel-monitoring up
  ```

  `install.sh` puts the new files in place, removing any the repository no longer has, so Grafana provisions exactly the rules in it. `up` recreates all three containers every time, because each reads its configuration only when it starts: the logs and Grafana's data stay in their volumes, and Alloy carries on from where it was in each file.

`install.sh` itself starts no container.

### How lines get to Loki

Alloy reads the json-file logs in Docker's `containers` directory (`/var/lib/docker/containers`, or wherever `docker info` says Docker keeps its data: `passel-monitoring` asks it) and the journal, read-only. Docker writes each line of a Passel container with its compose project and service, because `deploy/server/compose.yaml` and `deploy/monitoring/compose.yaml` set the json-file option `labels: com.docker.compose.project,com.docker.compose.service`. Alloy keeps the lines of the projects `passel` and `passel-monitoring` and drops the rest. PostgreSQL keeps its old logging options, since changing them would restart the database on the next deploy, so its lines aren't shipped.

Each line in Loki has these labels:

| Label | Values |
|-|-|
| `job` | `docker` for a container, `journal` for the host |
| `project`, `service` | The compose project and service, for `job="docker"` |
| `level` | The API's level (`Information`, `Warning`, `Error`, `Critical`), for the API and `db-migrate` |
| `identifier` | `passel-probe`, `passel-backup` or `passel-deploy-gate`, for `job="journal"` |

### What the logs hold

The API writes its logs as JSON in Production, one line each (`Logging:Console:FormatterName` in `appsettings.json`), and in readable text in Development. It writes one line per request, in the category `Passel.Api.Requests`, with the method, the route's template (`/api/items/{id}`, never the path as sent), the status, the duration, and whether the client gave up:

```json
{"EventId":1330097018,"LogLevel":"Information","Category":"Passel.Api.Requests","Message":"GET /api/me responded 200 in 126 ms (aborted: False)","State":{"Method":"GET","Route":"/api/me","StatusCode":200,"DurationMs":126,"Aborted":false,"{OriginalFormat}":"{Method} {Route} responded {StatusCode} in {DurationMs} ms (aborted: {Aborted})"}}
```

A request that matched no route logs `(unmatched)`, and a method that isn't a standard one logs `OTHER`. `/api/health` isn't logged: the container's health check asks every 15 seconds. ASP.NET Core's own request lines, which hold the full URL, stay off. So the request line holds no query string, header, token, body, item content, user or client address ([0010](decisions/0010-privacy-and-deletion.md), [0011](decisions/0011-monitoring.md)). `RequestLogTests` checks that nothing the API logs at Information or above, in any category, holds a request's query string, its path as sent, its credential or its user. The deploy gate's lines name the CI runner's tailnet address, which is no user's.

The clients' error reports (`POST /api/client-errors`, [the contract](api/README.md#client-error-reports)) are lines at Error in the category `Passel.Api.ClientErrors`. The message names the client and its version; `State` holds the client, the version, and the report's message (the error's type, never its own message text) and stack as the client sent them:

```json
{"EventId":1,"LogLevel":"Error","Category":"Passel.Api.ClientErrors","Message":"Client error in web 1.4.0","State":{"Client":"web","AppVersion":"1.4.0","ErrorMessage":"TypeError","Stack":"    at render (feed.js:1:2)","{OriginalFormat}":"Client error in {Client} {AppVersion}"}}
```

A report has no other property, and the line holds no header, credential or client address: the endpoint rate limits by address in memory only. The fields' limits keep the largest report's line at about 15 KB, under the 16 KB at which Docker splits a line. The clients keep what the user sent out of the message and the stack.

Before any line reaches Loki, from a container or the journal, Alloy replaces the whole query string of any Azure Storage URL (`*.core.windows.net`) and the value of any `sig=` (in a query string or on its own, plain or JSON-escaped) with `REDACTED`. The backup reaches Azure with a SAS token in the URL, so a restic error that printed that URL would otherwise keep the token in Loki for 14 days.

## Log retention

The privacy policy keeps server logs and error reports for 14 days. These are the places Passel's own setup writes logs, and how long each keeps them:

| Where | Kept | What it holds |
|-|-|-|
| Loki | 14 days: its compactor deletes older lines | The lines below that Alloy ships |
| Docker's json-file logs of the `passel` and `passel-monitoring` containers, in Docker's `containers` directory | At most 13 days and an hour: `passel-log-trim` | Everything the containers print: the API's request lines and its errors, the error reports clients send once the API takes them, PostgreSQL's errors, which can quote a row's values, and the web app's Caddy's errors, which name the client's address |
| The journal: `passel-probe`, `passel-backup`, `passel-deploy-gate` and `passel-log-trim` | As the server's journald is set: by size, unless the owner sets `MaxRetentionSec` | The containers' health, the disks, the certificate's days, the backup's output and row counts, releases, and the CI runner's tailnet address. Nothing about a user |
| `/opt/passel/deploy.log` and `releases.log` | Never trimmed | The gate's lines, as in the journal |
| `/var/lib/passel-backup/last-run.log` | Replaced every night | The last backup's output |

Docker's json-file driver rotates by size only (`max-size` and `max-file` in the compose files), and can't rotate by age. On a quiet server a 10 MB file can take months to fill, so without the trim its lines would outlive Loki's. `passel-log-trim` runs every hour from `passel-log-trim.timer`, as root. For every container of the two projects, running or stopped, it reads the first line of each of its log files, which is the oldest, and once that line is more than 13 days old it removes the file, or empties it if it is the one Docker is writing. Docker appends to that file, so it carries on writing at its new start, and rotates as before. The day's margin covers the hour between runs; after the server has been off, the timer runs at the next boot.

Emptying a file drops its younger lines too. They are in Loki, except PostgreSQL's, which aren't shipped: `docker logs passel-postgres-1` shows between none and 13 days of them.

It prints a line to the journal for each file it changes, and a count at the end: `journalctl -t passel-log-trim`. `sudo passel-log-trim` runs it now.

Outside the repository, two more hold Passel's logs:

- **The owner's Caddy.** Passel's site block turns on no access log. But Caddy's error log records every 5xx, such as a 502 while the API is down, with the client's address, the full URL and its headers, at the error level, in the Caddy container's own log, which the owner's logging options keep. A `handle_errors` in Passel's block would hide those lines, but for every site on that Caddy, so Passel's block doesn't add one: the owner's logging keeps them within 14 days, or turns that logger off.
- **GitHub Actions.** A failed deploy prints the last 100 lines of `db-migrate`, the API and the web app into the job's log, and GitHub keeps it as long as the repository's log retention says.

## The alerts

Grafana evaluates every rule once a minute and sends what fires to the Telegram chat, at most every 5 minutes for a group and again every 4 hours while it lasts. Each rule looks only at now: a count over the last few minutes, or the latest reading the probe made, so an alert clears as soon as what caused it does. The rules are in [`rules.yaml`](https://github.com/Invex-Games/passel/blob/main/deploy/monitoring/grafana/provisioning/alerting/rules.yaml), in the folder **Passel**.

| Alert | Fires when | First look |
|-|-|-|
| **Passel container unhealthy** (critical) | The probe finds `api`, `web` or `postgres` missing, stopped or unhealthy twice in 3 minutes, for 2 minutes | `sudo passel-deploy-gate status`, then `sudo docker logs --tail 200 passel-api-1` |
| **Passel API 5xx responses** (critical) | The API answered 5xx three or more times in 10 minutes, not counting requests the client gave up on | Explore: `{job="docker", project="passel", service="api"} \| json \| State_StatusCode >= 500` |
| **Passel API error logged** (warning) | The API, a client's error report, or a `db-migrate` that ran long enough for Alloy to find its log, logged an `Error` or `Critical` line in the last 5 minutes. The gate removes `db-migrate` when it ends and Alloy looks for new logs every 10 seconds, so a quick failed migration may never reach Loki: it fails the Deploy job, and the gate journals `failed at db-migrate` | Explore: `{job="docker", project="passel", level=~"Error\|Critical"}` |
| **Passel client errors spike** (critical) | One client (`web`, `extension` or `android`) reported 10 or more errors in 10 minutes. Each report is also an Error line, so **Passel API error logged** warns on the first: this one says a release is failing widely, or a client is caught in a loop. The endpoint takes 10 a minute from one address and 60 in all, so one device can set it off, and the reports are anonymous: anyone can send them | Explore: `{job="docker", project="passel", service="api", level="Error"} \| json \| Category="Passel.Api.ClientErrors"` |
| **Passel disk filling** (warning) | The probe's latest reading of the file system that holds Docker's data (the database and the files), or of the root, has been over 85% full for 10 minutes | `df -h`, `sudo docker system df` |
| **Passel certificate expiring** (warning) | The probe's latest look at the certificate `passel.link` serves has found less than 14 days left, for 10 minutes. Caddy renews at 30 days, so renewal has been failing for two weeks | The owner's Caddy's logs |
| **Passel monitoring silent** (critical) | No probe line for 10 minutes, or Loki can't be queried, for 5 minutes: the timer, Alloy or Loki has stopped, so the other alerts can't fire | `systemctl status passel-probe.timer`, `sudo passel-monitoring status` |
| The backup missed a night or failed | Healthchecks.io, not Grafana ([Backups and restore](backups.md)) | `journalctl -u passel-backup` |
| The site is down from outside | UptimeRobot (below) | The rows above |

No rule of its own looks at **push**: what needs the owner is already an Error line, which **Passel API error logged** sees ([Push notifications](#push-notifications)).

No rule looks at **429s**, the answers past a [rate limit](api/README.md#rate-limits). Each is a request the API refused at no cost before it read the body, and the request log has it at Information like any other answer; an alert would only pass on what the limit already dealt with, and anyone can send the anonymous ones. Look for them when users say they can't send or stay signed in (below).

When the whole server is down, Grafana is too: UptimeRobot is what says so. The certificate check is the probe's rather than UptimeRobot's: [0011](decisions/0011-monitoring.md) expected UptimeRobot to warn, but its help pages, in December 2026, put certificate monitoring on the paid plans only (its pricing page is less clear). Both can run: if the owner's account turns out to offer certificate warnings, turn them on too.

## Push notifications

The API's FCM sender ([Deploying](deploying.md#push-notifications)) logs by what the owner has to do about it, so only the lines that need the owner alert, through **Passel API error logged**:

| Level | Line | Means |
|-|-|-|
| Error | `Push notifications are off: PASSEL_FCM_SERVICE_ACCOUNT_KEY is set but can't be used: ...` | Once at startup: the value isn't a service account's JSON key, in base64 or as JSON. Push is off until a good key is in `.env` and the API is deployed again |
| Error | `Push is failing: Google refused the FCM service account key ...` | The key was deleted or revoked, or the server's clock is far off. Every push fails. Logged at most once a minute while pushes keep trying. Put a good key in `.env` and deploy |
| Error | `Push is failing: FCM refused the service account ...` | FCM took the key but refused the account (`PERMISSION_DENIED`, `THIRD_PARTY_AUTH_ERROR`): it has lost its Firebase Cloud Messaging role, or the API was turned off in the project. `SENDER_ID_MISMATCH` means the key is another Firebase project's than the app's. No token is dropped for any of these |
| Error | `FCM refused a push message with 400 INVALID_ARGUMENT` | The message itself is wrong, which is a bug in the API: the same happens for every device. With `404 NOT_FOUND`, FCM doesn't know the key's project. No token is dropped |
| Warning | `Push notifications are off: PASSEL_FCM_SERVICE_ACCOUNT_KEY ... is not set` | Once at startup, when the key is unset. Push is off by choice; nothing else is wrong |
| Warning | `Gave up a push to installation ... after 4 tries` (or fewer) | FCM was busy or unreachable for about 7 seconds, or asked for a wait of more than a minute; that one push is lost, and the feed is right either way. Many at once mean FCM or the server's outbound network is down |
| Warning | `Dropped a push: the push queue is full` | Pushes are arriving faster than FCM answers; look for the lines above |
| Warning | `Dropped the push of a deletion: the push queue is half full` | The same, or someone is deleting thousands of items. New items are still pushed, but a phone may keep the notification of a deleted one |
| Information | `Removed the push token of installation ...` | FCM said a device's token is gone, such as an uninstalled app. Routine |

The lines name an installation only by the start of a hash, never by its id, and never hold a push token, an access token or FCM's answer: only its HTTP status and error code. Explore: `{job="docker", project="passel", service="api"} | json | Category=~"Passel.Api.Push.*|Passel.Api.Devices.*"`.

## Files

What the API logs about files ([0019](decisions/0019-files.md)) names one by its internal id at most, never by its name:

| Level | Line | Means |
|-|-|-|
| Warning | `Refused an upload: the disk has ... bytes free` | The disk is down to the margin an upload must leave ([Deploying](deploying.md#files)). Each such upload also answers 507, so three in 10 minutes set off **Passel API 5xx responses**. Links and notes still work. Make room on the disk |
| Warning | `Could not delete a file's bytes; the sweep will try again` | Its record is gone, so nobody can reach it, but its bytes are still on the disk |
| Warning | `Stopped making the thumbnail of file ...: it took too much time`, or `memory` | An image that is damaged, was made to do harm, or is a very large progressive JPEG. Its process was ended, and the item shows an icon. The API tries again a day later, if someone looks at it |
| Warning | `Making the thumbnail of file ... crashed its process, with exit code ...` | A damaged or harmful image again, with the same result. 139 and 134 are a fault in the decoder: if they keep coming, look for a newer SkiaSharp. 137 is the kernel's, when the server ran out of memory |
| Warning | `Could not keep a thumbnail; it is made again next time` | Writing it to the `files` volume failed. Uploads most likely fail as well |
| Error | `Could not delete the bytes of ... files that nothing refers to` | The sweep failed to delete them too. Someone was told they are gone, so look at the `files` volume's owner and mode: it belongs to the API's user, 1654, with mode 700 |
| Error | `The files' sweep failed; it runs again later` | Usually PostgreSQL was away. Look at it if it keeps coming, every 15 minutes |
| Error | `The bytes of file ... are missing: its item is still there` | A download found a record without its bytes: the `files` volume was changed by hand, or restored apart from the database |
| Information | `Deleted ... uploads that were never sent, and ... files that nothing refers to` | Routine |

Explore: `{job="docker", project="passel", service="api"} | json | Category=~"Passel.Api.Files.*"`.

## Where to look

**Reaching Grafana.** Grafana listens on the server's loopback address, `127.0.0.1:3300`, so nothing outside the server reaches it. Either:

- **Over the tailnet,** once (the owner's step 5 below): `sudo tailscale serve --bg --https=8443 http://127.0.0.1:3300`. Then open `https://<the server's tailnet name>:8443/` from any device on the tailnet. It is not Funnel, so it isn't on the internet.
- **Through an SSH tunnel:** `ssh -L 3300:127.0.0.1:3300 <the server>`, then `http://localhost:3300/`.

Sign in as `admin` with the password from `monitoring.env`.

| What | Where |
|-|-|
| The alerts and their state | Grafana, Alerting, Alert rules, folder Passel |
| The API's lines | Explore, Loki: `{job="docker", project="passel", service="api"}` |
| The clients' error reports | Explore: `{job="docker", project="passel", service="api", level="Error"} \| json \| Category="Passel.Api.ClientErrors"` |
| The requests, slowest first | Explore: `{job="docker", project="passel", service="api"} \| json \| Category="Passel.Api.Requests" \| State_DurationMs > 1000` |
| The requests refused past a rate limit | Explore: `{job="docker", project="passel", service="api"} \| json \| Category="Passel.Api.Requests" \| State_StatusCode = 429`. Many on `/api/auth/refresh` from everyone at once would mean the API sees every client as one address: check that the owner's Caddy reaches it directly, not through a proxy that hides the client's address |
| The probe's last checks | Explore: `{job="journal", identifier="passel-probe"}` |
| The backup's runs | Explore: `{job="journal", identifier="passel-backup"}` |
| The deploy gate's requests | Explore: `{job="journal", identifier="passel-deploy-gate"}` |
| The stack's containers | `sudo passel-monitoring status`, `sudo passel-monitoring logs [loki\|alloy\|grafana]` |

## The owner's one-time setup

After this change is merged, on the server:

1. **Install it,** from the clone the deploy uses:

   ```bash
   cd ~/passel && git pull && sudo bash deploy/server/install.sh
   ```

   Besides what it already installs, it puts the stack's files in `/opt/passel/monitoring`, `passel-monitoring` and `passel-probe` in `/usr/local/bin`, installs and enables `passel-probe.timer`, and creates `/opt/passel/monitoring.env`, mode 600, if there is none. Run it **before approving this change's deploy**: the deploy needs the new `compose.yaml` for its containers' logging labels, and without them the API's lines never reach Loki.

2. **The Telegram bot.** Grafana posts the alerts through a Telegram bot to one chat. The bot the server's other notifications already use will do. Otherwise, create one with BotFather. Note its token and the chat's id.

3. **Fill in `/opt/passel/monitoring.env`** (`sudo nano /opt/passel/monitoring.env`):

   | Value | How |
   |-|-|
   | `GF_SECURITY_ADMIN_PASSWORD` | `openssl rand -hex 24`, into the password manager. Grafana sets it only when it first creates its database; to change it later, edit the file and run `sudo passel-monitoring reset-password` |
   | `GF_SERVER_ROOT_URL` | The address from step 5, for the links in the alerts |
   | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | From step 2 |
   | `PASSEL_GRAFANA_PORT` | 3300, unless something on the server already uses it |

   Compose reads the file raw, so no value needs quoting or escaping. `passel-monitoring reset-password` recreates Grafana's container first, so it picks up a changed password. It needs Docker Compose 2.30 or later, which `passel-monitoring` checks.

4. **Start it:** `sudo passel-monitoring up`. It refuses until every value is filled in, then waits for the containers and prints them.

5. **Reach Grafana over the tailnet:** `sudo tailscale serve --bg --https=8443 http://127.0.0.1:3300` (any free port will do), then sign in. Under Alerting, Contact points, `owner`, press **Test**: the chat should get a test message.

6. **UptimeRobot,** in its web UI, on the free plan, with the owner's email as the alert contact:

   | Monitor | Type | URL | Expect | Interval |
   |-|-|-|-|-|
   | `passel.link` | HTTP(s) | `https://passel.link/` | Up when it answers 2xx or 3xx | 5 minutes |
   | `passel.link API` | Keyword | `https://passel.link/api/health` | Keyword `"status":"healthy"` **exists**; alert when it doesn't | 5 minutes |

   The health endpoint also reports the running version, which changes with every deploy, so the keyword is the status rather than the version: the deploy's smoke test checks the version. The free plan checks every 5 minutes, which is what [0011](decisions/0011-monitoring.md) asks for. Look at the monitor's settings for certificate expiry warnings: UptimeRobot's help says they need a paid plan, and the probe's alert covers them either way.

7. **Check it end to end** once the deploy has run: in Grafana, Explore, `{job="docker", project="passel", service="api"}` shows the API's lines, and `{job="journal", identifier="passel-probe"}` a line a minute. Then stop the web app for five minutes (`sudo docker stop passel-web-1`): **Passel container unhealthy** should reach the chat. Then deploy again or `sudo docker start passel-web-1`.

## Security

- **Nothing is published** but Grafana, on the loopback address. Loki and Alloy are on an internal Docker network that reaches nothing outside the server's Docker. Grafana is also on a network with a way out, for Telegram. Grafana has sign-up, anonymous access, the news feed, plugin preinstalls and update checks off.
- **Alloy runs as root,** because Docker's log files and the journal are root's, but with no capabilities, no way to gain any and a read-only root file system, and its mounts are read-only. It can read every container's log files and `config.v2.json` on the server, the other stacks' included, and a `config.v2.json` holds the environment its container was started with: Passel's database passwords, and whatever secrets the other stacks pass that way. It ships only Passel's lines. It has no Docker socket, so it can't start, stop or inspect anything.
- **Loki and Grafana** run as their images' own users, with no capabilities and read-only root file systems.
- **The secrets** are only in `/opt/passel/monitoring.env`, root's with mode 600, which only the Grafana container gets.

## What the tests cover

`TestDeploy` lints `passel-monitoring`, `passel-probe` and `passel-log-trim` with shellcheck, runs `deploy/test/log-trim-tests.sh` (the trim's rules on made-up log files, then on a real container that writes into small rotating files: Docker keeps writing, rotating and reading them after a trim), validates `deploy/monitoring/compose.yaml`, and runs `deploy/test/monitoring-tests.sh`, which starts the stack on the local Docker as the project `passel-monitoring-test` and checks:

- Loki's and Alloy's configurations validate;
- Loki has retention on, at 14 days;
- only Grafana publishes a port, on the loopback address;
- every rule and the contact point are provisioned;
- a container of the project `passel` reaches Loki with its level, and another project's doesn't;
- a made-up SAS token's signature, in an Azure URL and in a JSON-escaped one, is redacted before Loki;
- the largest client error report the API takes reaches Loki as one line, with its level, and parses;
- with the probe's lines and the API's lines pushed in, the 5xx, error, unhealthy and certificate rules go off, and the silence rule doesn't;
- ten client errors from one client set off the spike rule for that client, and three from another don't;
- a disk that was over 85% and a certificate that had 2 days left a minute ago, and are fine now, don't go off: the rules read the latest reading.

It can't show the journal, which a container on a developer's machine or a CI runner doesn't have, Telegram, or the tailnet: the owner's step 7 does.
