# 0011: Monitoring: log-based alerts with Loki and Grafana

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** The fourth question before milestone 2 in the [decision agenda](agenda.md)

## Context

Nothing replaces the Application Insights left behind with the proof of concept. The owner chose log-based alerts over a hosted error tracker.

## Decision

- **Logs and error alerts:** the containers ship logs to **Grafana Loki** on the server, kept for **14 days**. **Grafana** alert rules on Error-level lines notify the owner.
- **Client errors:** the web app, the extension and the Android app report errors to a **rate-limited API endpoint**, with only the message, stack and app version: never item content or tokens. The API logs them, so they alert the same way.
- **Uptime:** **UptimeRobot** (free plan) checks `passel.link` and the API health endpoint every 5 minutes, and warns before the certificate expires. That covers a failed renewal.
- **Disk:** host monitoring on the server alerts on the volume that holds the files and the database. Per-user file quotas are sized so 100 full quotas still fit.
- **Backups:** Healthchecks.io (0009).
- Logs never contain item content, push tokens or any token.

## Consequences

- The Compose stack gains Loki and Grafana. Grafana is reachable only over the tailnet, not the public internet.
- Loki's retention is the log retention stated in the privacy policy.

## Addendum: 19 December 2026

Decided by the owner on 19 December 2026, for the monitoring stack ([Monitoring](../monitoring.md)):

- **Alerts go to Telegram,** through the bot the server's other notifications already use. Grafana's contact point posts to one chat; UptimeRobot alerts by email.
- **The server's probe checks the certificate,** and Grafana alerts when it has less than 14 days left. UptimeRobot's help puts certificate warnings on its paid plans, so the free plan can't be relied on for them.
- **The backup's journal lines go to Loki,** with the probe's and the deploy gate's, and are kept for the same 14 days.

## Addendum: 19 December 2026 (error reports)

The clients send less than this record says. A report's `message` is only the error's type, such as `TypeError`, or a fixed phrase, never the error's own message text, and its `stack` is only scrubbed frames: function names, positions, and the app's own script files (a script on any other origin shows as `[url]`; `native` and `<anonymous>` locations stay as they are). The privacy policy says so.
