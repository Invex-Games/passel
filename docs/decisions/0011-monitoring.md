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
