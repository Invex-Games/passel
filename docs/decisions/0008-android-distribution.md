# 0008: Android distribution: Play, plus APKs on GitHub Releases

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 8 in the [decision agenda](agenda.md)

## Context

The free limited-distribution account allows 20 or 50 devices, fewer than 100 users. From 2027, sideloaded apps from unregistered developers install only through an "advanced flow" with a one-day wait and a warning on every install.

## Decision

- The app ships on the **Play Store** under a **full developer account** ($25 once, with government ID verification).
- CI also attaches the **same signed APK** to each GitHub Release, for Obtainium users.

## Consequences

- Owner-only step: create the Play developer account early, since verification takes days.
- The release key is backed up twice; Play and developer verification tie the package name to it.
- Play requires account deletion in the app and on the web (see 0010).
