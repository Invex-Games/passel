# 0016: Milestone 3's first deploy, its images, and what follows in milestone 3

- **Date:** 18 December 2026
- **Status:** Accepted
- **Settles:** The scope of milestone 3's deploy ([KICKOFF.md](https://github.com/Invex-Games/passel/blob/main/KICKOFF.md), milestone 3)

## Context

Milestone 3 deploys Passel to the owner's server. Google sign-in isn't built yet: it comes after milestone 4 ([0005](0005-sign-in-providers.md)). The deploy, monitoring ([0011](0011-monitoring.md)) and the signed APK release ([0008](0008-android-distribution.md)) could land together or apart, and the images could be public or need a pull token on the server.

## Decision

Decided by the owner on 18 December 2026:

- **The first deploy is the skeleton:** the health endpoint, the privacy and terms pages, and a web app nobody can sign in to yet. Google sign-in comes after milestone 4.
- **The development sign-in is never enabled outside Development.** The API refuses it in every other environment, and the post-deploy smoke test checks that it does.
- **The images on ghcr.io are public,** so the server pulls them without a token, and no registry credential is kept on it.
- **Monitoring (0011) and the signed APK release (0008) are part of milestone 3,** each in a pull request of its own after the deploy, not in it.

## Consequences

- The deploy goes live before anyone can sign in, so the privacy policy is at `passel.link/privacy` for the OAuth consent screen and the store listings from the first approved deploy.
- Making the two packages public is an owner step on the first publish ([Deploying Passel](../deploying.md#the-owners-one-time-steps)): GHCR creates a package private, whatever the repository's visibility.
- Backups ([0009](0009-backups.md)) are not part of the deploy's pull request either; until they land, the server's database has no off-site copy.
