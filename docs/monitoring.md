# Monitoring

Passel's logs go to **Loki** on the server, and **Grafana** alerts on them ([0011](decisions/0011-monitoring.md)). **UptimeRobot** checks the site from outside, and **Healthchecks.io** watches the nightly backup ([Backups and restore](backups.md)). This page is the runbook: what runs, what alerts, where to look, and the owner's steps.

| | |
|-|-|
| Log retention | 14 days in Loki, the period the privacy policy states for server logs and error reports. Loki's compactor deletes older lines |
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

The clients' error reports (`POST /api/client-errors`, [the contract](api/README.md#client-error-reports)) are lines at Error in the category `Passel.Api.ClientErrors`. The message names the client and its version; `State` holds the client, the version, and the error's message and stack as the client sent them:

```json
{"EventId":1,"LogLevel":"Error","Category":"Passel.Api.ClientErrors","Message":"Client error in web 1.4.0","State":{"Client":"web","AppVersion":"1.4.0","ErrorMessage":"TypeError: x is undefined","Stack":"    at render (feed.js:1:2)","{OriginalFormat}":"Client error in {Client} {AppVersion}"}}
```

A report has no other property, and the line holds no header, credential or client address: the endpoint rate limits by address in memory only. The fields' limits keep the largest report's line at about 15 KB, under the 16 KB at which Docker splits a line. The clients keep what the user sent out of the message and the stack.

Before any line reaches Loki, from a container or the journal, Alloy replaces the whole query string of any Azure Storage URL (`*.core.windows.net`) and the value of any `sig=` (in a query string or on its own, plain or JSON-escaped) with `REDACTED`. The backup reaches Azure with a SAS token in the URL, so a restic error that printed that URL would otherwise keep the token in Loki for 14 days.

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

When the whole server is down, Grafana is too: UptimeRobot is what says so. The certificate check is the probe's rather than UptimeRobot's: [0011](decisions/0011-monitoring.md) expected UptimeRobot to warn, but its help pages, in December 2026, put certificate monitoring on the paid plans only (its pricing page is less clear). Both can run: if the owner's account turns out to offer certificate warnings, turn them on too.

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

`TestDeploy` lints `passel-monitoring` and `passel-probe` with shellcheck, validates `deploy/monitoring/compose.yaml`, and runs `deploy/test/monitoring-tests.sh`, which starts the stack on the local Docker as the project `passel-monitoring-test` and checks:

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
