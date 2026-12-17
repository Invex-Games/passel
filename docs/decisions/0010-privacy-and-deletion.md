# 0010: Privacy, deletion and contact

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** The third question before milestone 2 in the [decision agenda](agenda.md)

## Context

The owner is the data controller. Google's OAuth consent screen, the Chrome Web Store and Play all need a privacy policy, and Play needs account deletion both in the app and on the web.

## Decision

- A short, plain **privacy policy** and **terms** at `passel.link/privacy` and `passel.link/terms`, drafted by Claude in milestone 3 from what the code stores, and reviewed by the owner.
- **Deletion** in the app and on the web is immediate, covering the account, items, files, devices and push tokens. Only backups keep data, for up to 90 days (0009).
- **Export:** from the web app, the user's items as JSON plus their files as a zip.
- **Contact:** `privacy@passel.link` and `abuse@passel.link`, forwarded to the owner.

## Consequences

- Owner-only: set up the email forwarding.
- The privacy policy also names the error reports clients send (0011) and the processors used: Google, Firebase, Azure Storage, UptimeRobot and Healthchecks.io.
